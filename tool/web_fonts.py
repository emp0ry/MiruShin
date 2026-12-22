"""Keep only the primary face in the startup font manifest of a web build.

Flutter waits for every font in FontManifest.json before the first frame. The
app loads the families listed in DeferredFonts.json after it has opened, in
this order. See lib/app/theme/deferred_fonts.dart.
"""
import json
from pathlib import Path
import shutil
import sys

STARTUP = ('MaterialIcons', 'Rubik', 'Roboto')
COMMON = (
    'Noto Sans Symbols 2', 'Noto Sans', 'M PLUS Rounded 1c', 'Twemoji',
    'Twemoji Color', 'Twemoji Text', 'JetBrains Mono', 'Noto Sans Arabic',
    'Noto Sans Hebrew', 'Noto Sans Thai', 'Noto Sans Devanagari',
    'Noto Sans Bengali', 'Noto Sans Armenian', 'Noto Sans Georgian',
    'Noto Sans JP', 'Noto Sans SC',
)
# Only titles in these languages use them. Noto Sans SC covers their text.
REGIONAL = ('Noto Sans KR', 'Noto Sans TC', 'Noto Sans HK')

# Signs outside the primary face that the first screens show: the logo, the
# language names, arrows and ratings. tool/design_assets/build_web_start.py
# cuts them out of the rounded face. AppFonts puts this family last.
START_FAMILY = 'MiruShin Start'
CHARACTERS = '新日本語進撃の巨人←↑→↓▶★'
START_FILES = ('StartRegular.ttf', 'StartMedium.ttf', 'StartBold.ttf')
START_SOURCE = Path(__file__).resolve().parent / 'design_assets/web_start'


def split(manifest):
    families = {family['family']: family for family in manifest}
    missing = {*STARTUP, *COMMON, *REGIONAL} - families.keys()
    if missing or len(families) != len(manifest):
        raise ValueError('Unexpected fonts, missing: ' + ', '.join(sorted(missing)))
    # The engine requires Roboto at startup. Use the face that is there anyway.
    families['Roboto'] = {**families['Roboto'], 'fonts': families['Rubik']['fonts']}
    later = {*COMMON, *REGIONAL}
    # A new family stays at startup until someone decides otherwise.
    startup = [families[f['family']] for f in manifest if f['family'] not in later]
    startup.append({'family': START_FAMILY,
                    'fonts': [{'asset': 'assets/fonts/' + name} for name in START_FILES]})
    return startup, {
        'common': [families[name] for name in COMMON],
        'regional': [families[name] for name in REGIONAL],
    }


def apply(root):
    assets = root / 'assets'
    target = assets / 'DeferredFonts.json'
    if target.exists():
        raise ValueError('The font manifest is already split')
    source = assets / 'FontManifest.json'
    startup, deferred = split(json.loads(source.read_text(encoding='utf-8')))
    for name in START_FILES:
        shutil.copyfile(START_SOURCE / name, assets / 'assets/fonts' / name)
    for family in [*startup, *deferred['common'], *deferred['regional']]:
        for font in family['fonts']:
            if not (assets / font['asset']).is_file():
                raise ValueError('Missing font: ' + font['asset'])
    target.write_text(json.dumps(deferred, separators=(',', ':')), encoding='utf-8')
    source.write_text(json.dumps(startup, separators=(',', ':')), encoding='utf-8')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: web_fonts.py <web build>')
    apply(Path(sys.argv[1]))
    print('Startup fonts reduced to the primary face.')
