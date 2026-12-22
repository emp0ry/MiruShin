# Rebuild design assets

**English** · [Русский](README.ru.md) · [日本語](README.ja.md) · [Documentation](../../docs/README.md)

The release bundles contain the results of these tools. Flutter does not run
these scripts and does not download design assets at runtime.

Use Python 3 with fontTools, Pillow, picosvg and skia-pathops. Text font
subsetting also uses the HarfBuzz `hb-subset` CLI.

Prepare a resources directory with the following inputs.

- Check out [Twemoji 17.0.3](https://github.com/jdecked/twemoji/tree/b6b55fef1e8636b540a6d016a4729ca8cdf2e60b)
  into `twemoji/`.
- Copy Unicode 17.0.0 `emoji-data.txt` and
  `emoji-variation-sequences.txt` from `ucd/emoji/`.
- Copy `Sans/OTC/NotoSansCJK-Regular.ttc` from the
  [Noto CJK revision](https://github.com/notofonts/noto-cjk/tree/f8d157532fbfaeda587e826d4cd5b21a49186f7c)
  to `CJK.ttc`.
- From the [pinned Google Fonts tree](https://github.com/google/fonts/tree/2779d0d2643bb91e2cf370f53b7e6a90db3170c9/ofl),
  copy M PLUS Rounded 1c Regular, Medium and Bold into `mplusrounded1c/`.
  For each name in the text-face build script, copy the upright variable font
  into its matching lowercase directory. Copy Noto Sans Symbols 2 Regular as
  `Symbols.ttf`.

From the project root run these commands, then format the generated Dart
sources and review the font notices.

```sh
python3 tool/design_assets/build_twemoji.py /path/to/resources assets/fonts lib/core/widgets/emoji_presentation_data.dart
python3 tool/design_assets/build_typefaces.py /path/to/resources assets/fonts
```

The local Twemoji fonts use COLR/CPAL vectors. Unicode cmap, GSUB and
variation sequences preserve source characters. The two presentation subsets
provide a consistent single-grapheme style when a paragraph engine ignores a
selector during font fallback. Composite CJK fallback shares identical outlines
across regional faces.

The upright Rubik variable font (Latin and Cyrillic) and its SIL OFL come from
MiruShin 3a418ef4f789722a7b08dea513cca21c9b58d68c.

The web build loads only the primary face before the first screen. After
`flutter build web`, run `python3 tool/web_fonts.py build/web`. The other faces
then load in the background. `build_web_start.py` rebuilds the small subset with
the signs of the first screen.
