from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from verify_web_release import inspect_release


class WebReleaseTest(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for name in ('index.html', '_headers', 'main.dart.js'):
            (self.root / name).touch()
        (self.root / '_headers').write_text(
            "/*\n  Content-Security-Policy: frame-ancestors 'none'\n  X-Frame-Options: DENY\n",
        )

    def test_allows_normal_release_assets(self):
        (self.root / 'main.dart.js').write_text('const app = "MiruShin";')
        self.assertEqual(inspect_release(self.root), [])

    def test_refuses_debug_files_and_masks_test_credentials(self):
        (self.root / 'dart_sdk.js').touch()
        test_key = '1x' + '0' * 20 + 'AA'
        (self.root / 'main.dart.js').write_text(test_key)
        problems = inspect_release(self.root)
        self.assertIn('Development file in release artifact: dart_sdk.js', problems)
        self.assertIn('Turnstile test credential in main.dart.js', problems)
        self.assertNotIn(test_key, '\n'.join(problems))

    def test_requires_response_headers_for_framing(self):
        (self.root / '_headers').write_text('/*\n  Referrer-Policy: no-referrer\n')
        self.assertIn("Missing Web response protection: Content-Security-Policy: frame-ancestors 'none'",
                      inspect_release(self.root))
