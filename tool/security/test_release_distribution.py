from pathlib import Path
import re
import unittest


class ReleaseDistributionTest(unittest.TestCase):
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
            self.assertNotRegex(source, r'secrets\.(TMDB_|FANART_TV_)', workflow.name)
            self.assertIn('vars.TMDB_PUBLIC_READ_ACCESS_TOKEN', source)
            self.assertIn('vars.FANART_TV_PUBLIC_API_KEY', source)
            for name in ('URL', 'PUBLISHABLE_KEY', 'CAPTCHA_URL', 'GOOGLE'):
                self.assertIn(f'vars.MIRUSHIN_ID_{name}', source, workflow.name)
