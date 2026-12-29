"""Sign the embedded WidgetKit extension before the enclosing ad-hoc macOS app."""

from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


TEMPLATE = Path(__file__).resolve().parents[2] / 'macos/Widgets/MiruShinWidgets.entitlements'
READ_ONLY = 'com.apple.security.temporary-exception.files.home-relative-path.read-only'


def require(ok, message):
    if not ok:
        raise SystemExit('MiruShinWidgets: ' + message)


def info(bundle):
    return plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())


def architectures(bundle, metadata):
    binary = bundle / 'Contents/MacOS' / metadata['CFBundleExecutable']
    return set(subprocess.check_output(['lipo', '-archs', binary], text=True).split())


def sign(app):
    plugins = app / 'Contents/PlugIns'
    widget = plugins / 'MiruShinWidgets.appex'
    require(widget.is_dir() and not widget.is_symlink(), 'missing embedded extension')
    host = info(app)
    extension = info(widget)
    identifier = extension['CFBundleIdentifier']
    require(re.fullmatch(r'[a-zA-Z0-9.-]+', identifier)
            and identifier == host['CFBundleIdentifier'] + '.widgets', 'unexpected bundle identifier')
    require(extension['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension',
            'incorrect extension point')
    require(extension['CFBundlePackageType'] == 'XPC!', 'invalid extension bundle')
    for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
        require(host[key] and host[key] == extension[key], 'version mismatch for ' + key)
    slices = architectures(app, host)
    require(slices and slices == architectures(widget, extension), 'app and extension architectures differ')

    # Xcode can inject get-task-allow even into a local release build. Sign
    # again from the source allowlist, expanding only this bundle identifier.
    expected = {
        'com.apple.security.app-sandbox': True,
        READ_ONLY: ['/Library/Application Support/' + identifier + '/'],
    }
    entitlements = TEMPLATE.read_bytes().replace(b'$(PRODUCT_BUNDLE_IDENTIFIER)', identifier.encode())
    require(plistlib.loads(entitlements) == expected, 'unexpected access in entitlement template')
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / 'widget.entitlements'
        path.write_bytes(entitlements)
        subprocess.run(['codesign', '--force', '--sign', '-', '--entitlements', path, widget], check=True)

    subprocess.run(['codesign', '--verify', '--strict', '--all-architectures', widget], check=True)
    for arch in slices:
        signed = subprocess.check_output(
            ['codesign', '-d', '--arch', arch, '--entitlements', '-', '--xml', widget])
        require(plistlib.loads(signed) == expected, 'incorrect final permissions for ' + arch)
    print('Verified WidgetKit extension', identifier, *sorted(slices))


if __name__ == '__main__':
    sign(Path(sys.argv[1]))
