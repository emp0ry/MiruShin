"""Invariants shared by the release checks and platform builds."""

import ast
import importlib.util
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / '.github/workflows'
SETUP = ROOT / '.github/actions/setup-flutter/action.yml'
spec = importlib.util.spec_from_file_location("flutter_tests", ROOT / "tool/ci/flutter_tests.py")
flutter_tests = importlib.util.module_from_spec(spec)
spec.loader.exec_module(flutter_tests)
spec = importlib.util.spec_from_file_location("native_version", ROOT / "tool/ci/native_version.py")
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)


class ReleaseChecksTest(unittest.TestCase):
    def test_rebuilds_have_immutable_urls_and_increasing_installer_versions(self):
        old = ('3.3.42', '249')
        new = ('3.3.42', '250')
        self.assertEqual(native.release_metadata(new, old, 'v3.3.42'), {
            'version': '3.3.42', 'tag': 'v3.3.42+250', 'title': 'MiruShin v3.3.42+250',
        })
        self.assertEqual(native.release_metadata(('3.3.42', '251'), new, 'v3.3.42+250')['tag'],
                         'v3.3.42+251')
        self.assertEqual(native.release_metadata(('3.3.43', '251'), new, 'v3.3.42+250')['tag'],
                         'v3.3.43')
        self.assertEqual(native.msi_version(*new), (3, 3, 250))
        self.assertGreater(native.msi_version(*new), native.msi_version(*old))
        self.assertGreater(native.msi_version('3.4.0', '1'), native.msi_version(*new))
        for current in [old, new, ('3.3.41', '999'), ('3.3.43', '1'), ('3.4.0', '65536')]:
            with self.subTest(current=current), self.assertRaises(ValueError):
                native.release_metadata(current, new, 'v3.3.42+250')
        with self.assertRaises(ValueError):
            native.release_metadata(new, old, 'v3.3.42+248')

    def test_every_flutter_suite_runs_once(self):
        workflow = (WORKFLOWS / 'verify.yml').read_text()
        matrix = re.search(r"^        task: (\[.*\])$", workflow, re.M).group(1)
        tasks = ast.literal_eval(matrix)
        self.assertEqual(tasks.count('analyze'), 1)
        self.assertIn('fail-fast: false', workflow)
        self.assertIn("if: matrix.task == 'analyze'\n        run: flutter analyze --no-pub", workflow)
        self.assertIn("if: matrix.task != 'analyze'", workflow)
        self.assertIn('JOBS: ${{ strategy.job-total }}', workflow)
        self.assertIn('python3 tool/ci/flutter_tests.py "$SHARD" "$((JOBS - 1))"', workflow)
        tasks.remove('analyze')
        self.assertEqual(sorted(map(int, tasks)), list(range(len(tasks))))
        root = ROOT / 'test'
        groups = [flutter_tests.shard(root, int(i), len(tasks)) for i in tasks]
        self.assertCountEqual(
            [file for files in groups for file in files],
            [f for f in root.rglob('*_test.dart') if f.is_file()],
        )
        for index in [-1, len(tasks)]:
            with self.assertRaises(ValueError):
                flutter_tests.shard(root, index, len(tasks))

    def test_release_cache_is_limited_to_clean_toolchain_and_packages(self):
        action = SETUP.read_text()
        self.assertIn("github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main'", action)
        self.assertIn("hashFiles('pubspec.lock')", action)
        self.assertIn('$RUNNER_OS-$RUNNER_ARCH-$version', action)
        self.assertIn('flutter pub get --enforce-lockfile', action)
        self.assertNotIn('restore-keys:', action)
        self.assertNotIn('secrets.', action)
        for use in re.findall(r'uses: (\S+)', action):
            self.assertRegex(use, r'@[0-9a-f]{40}$')
        for step in action.split('    - name: ')[1:]:
            if 'uses: actions/cache/' not in step:
                continue
            self.assertIn("steps.config.outputs.share == 'true'", step)
            if 'actions/cache/save@' in step:
                self.assertIn("inputs.cache-policy == 'read-write'", step)
            paths = step.split('path: ', 1)[1].splitlines()
            paths = [p.strip() for p in paths if p.strip() and not p.strip().startswith(('|', '#'))]
            self.assertIn(paths, [
                ['${{ runner.temp }}/ms-sdk'],
                ['${{ runner.temp }}/ms-pub/hosted/pub.dev', '${{ runner.temp }}/ms-pub/hosted-hashes/pub.dev'],
            ])
        for workflow in WORKFLOWS.glob('build-*.yml'):
            source = workflow.read_text()
            if './.github/actions/generate-env' in source:
                self.assertLess(source.index('./.github/actions/setup-flutter'),
                                source.index('./.github/actions/generate-env'), workflow.name)
                if 'inputs.private_qa' in source:
                    self.assertIn("inputs.private_qa && 'off'", source)

    def test_apple_mdk_cache_matches_the_registry_dependency(self):
        workflow = (WORKFLOWS / 'build-macos-ios.yml').read_text()
        script = '.github/scripts/precache-apple-mdk.sh'
        self.assertLess(workflow.index(script), workflow.index('flutter build ios'))
        precache = (ROOT / script).read_text()
        # fvp resolves mdk through the spec repo. A clean sandbox will never
        # look in the External directory, even when the podspec URL matches.
        self.assertIn('Request.new(spec: spec, released: true)', precache)
        self.assertIn('"$CACHE_ROOT"/Release/mdk/', precache)
        self.assertIn('"$CACHE_ROOT"/Specs/Release/mdk/', precache)
        self.assertRegex(precache, r'MDK_SHA256="[0-9a-f]{64}"')
        self.assertLess(precache.index('shasum -a 256 -c -'), precache.index('tar xf'))
