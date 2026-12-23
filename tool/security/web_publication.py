"""Package only files served by /app/ and confirm the actual deployment."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import sys
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from verify_web_release import inspect_release

REQUIRED = {
    'airing-client.js', 'airing-store.js', 'airing-worker.js',
    'app-links.js', 'app-viewport.js', 'drift_worker.js', 'favicon.png', 'flutter.js',
    'flutter_bootstrap.js', 'id-callback.css', 'id-callback.html', 'id-callback.js',
    'index.html', 'main.dart.js', 'manifest.json', 'player.js', 'reader-tile.js',
    'legacy-web-client.js', 'sqlite3.wasm', 'version.json', 'assets/NOTICES', 'assets/DeferredFonts.json',
    'player-libs/hls.js', 'player-libs/mp4.js', 'player-libs/LICENSE.txt',
    'canvaskit/canvaskit.wasm', 'legacy-web/LICENSE.txt', 'legacy-web/quickjs.wasm', 'legacy-web/sandbox.js',
}
ASSET = re.compile(
    r'(?:assets/(?:AssetManifest\.bin(?:\.json)?|FontManifest\.json|DeferredFonts\.json|'
    r'lib/l10n/app_(?:en|ru|ja)\.arb|(?:assets|packages|shaders|fonts)/[\w./+ -]+'
    r'\.(?:js|html|css|txt|otf|ttf|woff2|frag|png|webp))|'
    r'canvaskit/(?:chromium/)?[\w-]+\.(?:js|wasm)|'
    r'(?:icons|splash/[\w-]+)/[\w.-]+\.(?:png|webp)|splash/remove\.js)'
)
OMITTED = {'_headers', '_redirects', '.last_build_id', 'flutter_service_worker.js', 'drift_worker.dart'}
VERSION = re.compile(r'\d+\.\d+\.\d+\+\d+')
LIVE = 'https://mirushin.emp0ry.com/app/'


def version_of(data):
    version = data['version'] + '+' + data['build_number']
    if not VERSION.fullmatch(version):
        raise ValueError('Invalid web version')
    return version


def validate(root, expected):
    if root.is_symlink() or not root.is_dir():
        raise ValueError('Invalid public client directory')
    issues = inspect_release(root, require_headers=False)
    if issues:
        raise ValueError('Failed browser safety checks: ' + ', '.join(issues))
    files = {}
    total = 0
    for item in sorted(root.rglob('*')):
        relative = item.relative_to(root)
        name = relative.as_posix()
        if any(part.startswith('.') for part in relative.parts):
            raise ValueError('Hidden file in browser payload')
        if item.is_dir():
            continue
        if not item.is_file() or (name not in REQUIRED and not ASSET.fullmatch(name)):
            raise ValueError('Unexpected browser payload file')
        size = item.stat().st_size
        total += size
        if size > 25 * 1024**2 or total > 160 * 1024**2 or len(files) >= 1000:
            raise ValueError('Unexpected browser payload size')
        if not size and name in REQUIRED:
            raise ValueError('Empty browser asset')
        files[name] = sha256(item.read_bytes()).hexdigest()
    if not REQUIRED.issubset(files):
        raise ValueError('Missing required files: ' + ', '.join(sorted(REQUIRED - files.keys())))
    html = (root / 'index.html').read_text()
    if '<base href="/app/">' not in html or 'Content-Security-Policy' not in html:
        raise ValueError('Wrong public base URL or missing CSP')
    if version_of(json.loads((root / 'version.json').read_bytes())) != expected:
        raise ValueError('Browser build version does not match pubspec')
    return files


def stage(source, dest):
    if inspect_release(source):
        raise ValueError('Unsafe web build')
    dest.mkdir()
    for item in source.rglob('*'):
        relative = item.relative_to(source)
        if item.is_dir() or relative.as_posix() in OMITTED or item.suffix == '.symbols':
            continue
        if not item.is_file() or item.is_symlink():
            raise ValueError('Unexpected file type')
        output = dest / relative
        output.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(item, output)


def prepare(target, revision, version):
    if not re.fullmatch('[0-9a-f]{40}', revision) or not VERSION.fullmatch(version):
        raise ValueError('Invalid publication identity')
    files = validate(target / 'app', version)
    lock = dict(commit=revision, version=version, files=files)
    with (target / 'release.json').open('x') as output:
        json.dump(lock, output, indent=2)
        output.write('\n')
    return files['main.dart.js']


def read_live(name, limit):
    url = LIVE + name
    req = Request(url, headers={
        'User-Agent': 'MiruShin-Release/1.0 (+https://github.com/emp0ry/MiruShin)',
        'Cache-Control': 'no-cache',
        'Accept-Encoding': 'identity',
    })
    with urlopen(req, timeout=20) as response:
        if response.geturl() != url or response.status != 200:
            raise ValueError('Unexpected response')
        data = response.read(limit + 1)
        if len(data) > limit:
            raise ValueError('Unexpected response size')
        return data


def check_live(version, digest):
    last_issue = None
    for attempt in range(55):
        name = 'version.json'
        try:
            if version_of(json.loads(read_live(name, 4096))) != version:
                issue = 'different version'
            else:
                name = 'main.dart.js'
                if sha256(read_live(name, 25 * 1024**2)).hexdigest() == digest:
                    print('Verified public client ' + version)
                    return
                issue = 'different SHA-256'
        except HTTPError as error:
            issue = f'HTTP {error.code}'
            error.close()
        except (OSError, ValueError, TypeError, KeyError) as error:
            issue = type(error).__name__
        # Report changes without logging response bodies, headers or redirect URLs.
        message = f'{name}: {issue}'
        if message != last_issue:
            print('Waiting for the web deployment. ' + message, flush=True)
            last_issue = message
        if attempt < 54:
            time.sleep(10)
    raise SystemExit('Could not verify the deployed web client. ' + last_issue)


if __name__ == '__main__':
    if sys.argv[1] == 'live':
        check_live(os.environ['EXPECTED_VERSION'], os.environ['EXPECTED_DIGEST'])
    else:
        pubspec = Path(__file__).resolve().parents[2] / 'pubspec.yaml'
        expected = re.search(r'^version: (\S+)$', pubspec.read_text(), re.M)[1]
        if sys.argv[1] == 'stage':
            stage(Path(sys.argv[2]), Path(sys.argv[3]))
            validate(Path(sys.argv[3]), expected)
        elif sys.argv[1] == 'prepare':
            digest = prepare(Path(sys.argv[2]), os.environ['GITHUB_SHA'], expected)
            with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
                print('version=' + expected, 'digest=' + digest, sep='\n', file=output)
        else:
            raise SystemExit('Expected stage, prepare or live')
