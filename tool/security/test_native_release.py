import hashlib
import plistlib
import zipfile
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import verify_native_release as release


class NativeRelease(unittest.TestCase):
    def test_ipa_label_uses_packaged_version_and_app_deployment_target(self):
        host = dict(CFBundleIdentifier='com.emp0ry.mirushin', CFBundleVersion='250',
                    CFBundleShortVersionString='3.3.42', MinimumOSVersion='13.0',
                    MiruShinAppGroup='group.com.emp0ry.mirushin')
        widget = dict(host, CFBundleIdentifier='com.emp0ry.mirushin.widgets', MinimumOSVersion='15.0')
        with TemporaryDirectory() as tmp:
            root = Path(tmp)

            def label(**changes):
                with zipfile.ZipFile(root / 'MiruShin-ios-v3.3.42.ipa', 'w') as ipa:
                    base = 'Payload/Runner.app/'
                    ipa.writestr(base + 'Info.plist', plistlib.dumps(host, fmt=plistlib.FMT_BINARY))
                    ipa.writestr(base + 'PlugIns/MiruShinWidgets.appex/Info.plist',
                                 plistlib.dumps(dict(widget, **changes)))
                return release.ios_label(root, '3.3.42', '250')

            self.assertEqual(label(), 'MiruShin 3.3.42+250 (iOS 13.0)')
            with self.assertRaises(ValueError):
                release.ios_label(root, '3.3.42', '249')
            for field, value in [('CFBundleVersion', '249'), ('MiruShinAppGroup', 'group.other'),
                                 ('CFBundleIdentifier', 'other'), ('MinimumOSVersion', 'invalid')]:
                with self.subTest(field=field), self.assertRaises(ValueError):
                    label(**{field: value})

    def test_missing_extra_and_modified_artifacts_are_rejected(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            assets = []
            for platform, suffixes in release.FORMATS.items():
                for suffix in suffixes:
                    name = f'MiruShin-{platform}-v3.2.0{suffix}'
                    (root / name).write_bytes(b'data')
                    assets.append(dict(name=name, size=4, digest='sha256:' + hashlib.sha256(b'data').hexdigest()))
            self.assertEqual(len(assets), 11)
            self.assertEqual({a['name'] for a in assets if a['name'].endswith('.apk')}, {
                'MiruShin-android-v3.2.0-arm64-v8a.apk',
                'MiruShin-android-v3.2.0-armeabi-v7a.apk',
                'MiruShin-android-v3.2.0-x86_64.apk',
            })
            release.verify(root, '3.2.0', assets)
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0', assets[:-1])
            other = root / 'MiruShin-web-v3.2.0.zip'
            other.write_bytes(b'web')
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0')
            other.unlink()
            apk = root / 'MiruShin-android-v3.2.0-arm64-v8a.apk'
            apk.write_bytes(b'edit')
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0', assets)
            apk.unlink()
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0')
