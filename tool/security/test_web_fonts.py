import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tool'))
import web_fonts


def declared():
    """The font families of pubspec.yaml, as Flutter writes them."""
    families = [{'family': 'MaterialIcons', 'fonts': [{'asset': 'fonts/MaterialIcons-Regular.otf'}]}]
    for line in (ROOT / 'pubspec.yaml').read_text().splitlines():
        if match := re.fullmatch(r'\s+- family: (.+)', line):
            families.append({'family': match[1], 'fonts': []})
        elif match := re.fullmatch(r'\s+- asset: (assets/fonts/.+)', line):
            families[-1]['fonts'].append({'asset': match[1]})
    return families


class WebFontsTest(unittest.TestCase):
    def test_every_declared_font_is_kept_once(self):
        manifest = declared()
        startup, deferred = web_fonts.split(manifest)
        names = [f['family'] for f in [*startup, *deferred['common'], *deferred['regional']]]
        self.assertCountEqual(names, [*[f['family'] for f in manifest], web_fonts.START_FAMILY])
        self.assertEqual({f['family'] for f in startup}, {*web_fonts.STARTUP, web_fonts.START_FAMILY})
        fonts = {f['asset'] for family in startup[:-1] for f in family['fonts']}
        self.assertEqual(fonts, {'fonts/MaterialIcons-Regular.otf', 'assets/fonts/Rubik.ttf'})

    def test_the_first_screen_has_no_empty_boxes(self):
        used = set()
        for name in ('features/welcome/presentation/welcome_page.dart',
                     'core/widgets/app_logo.dart'):
            used |= set(re.findall('[\u2190-\u2bff\u3040-\u9fff]', next(
                file for file in (ROOT / 'lib').rglob(Path(name).name)
            ).read_text(encoding='utf-8')))
        self.assertIn('新', used)
        self.assertLessEqual(used, set(web_fonts.CHARACTERS))
        for name in web_fonts.START_FILES:
            self.assertLess((web_fonts.START_SOURCE / name).stat().st_size, 20_000)

    def test_unknown_fonts_stay_and_missing_ones_stop_the_build(self):
        extra = {'family': 'New', 'fonts': []}
        self.assertIn(extra, web_fonts.split([*declared(), extra])[0])
        with self.assertRaises(ValueError):
            web_fonts.split(declared()[:-1])

    def test_a_build_is_split_once_and_only_with_its_files(self):
        with TemporaryDirectory() as directory:
            assets = Path(directory, 'assets')
            assets.mkdir()
            manifest = assets / 'FontManifest.json'
            manifest.write_text(json.dumps(declared()))
            (assets / 'assets/fonts').mkdir(parents=True)
            with self.assertRaisesRegex(ValueError, 'Missing font'):
                web_fonts.apply(Path(directory))
            for family in declared():
                for font in family['fonts']:
                    file = assets / font['asset']
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.touch()
            web_fonts.apply(Path(directory))
            self.assertEqual(len(json.loads(manifest.read_text())), 4)
            with self.assertRaisesRegex(ValueError, 'already split'):
                web_fonts.apply(Path(directory))


if __name__ == '__main__':
    unittest.main()
