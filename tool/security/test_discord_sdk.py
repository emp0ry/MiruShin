"""The public repository must never contain the Discord Social SDK."""

from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / '.github/workflows'
ACTION = ROOT / '.github/actions/discord-sdk/action.yml'


class DiscordSdkTest(unittest.TestCase):
    def test_the_sdk_is_not_in_git(self):
        files = subprocess.run(['git', 'ls-files'], cwd=ROOT, check=True,
                               capture_output=True, text=True).stdout.splitlines()
        self.assertEqual([], [f for f in files if f.startswith('native/discord_presence/sdk/')
                              or 'discord_partner_sdk' in f or 'discord-social-sdk' in f])

    def test_the_action_pins_the_archive_and_drops_the_key(self):
        action = ACTION.read_text()
        self.assertRegex(action, r'SHA256: [0-9a-f]{64}\n')
        self.assertIn('persist-credentials: false', action)
        for use in re.findall(r'uses: (\S+)', action):
            self.assertRegex(use, r'@[0-9a-f]{40}$')

    def test_phone_builds_use_the_sdk_and_releases_pass_the_key(self):
        for name in ('build-android.yml', 'build-ios.yml', 'build-macos-ios.yml'):
            source = (WORKFLOWS / name).read_text()
            self.assertIn('deploy-key: ${{ secrets.DISCORD_SDK_DEPLOY_KEY }}', source, name)
            self.assertIn('DISCORD: ${{ steps.discord.outputs.define }}', source, name)
            if name == 'build-android.yml':
                self.assertIn('run: bash .github/scripts/package-android.sh', source)
                script = (ROOT / '.github/scripts/package-android.sh').read_text()
                self.assertIn('if [[ -n "${DISCORD:-}" ]]; then', script)
                for lib in ('libdiscord_partner_sdk.so', 'libmirushin_discord.so'):
                    self.assertIn(f'lib/$abi/{lib}', script)
            else:
                self.assertIn('if: steps.discord.outputs.define != \'\'', source, name)
        for name in ('release-all.yml', 'release-no-web.yml', 'publish.yml'):
            self.assertIn('DISCORD_SDK_DEPLOY_KEY: ${{ secrets.DISCORD_SDK_DEPLOY_KEY }}',
                          (WORKFLOWS / name).read_text(), name)


if __name__ == '__main__':
    unittest.main()
