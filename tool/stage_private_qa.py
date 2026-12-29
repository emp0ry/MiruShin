"""Isolate a disposable git archive or an ephemeral private Actions checkout."""
import argparse
import os
import plistlib
import re
from pathlib import Path
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
APP = 'com.emp0ry.mirushin'


def replace(path, old, new, expected):
    file = ROOT / path
    text = file.read_text()
    if text.count(old) != expected:
        raise ValueError(f'Unexpected identifier in {path}')
    file.write_text(text.replace(old, new))


PROFILES = {
    'ios': ('ios-independent', 'ios-simulator', 'apple-app-store', 'ios-notarized'),
    'macos': ('macos',),
    'android': ('android-independent', 'google-play'),
    'windows': ('windows',),
    'linux': ('linux',),
}


def stage(target, profile=None):
    profile = profile or PROFILES[target][0]
    if profile not in PROFILES[target]:
        raise ValueError('Wrong profile for this target')
    if (ROOT / '.git').exists() and not (
        os.environ.get('GITHUB_ACTIONS') == 'true'
        and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
        and os.environ.get('GITHUB_WORKSPACE') == str(ROOT)
    ):
        raise ValueError('Use a disposable extracted git archive.')
    if (ROOT / 'android/key.properties').exists():
        raise ValueError('Signing configuration is present')
    version = re.search(r'^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$',
                        (ROOT / 'pubspec.yaml').read_text(), re.MULTILINE)
    if not version:
        raise ValueError('Missing version')
    suffix = 'qa' + ''.join(version.groups()) + '.' + profile.replace('-', '')
    qa = APP + '.' + suffix
    replace('lib/core/platform/private_qa.dart', "static const profile = '';",
            f"static const profile = '{profile}';", 1)
    if target == 'windows':
        # Both on launch and via the explicit installer switch.
        main = 'windows/runner/main.cpp'
        replace(main, 'RepairMiruShinProtocolRegistration();', '(void)0;', 2)
        replace(main, 'RemoveMiruShinProtocolRegistrationIfOwned();', '(void)0;', 1)
        replace(main, 'L"MiruShin"', f'L"MiruShin {suffix}"', 3)
        replace('windows/runner/Runner.rc', 'VALUE "ProductName", "MiruShin"',
                f'VALUE "ProductName", "MiruShin {suffix}"', 1)
        replace('windows/runner/window_geometry.cpp', r'Software\\MiruShin\\Window',
                rf'Software\\MiruShin {suffix}\\Window', 1)
        print(f'Private Windows product MiruShin {suffix}')
        return
    if target == 'linux':
        replace('linux/CMakeLists.txt', f'set(APPLICATION_ID "{APP}")',
                f'set(APPLICATION_ID "{qa}")', 1)
        replace('linux/runner/my_application.cc', 'g_get_user_config_dir(), "mirushin"',
                f'g_get_user_config_dir(), "{qa}"', 2)
        print(f'Private Linux application {qa}')
        return
    if target == 'android':
        path = ROOT / 'android/app/src/main/AndroidManifest.xml'
        ET.register_namespace('android', 'http://schemas.android.com/apk/res/android')
        tree = ET.parse(path)
        key = '{http://schemas.android.com/apk/res/android}'
        app = tree.find('application')
        app.set(key + 'allowBackup', 'false')
        app.set(key + 'label', 'MiruShin QA ' + profile)
        activity = tree.find('application/activity')
        schemes = set()
        for intent in activity.findall('intent-filter'):
            for data in intent.findall('data'):
                scheme = data.get(key + 'scheme')
                schemes.add(scheme)
                intent.remove(data)
            if not intent.findall('data') and any(
                    a.get(key+'name') == 'android.intent.action.VIEW' for a in intent.findall('action')):
                activity.remove(intent)
        if schemes != {'app', 'mirushin', 'stremio'}:
            raise ValueError('Review callback handling')
        replace('android/app/build.gradle.kts', f'applicationId = "{APP}"',
                f'applicationId = "{qa}"', 1)
        tree.write(path, encoding='utf-8', xml_declaration=True)
    else:
        path = ROOT / target / 'Runner/Info.plist'
        config = plistlib.loads(path.read_bytes())
        del config['CFBundleURLTypes']
        if target == 'ios':
            config['CFBundleDisplayName'] = 'MiruShin QA ' + profile
            project = 'ios/Runner.xcodeproj/project.pbxproj'
            for suffix in ('', '.widgets'):
                replace(project, f'PRODUCT_BUNDLE_IDENTIFIER = {APP}{suffix};',
                        f'PRODUCT_BUNDLE_IDENTIFIER = {qa}{suffix};', 3)
            replace(project, f'MIRUSHIN_APP_GROUP = group.{APP};',
                    f'MIRUSHIN_APP_GROUP = group.{qa};', 3)
        else:
            replace('macos/Runner/Configs/AppInfo.xcconfig', f'PRODUCT_BUNDLE_IDENTIFIER = {APP}\n',
                    f'PRODUCT_BUNDLE_IDENTIFIER = {qa}\n', 1)
        path.write_bytes(plistlib.dumps(config, sort_keys=False))
    print(f'Private {target} ID {qa}. Use only on an isolated QA device.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('target', choices=list(PROFILES))
    parser.add_argument('--profile')
    args = parser.parse_args()
    stage(args.target, args.profile)
