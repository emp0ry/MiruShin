"""Build the exact contents of an owner's private git archive in a fresh folder."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import zipfile

MDK = 'https://github.com/wang-bin/mdk-sdk/releases/download/v0.36.0'
LINUX_SHA = '6c5d95d0fc46d908558dbfa8675c5fae0f022a7705413fcb0a28070a2f3d3954'


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def extract(source, root, expected):
    require(digest(source) == expected.lower(), 'Source hash differs from manifest')
    with zipfile.ZipFile(source) as z:
        sha = z.comment.decode('ascii')
        require(re.fullmatch('[0-9a-f]{40}', sha), 'Use git archive from a commit')
        for item in z.infolist():
            path = Path(item.filename)
            require(not path.drive and not path.is_absolute() and '..' not in path.parts
                    and '\\' not in item.filename and not set(path.parts).intersection(
                        {'.git', '.env', 'key.properties', 'env.g.dart'})
                    and (item.external_attr >> 16) & 0o170000 != 0o120000,
                    'Unexpected private or linked file in archive')
        z.extractall(root)
    return sha


def run(*args, capture=False):
    command = [str(a) for a in args]
    print('+', *command, flush=True)
    result = subprocess.run(command, check=True, stdout=subprocess.PIPE if capture else None,
                            text=True, encoding='utf-8', errors='replace')
    return result.stdout


def build(source, expected, output):
    system = platform.system()
    require(system in ('Linux', 'Windows') and platform.machine().lower() in ('amd64', 'x86_64'),
            'Use an x64 Windows or Linux host. ARM64 needs its own pinned SDK.')
    require(sys.version_info >= (3, 11), 'Python 3.11 or newer is required')
    windows = system == 'Windows'
    target = system.lower()
    tools = ['flutter', 'dart', 'cmake', 'git', 'node', 'npm', 'curl']
    tools += ['powershell.exe'] if windows else ['ninja', 'pkg-config', 'clang++', 'perl', 'ldd', 'nm']
    for command in tools:
        require(shutil.which(command), 'Missing executable ' + command)
    flutter = shutil.which('flutter')
    dart = shutil.which('dart')
    version = json.loads(run(flutter, '--version', '--machine', capture=True))
    require(version['frameworkVersion'] == '3.41.6' and version['dartSdkVersion'].startswith('3.11.4'),
            'Expected Flutter 3.41.6 with its Dart 3.11.4 SDK')
    require('3.11.4' in run(dart, '--version', capture=True), 'Dart executable does not match SDK')
    cmake = run('cmake', '--version', capture=True).splitlines()[0]
    require(tuple(map(int, re.search(r'(\d+)\.(\d+)', cmake).groups())) >= (3, 15),
            'CMake 3.15 or newer is required')
    if not windows:
        run('pkg-config', '--exists', 'gtk+-3.0', 'libsecret-1', 'libpulse',
            'webkit2gtk-4.1', 'libsoup-3.0')
    output.mkdir(parents=True, exist_ok=False)
    root = output / 'work'
    sha = extract(source, root, expected)
    os.chdir(root)
    version_line = re.search(r'^version: ([\d.+]+)$', Path('pubspec.yaml').read_text(), re.M)[1]
    name = f'MiruShin-{version_line}-{sha[:7]}-{target}-x64-private'
    os.environ.update(PUB_CACHE=str(output / 'cache'), FVP_DEPS_URL=MDK)
    run(sys.executable, 'tool/stage_private_qa.py', target)
    Path('.env').write_text('TMDB_PUBLIC_READ_ACCESS_TOKEN=\nMODULE_LIBRARY_URL=https://example.invalid/modules\nFANART_TV_PUBLIC_API_KEY=\n')
    run(flutter, 'pub', 'get', '--enforce-lockfile')
    run(dart, 'run', 'build_runner', 'build', '--delete-conflicting-outputs')
    require(Path('lib/core/env/env.g.dart').is_file(), 'Missing generated configuration')
    run(flutter, 'test', '--no-pub', 'test/design_assets_test.dart',
        'test/player_engine_capability_test.dart', 'test/oauth_loopback_listener_test.dart')
    plugins = Path(target) / 'flutter/ephemeral/.plugin_symlinks'
    if windows:
        mpv = (plugins / 'media_kit_libs_windows_video/windows/CMakeLists.txt').read_text()
        require('mpv-dev-x86_64-20230924-git-652a1dd.7z' in mpv
                and 'a832ef24b3a6ff97cd2560b5b9d04cd8' in mpv, 'Review the locked MPV package')
        run('powershell.exe', '-NoProfile', '-NonInteractive', '-File', '.github/scripts/setup-windows-mdk.ps1')
    else:
        plugin = plugins / 'fvp/linux'
        sdk = output / 'mdk-sdk-linux-x64.tar.xz'
        require(plugin.is_dir() and not (plugin / 'mdk-sdk').exists(), 'Unexpected FVP cache')
        run('curl', '-fL', '--retry', '3', MDK + '/' + sdk.name, '-o', sdk)
        require(digest(sdk) == LINUX_SHA, 'MDK checksum mismatch')
        run('tar', '-xJf', sdk, '-C', plugin)
        require((plugin / 'mdk-sdk/lib/cmake/FindMDK.cmake').is_file(), 'Incomplete MDK')
        run('bash', '.github/scripts/strip-linux-media-kit.sh')
    run(flutter, 'build', target, '--release', '--no-pub', '--dart-define=MIRUSHIN_DISTRIBUTION=desktop')
    bundle = Path('build/windows/x64/runner/Release' if windows else 'build/linux/x64/release/bundle').resolve()
    run(sys.executable, 'tool/addon-torrent-companion/stage.py', bundle)
    if windows:
        for filename in ('mirushin.exe', 'mirushin_seek_thumbnail.dll', 'mdk.dll',
                         'libmpv-2.dll', 'data/torrent-engine/node.exe'):
            require((bundle / filename).is_file(), 'Missing ' + filename)
        os.environ['PATH'] = str(bundle) + os.pathsep + os.environ['PATH']
        run(flutter, 'test', '--no-pub', 'test/legacy_js_runtime_test.dart',
            '--plain-name', 'Windows replays Cloudflare clearance on the effective redirected host')
    else:
        lib = bundle / 'lib'
        for pattern in ('libmdk.so*', 'libffmpeg.so*', 'libmirushin_seek_thumbnail.so'):
            require(any(lib.glob(pattern)), 'Missing ' + pattern)
        os.environ['LD_LIBRARY_PATH'] = str(lib)
        require('not found' not in run('ldd', bundle / 'mirushin', capture=True), 'Unresolved Linux libraries')
        require('mirushin_seek_thumbnail_output_size' in run('nm', '-D', lib / 'libmirushin_seek_thumbnail.so',
                capture=True), 'Missing preview ABI')
    os.environ['MIRUSHIN_NATIVE_SEEK_SMOKE'] = '1'
    run(flutter, 'test', '--no-pub', 'test/native_seek_thumbnail_smoke_test.dart',
        '--plain-name', 'native geometry uses SAR and rotation for display size')
    details = {'revision': sha, 'version': version_line, 'source_sha256': expected, 'platform': system,
               'profile': 'desktop', 'access': 'guest', 'mdk': '0.36.0', 'cmake': cmake,
               'flutter': version['frameworkVersion'], 'dart': version['dartSdkVersion'],
               'native_geometry': 'passed', 'windows_legacy_js': 'passed' if windows else 'not applicable',
               'launch': 'pending', 'files': {p.relative_to(bundle).as_posix(): digest(p)
               for p in sorted(bundle.rglob('*')) if p.is_file()}}
    manifest = output / 'BUILD.json'
    manifest.write_text(json.dumps(details, indent=2) + '\n', encoding='utf-8')
    archive = Path(shutil.make_archive(str(output / name), 'zip' if windows else 'gztar', bundle))
    if windows:
        with zipfile.ZipFile(archive) as z:
            require(z.testzip() is None and 'mirushin.exe' in z.namelist(), 'Invalid ZIP')
    else:
        with tarfile.open(archive) as z:
            require(any(x.name == './mirushin' and x.mode & 0o111 for x in z), 'Missing executable')
    (output / 'SHA256SUMS').write_text(''.join(f'{digest(p)}  {p.name}\n' for p in [archive, manifest]))
    print('Verified private package', archive)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('sha256')
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    build(args.source.resolve(), args.sha256, args.output.resolve())
