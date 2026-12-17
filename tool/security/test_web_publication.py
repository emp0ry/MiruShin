import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import web_publication as web


class PublicClientTest(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.app = self.root / 'app'
        for name in web.REQUIRED:
            file = self.app / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(b'asset')
        (self.app / 'version.json').write_text('{"version":"3.2.2","build_number":"162"}')
        (self.app / 'index.html').write_text('<base href="/app/"> Content-Security-Policy')

    def test_binds_version_source_and_every_file(self):
        digest = web.prepare(self.root, 'a' * 40, '3.2.2+162')
        lock = json.loads((self.root / 'release.json').read_text())
        self.assertEqual(lock['commit'], 'a' * 40)
        self.assertEqual(set(lock['files']), web.REQUIRED)
        self.assertEqual(digest, hashlib.sha256(b'asset').hexdigest())
        with self.assertRaises(ValueError):
            web.validate(self.app, '3.2.2+161')

    def test_publication_includes_checked_in_browser_scripts(self):
        source = Path(__file__).resolve().parents[2] / 'web'
        for script in source.glob('*.js'):
            if script.name not in web.OMITTED:
                with self.subTest(script=script.name):
                    self.assertIn(script.name, web.REQUIRED)
        (self.app / 'reader-tile.js').unlink()
        with self.assertRaisesRegex(ValueError, r'Missing required files: reader-tile\.js'):
            web.validate(self.app, '3.2.2+162')

    def test_refuses_archives_sources_hidden_files_and_links(self):
        for name in ('MiruShin-web.zip', '.env', 'debug.js.map', 'unexpected.js',
                     'source.dart', 'app.pem', '.git/config', 'assets/assets/.private/key.js',
                     'notes.json'):
            file = self.app / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.touch()
            with self.subTest(name=name), self.assertRaises(ValueError):
                web.validate(self.app, '3.2.2+162')
            file.unlink()
            if file.parent != self.app:
                file.parent.rmdir()
        (self.app / 'link').symlink_to(self.root)
        with self.assertRaises(ValueError):
            web.validate(self.app, '3.2.2+162')

    def test_rejects_private_material_without_logging_it(self):
        material = '-----BEGIN ' + 'PRIVATE KEY-----'
        (self.app / 'assets/NOTICES').write_text(material)
        with self.assertRaises(ValueError) as problem:
            web.validate(self.app, '3.2.2+162')
        self.assertNotIn(material, str(problem.exception))

    def test_live_request_identifies_release_checker(self):
        with patch.object(web, 'urlopen') as fetch:
            response = fetch.return_value.__enter__.return_value
            response.status = 200
            response.geturl.return_value = web.LIVE + 'version.json'
            response.read.return_value = b'{}'
            self.assertEqual(web.read_live('version.json', 4096), b'{}')
            request = fetch.call_args.args[0]
            self.assertTrue(request.get_header('User-agent').startswith('MiruShin-Release/'))
            self.assertEqual(request.get_header('Accept-encoding'), 'identity')

    def test_live_check_reports_http_status_without_private_details(self):
        error = web.HTTPError('https://example.org/private', 403, 'hidden', {}, None)
        with patch.object(web, 'read_live', side_effect=error), patch.object(web.time, 'sleep'), \
                patch('builtins.print') as log:
            with self.assertRaisesRegex(SystemExit, r'version\.json: HTTP 403$'):
                web.check_live('3.2.2+162', 'a' * 64)
            log.assert_called_once_with('Waiting for the web deployment. version.json: HTTP 403', flush=True)

    def test_live_check_requires_version_and_matching_javascript(self):
        version = (self.app / 'version.json').read_bytes()
        with patch.object(web, 'read_live', side_effect=[
            b'{"version":"3.2.1","build_number":"161"}', version, b'old', version, b'new'
        ]), patch.object(web.time, 'sleep') as sleep:
            web.check_live('3.2.2+162', hashlib.sha256(b'new').hexdigest())
            self.assertEqual(sleep.call_count, 2)

    def test_release_entry_points(self):
        folder = Path(__file__).resolve().parents[2] / '.github/workflows'
        for name, native, client in [('web', 'false', 'true'), ('no-web', 'true', 'false'),
                                     ('all', 'true', 'true')]:
            entry = (folder / ('release-' + name + '.yml')).read_text()
            self.assertIn('native: ' + native, entry)
            self.assertIn('web: ' + client, entry)
            self.assertNotIn('secrets: inherit', entry)
            if name == 'web':
                self.assertNotIn('ANDROID_KEYSTORE', entry)
                self.assertNotIn('whats_new', entry)
        workflow = (folder / 'publish.yml').read_text()
        publish = workflow.split('  publish-release:\n')[1].split('  publish-web:\n')[0]
        self.assertIn('name: MiruShin-all', publish)
        self.assertIn('verify_native_release.py dist', publish)
        self.assertNotIn('MiruShin-public-client', publish)
        self.assertNotIn('MiruShin-web.zip', workflow)

    def test_publication_uses_a_deployment_ref_outside_branches_and_tags(self):
        script = Path(__file__).resolve().parents[2] / '.github/scripts/publish-web.sh'
        text = script.read_text()
        self.assertIn('web_ref=refs/mirushin/web-production', text)
        self.assertIn('git push origin "HEAD:$web_ref"', text)
        self.assertNotIn('refs/heads/web-production', text)
        self.assertNotIn('refs/tags/', text)
