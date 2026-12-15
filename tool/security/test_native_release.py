import hashlib
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import verify_native_release as release


class NativeRelease(unittest.TestCase):
    def test_missing_extra_and_modified_artifacts_are_rejected(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            assets = []
            for platform, suffixes in release.FORMATS.items():
                for suffix in suffixes:
                    name = f'MiruShin-{platform}-v3.2.0{suffix}'
                    (root / name).write_bytes(b'data')
                    assets.append(dict(name=name, size=4, digest='sha256:' + hashlib.sha256(b'data').hexdigest()))
            self.assertEqual(len(assets), 9)
            release.verify(root, '3.2.0', assets)
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0', assets[:-1])
            other = root / 'MiruShin-web-v3.2.0.zip'
            other.write_bytes(b'web')
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0')
            other.unlink()
            apk = root / 'MiruShin-android-v3.2.0.apk'
            apk.write_bytes(b'edit')
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0', assets)
            apk.unlink()
            with self.assertRaises(ValueError):
                release.verify(root, '3.2.0')
