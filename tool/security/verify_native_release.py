"""Validate the No Web GitHub release, including the uploaded draft."""
import hashlib
import json
import plistlib
import zipfile
from pathlib import Path
import re
import sys

FORMATS = {
    'android': ['-arm64-v8a.apk', '-armeabi-v7a.apk', '-x86_64.apk'],
    'ios': ['.ipa'],
    'linux': ['.AppImage', '.deb', '.tar.gz'],
    'macos': ['.dmg'],
    'windows': ['-setup.exe', '-setup.msi', '-portable.zip'],
}


def verify(directory, version, draft=None):
    expected = {
        f'MiruShin-{platform}-v{version}{suffix}'
        for platform, formats in FORMATS.items() for suffix in formats
    }
    actual = {file.name for file in directory.iterdir()}
    if actual != expected:
        raise ValueError(f'Incorrect native package set: {sorted(actual ^ expected)}')
    if draft is not None:
        remote = {asset['name']: asset for asset in draft}
        if len(draft) != len(expected) or set(remote) != expected:
            raise ValueError('Uploaded package list does not match the release')
    for name in sorted(expected):
        file = directory / name
        if file.is_symlink() or not file.is_file() or file.stat().st_size == 0:
            raise ValueError(f'Invalid artifact: {name}')
        if draft is not None:
            with file.open('rb') as stream:
                digest = hashlib.file_digest(stream, 'sha256').hexdigest()
            if (remote[name]['size'] != file.stat().st_size or
                    remote[name]['digest'] != 'sha256:' + digest):
                raise ValueError(f'Uploaded digest or size mismatch: {name}')
    print(f'Verified all {len(expected)} native packages' + (' against GitHub' if draft is not None else ''))


def ios_label(directory, version, build):
    """Bind the GitHub IPA label to the actual host and widget, including rebuilds."""
    with zipfile.ZipFile(directory / f'MiruShin-ios-v{version}.ipa') as ipa:
        root = 'Payload/Runner.app/'
        host = plistlib.loads(ipa.read(root + 'Info.plist'))
        widget = plistlib.loads(ipa.read(root + 'PlugIns/MiruShinWidgets.appex/Info.plist'))
    minimum = host['MinimumOSVersion']
    if not re.fullmatch(r'\d+\.\d+(?:\.\d+)?', minimum):
        raise ValueError('Invalid iOS deployment target')
    for info, suffix in [(host, ''), (widget, '.widgets')]:
        if (info['CFBundleShortVersionString'] != version or info['CFBundleVersion'] != build
                or info['CFBundleIdentifier'] != 'com.emp0ry.mirushin' + suffix
                or info['MiruShinAppGroup'] != 'group.com.emp0ry.mirushin'
                or not re.fullmatch(r'\d+\.\d+(?:\.\d+)?', info['MinimumOSVersion'])):
            raise ValueError('Incompatible iOS release or extension')
    return f'MiruShin {version}+{build} (iOS {minimum})'


if __name__ == '__main__':
    source = Path(__file__).resolve().parents[2] / 'pubspec.yaml'
    version, build = re.search(r'^version: (\d+\.\d+\.\d+)\+(\d+)$', source.read_text(), re.M).groups()
    directory = Path(sys.argv[1])
    if sys.argv[2:] == ['--ios-label']:
        print(ios_label(directory, version, build))
    else:
        draft = json.loads(Path(sys.argv[2]).read_text())['assets'] if len(sys.argv) == 3 else None
        verify(directory, version, draft)
        if draft is not None:
            ipa = next(a for a in draft if a['name'].endswith('.ipa'))
            if ipa.get('label') != ios_label(directory, version, build):
                raise ValueError('Uploaded iOS release label mismatch')
