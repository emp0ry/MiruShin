from pathlib import Path
import re
import unittest


class ReleaseDistributionTest(unittest.TestCase):
    def test_live_check_runs_for_web_only_and_all(self):
        publish = Path(__file__).resolve().parents[2] / '.github/workflows/publish.yml'
        check = publish.read_text().split('  check-live:')[1].split('    runs-on:')[0]
        self.assertIn('!cancelled() && inputs.web', check)
        self.assertIn("needs.publish-web.result == 'success'", check)
        self.assertIn("needs.notify-website.result == 'success'", check)
        self.assertNotIn('inputs.native', check)


    def test_flutter_release_workflows_select_one_matching_profile(self):
        workflows = Path(__file__).resolve().parents[2] / '.github' / 'workflows'
        expected = {
            'apk': 'android-independent', 'appbundle': 'google-play',
            'ios': 'ios-independent', 'ipa': 'ios-independent',
            'macos': 'desktop', 'windows': 'desktop', 'linux': 'desktop',
            'web': 'official-web',
        }
        verified = set()
        for workflow in workflows.glob('*.yml'):
            source = workflow.read_text(encoding='utf-8')
            self.assertNotIn('MIRUSHIN_EDITION', source, workflow.name)
            source = re.sub(r'\\\s*\n\s*', ' ', source)
            for target, args in re.findall(r'\bflutter build (\w+) ([^\n]*)', source):
                self.assertIn(target, expected, workflow.name)
                self.assertEqual(
                    re.findall(r'--dart-define=MIRUSHIN_DISTRIBUTION=([\w-]+)', args),
                    [expected[target]],
                    f'{workflow.name}: {target}',
                )
                self.assertIn(
                    '--dart-define-from-file=.dart_tool/mirushin-id-defines.json', args,
                    f'{workflow.name}: {target}',
                )
                verified.add(target)
        self.assertTrue({'apk', 'ios', 'macos', 'windows', 'linux', 'web'} <= verified)

    def test_public_signup_inputs_reach_the_build_action(self):
        root = Path(__file__).resolve().parents[2] / '.github'
        action = (root / 'actions/generate-env/action.yml').read_text(encoding='utf-8')
        for flag in ('registration', 'google'):
            key = 'MIRUSHIN_ID_' + flag.upper()
            arg = 'mirushin-id-' + flag
            self.assertIn(key + ': ${{ inputs.' + arg + ' }}', action)
            for path in (root / 'workflows').glob('build-*.yml'):
                source = path.read_text(encoding='utf-8')
                if 'uses: ./.github/actions/generate-env' not in source:
                    continue
                value = 'vars.' + key
                if 'inputs.private_qa' in source:
                    value = f"vars[inputs.private_qa && 'QA_{key}' || '{key}']"
                self.assertIn(arg + ': ${{ ' + value + ' }}', source, path.name)

    def test_local_ipa_packager_selects_independent_ios(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / 'package-ios-ipa.sh').read_text(encoding='utf-8')
        build = re.findall(r'^flutter build ios (.*)$', source, re.MULTILINE)
        self.assertEqual(len(build), 1)
        self.assertIn('--dart-define=MIRUSHIN_DISTRIBUTION=ios-independent', build[0])
        self.assertIn('--no-codesign', build[0])

    def test_provider_credentials_are_explicit_public_build_inputs(self):
        workflows = Path(__file__).resolve().parents[2] / '.github' / 'workflows'
        for workflow in workflows.glob('*.yml'):
            source = workflow.read_text(encoding='utf-8')
            if 'uses: ./.github/actions/generate-env' not in source:
                continue
            for line in source.splitlines():
                if re.search(r'secrets\.(TMDB_|FANART_TV_)', line):
                    self.assertIn('tmdb-public-read-access-token:', line)
                    self.assertIn("vars.MIRUSHIN_TMDB_CLIENTS == 'all'", line)
                    self.assertIn('&& secrets.TMDB_READ_ACCESS_TOKEN || vars.TMDB_PUBLIC_READ_ACCESS_TOKEN', line)
                    if workflow.name == 'build-web.yml':
                        self.assertNotIn("'native'", line)
                    if 'inputs.private_qa' in source:
                        self.assertIn('!inputs.private_qa &&', line)
                    self.assertNotEqual(workflow.name, 'private-platform-qa.yml')
            self.assertIn('vars.TMDB_PUBLIC_READ_ACCESS_TOKEN', source)
            self.assertIn('vars.FANART_TV_PUBLIC_API_KEY', source)
            for name in ('URL', 'PUBLISHABLE_KEY', 'CAPTCHA_URL', 'GOOGLE'):
                if workflow.name == 'private-platform-qa.yml':
                    self.assertIn(f'vars.QA_MIRUSHIN_ID_{name}', source)
                    self.assertNotIn(f'vars.MIRUSHIN_ID_{name}', source)
                    self.assertIn('MIRUSHIN_ID_ENVIRONMENT: staging', source)
                elif 'inputs.private_qa' in source:
                    # Choose the variable name first. Empty QA values must
                    # never fall through to a configured production value.
                    self.assertIn(
                        f"vars[inputs.private_qa && 'QA_MIRUSHIN_ID_{name}' || 'MIRUSHIN_ID_{name}']",
                        source, workflow.name,
                    )
                    self.assertIn('!inputs.private_qa || github.event.repository.private', source)
                else:
                    self.assertIn(f'vars.MIRUSHIN_ID_{name}', source, workflow.name)
