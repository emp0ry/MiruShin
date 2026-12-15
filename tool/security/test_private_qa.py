"""Exercise the real packaging rewrites without touching the checkout."""
from pathlib import Path
import importlib.util
import plistlib
import shutil
import tempfile
import unittest
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('qa', ROOT / 'tool/stage_private_qa.py')
qa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(qa)


class PrivateProfiles(unittest.TestCase):
    def copy(self, target):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        qa.ROOT = Path(tmp.name)
        files = {
            'android': ['app/build.gradle.kts', 'app/src/main/AndroidManifest.xml'],
            'ios': ['Runner/Info.plist', 'Runner.xcodeproj/project.pbxproj'],
            'macos': ['Runner/Info.plist', 'Runner/Configs/AppInfo.xcconfig'],
            'windows': ['runner/main.cpp', 'runner/window_geometry.cpp', 'runner/Runner.rc'],
            'linux': ['CMakeLists.txt', 'runner/my_application.cc'],
        }
        for file in ['pubspec.yaml', 'lib/core/platform/private_qa.dart',
                     *(target + '/' + name for name in files[target])]:
            (qa.ROOT / file).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / file, qa.ROOT / file)
        return qa.ROOT

    def test_profiles_do_not_compete_for_callbacks(self):
        ids = set()
        for target, profiles in qa.PROFILES.items():
            for profile in profiles:
                with self.subTest(profile=profile):
                    root = self.copy(target)
                    qa.stage(target, profile)
                    self.assertIn(f"profile = '{profile}';", (root / 'lib/core/platform/private_qa.dart').read_text())
                    if target == 'android':
                        manifest = ET.parse(root / 'android/app/src/main/AndroidManifest.xml')
                        self.assertFalse(manifest.findall('application/activity/intent-filter/data'))
                        self.assertIn('LEANBACK_LAUNCHER', ET.tostring(manifest.getroot()).decode())
                        key = (root / 'android/app/build.gradle.kts').read_text().split('applicationId = "')[1].split('"')[0]
                    elif target in ('ios', 'macos'):
                        info = plistlib.loads((root / target / 'Runner/Info.plist').read_bytes())
                        self.assertNotIn('CFBundleURLTypes', info)
                        config = ('ios/Runner.xcodeproj/project.pbxproj' if target == 'ios'
                                  else 'macos/Runner/Configs/AppInfo.xcconfig')
                        import re
                        key = re.search(r'PRODUCT_BUNDLE_IDENTIFIER = (com\.emp0ry\.mirushin\.qa[\w.]+)', (root / config).read_text())[1]
                    elif target == 'windows':
                        main = (root / 'windows/runner/main.cpp').read_text()
                        self.assertNotIn('RepairMiruShinProtocolRegistration();', main)
                        self.assertNotIn('RemoveMiruShinProtocolRegistrationIfOwned();', main)
                        self.assertNotIn('L"MiruShin"', main)
                        continue
                    else:
                        self.assertNotIn('g_get_user_config_dir(), "mirushin"', (root/'linux/runner/my_application.cc').read_text())
                        continue
                    self.assertTrue(key.startswith('com.emp0ry.mirushin.qa'))
                    self.assertNotIn(key, ids)
                    ids.add(key)
        self.assertEqual(7, len(ids))

    def test_reject_invalid_profile_and_live_signing(self):
        root = self.copy('android')
        with self.assertRaises(ValueError):
            qa.stage('android', 'macos')
        (root / 'android/key.properties').touch()
        with self.assertRaises(ValueError):
            qa.stage('android')
        self.assertIn("profile = '';", (root / 'lib/core/platform/private_qa.dart').read_text())
