"""Native release identity shared by the publication and installer jobs."""
from pathlib import Path
import re
import sys


def read_version(path):
    matches = re.findall(r'^version:[ \t]*(\d+\.\d+\.\d+)\+([1-9]\d*)[ \t]*$',
                         path.read_text(encoding='utf-8'), re.M)
    if len(matches) != 1:
        raise ValueError(f'Expected exactly one X.Y.Z+BUILD version in {path}')
    return matches[0]


def msi_version(version, build):
    # Windows Installer only compares three fields. Preserve MajorUpgrade's
    # downgrade check using MiruShin's increasing build in the third field.
    major, minor, _ = map(int, version.split('.'))
    if major > 255 or minor > 255 or not 1 <= int(build) <= 65535:
        raise ValueError('Version exceeds MSI ProductVersion limits')
    return major, minor, int(build)


def release_metadata(current, previous, previous_tag):
    version, build = current
    prior_version, prior_build = previous
    if previous_tag not in (f'v{prior_version}', f'v{prior_version}+{prior_build}'):
        raise ValueError('Previous release tag and pubspec disagree')
    if (tuple(map(int, version.split('.'))) < tuple(map(int, prior_version.split('.')))
            or msi_version(*current) <= msi_version(*previous)):
        raise ValueError(f'Increase the release version or build above {prior_version}+{prior_build}')
    # Same-version rebuilds need distinct URLs while retaining canonical filenames.
    tag = f'v{version}+{build}' if version == prior_version else f'v{version}'
    return dict(version=version, tag=tag, title=f'MiruShin v{version}+{build}')


if __name__ == '__main__':
    current = read_version(Path('pubspec.yaml'))
    if sys.argv[1:] == ['--windows']:
        version, build = current
        fields = dict(version=version, full_version=f'{version}+{build}',
                      msi_version='.'.join(map(str, msi_version(*current))))
    else:
        fields = release_metadata(current, read_version(Path(sys.argv[1])), sys.argv[2])
    for key, value in fields.items():
        print(f'{key}={value}')
