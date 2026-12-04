"""Compile the official Twemoji SVG artwork into a Unicode COLR/CPAL font.

Usage: python build_twemoji.py <resources> <font-dir> <dart-output>. Requires fonttools, picosvg,
skia-pathops and Pillow. No private-use characters or runtime substitutions.
"""

import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from fontTools.fontBuilder import FontBuilder
from fontTools.colorLib.builder import buildCOLR, buildCPAL
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable
from picosvg.svg import SVG
from PIL import ImageColor
import pathops

EM = 1000


def render(path):
    layers = []
    art = SVG.parse(path).topicosvg()
    for shape in art.shapes():
        if shape.fill == "none":
            continue
        color = ImageColor.getrgb(shape.fill)
        alpha = round(255 * shape.opacity * shape.fill_opacity)
        if not alpha:
            continue
        pen = TTGlyphPen(None)
        scale = 960 / 36
        dest = TransformPen(Cu2QuPen(pen, 0.75), (scale, 0, 0, -scale, 20, 830))
        contour = pathops.Path()
        if shape.fill_rule == "evenodd":
            contour.fillType = pathops.FillType.EVEN_ODD
        parse_path(shape.d, contour.getPen())
        pathops.simplify(contour).draw(dest)
        glyph = pen.glyph()
        if glyph.numberOfContours:
            glyph.recalcBounds(None)
            layers.append((glyph, (*color, alpha)))
    return path.stem, layers


def unicode_properties(path, prop):
    result = set()
    for line in path.read_text().splitlines():
        fields = line.partition("#")[0].strip().split(";")
        if len(fields) == 2 and fields[1].strip() == prop:
            values = [int(it, 16) for it in fields[0].strip().split("..")]
            result.update(range(values[0], values[-1] + 1))
    return result


def add_variants(font, entries):
    variation = CmapSubtable.newSubtable(14)
    variation.platformID, variation.platEncID, variation.language = 0, 5, 0
    variation.cmap = {}
    variation.uvsDict = {k: sorted(v) for k, v in entries.items() if v}
    font["cmap"].tables.append(variation)


def build(resources, out):
    files = sorted((resources / "twemoji/assets/svg").glob("*.svg"))
    empty = TTGlyphPen(None).glyph()
    glyphs = {".notdef": empty}
    metrics = {".notdef": (0, 0)}
    layers, colors, paths, singles, sequences = {}, {}, {}, {}, {}
    with ProcessPoolExecutor(6) as pool:
        for stem, art in pool.map(render, files, chunksize=12):
            sequence = tuple(
                int(value, 16) for value in stem.split("-") if value != "fe0f"
            )
            name = "e" + "_".join(f"{cp:x}" for cp in sequence)
            records = []
            for glyph, color in art:
                key = glyph.compile(None)
                if key not in paths:
                    layer = paths[key] = f"l{len(paths)}"
                    glyphs[layer] = glyph
                    metrics[layer] = (EM, glyph.xMin)
                records.append((paths[key], colors.setdefault(color, len(colors))))
            if not records:
                raise ValueError(stem)
            layers[name] = records
            # Non-color engines can still paint the artwork's silhouette.
            mono = TTGlyphPen(glyphs)
            for layer, _ in records:
                mono.addComponent(layer, (1, 0, 0, 1, 0, 0))
            glyphs[name] = mono.glyph()
            metrics[name] = (EM, min(metrics[layer][1] for layer, _ in records))
            if len(sequence) == 1:
                singles[sequence[0]] = name
            else:
                sequences[sequence] = name
    cmap = dict(singles)
    for sequence in sequences:
        for cp in sequence:
            if cp not in cmap:
                name = cmap[cp] = f"u{cp:x}"
                glyphs[name] = empty
                metrics[name] = (0, 0)
    # Text presentation stays monochrome, including explicit VS15. VS16
    # selects the official color layer record of the very same Unicode base.
    variation_bases = {
        int(line.split()[0], 16)
        for line in (resources / "emoji-variation-sequences.txt")
        .read_text()
        .splitlines()
        if line.strip() and not line.startswith("#")
    }
    default_color = unicode_properties(
        resources / "emoji-data.txt", "Emoji_Presentation"
    )
    alternatives = {}
    for cp in variation_bases & singles.keys():
        name = singles[cp]
        mono = name + "text"
        glyphs[mono] = glyphs[name]
        metrics[mono] = metrics[name]
        alternatives[cp] = mono
        if cp not in default_color:
            cmap[cp] = mono
    for cp in (0xFE0E, 0xFE0F):
        name = cmap[cp] = f"vs{cp:x}"
        glyphs[name] = empty
        metrics[name] = (0, 0)
    font = FontBuilder(EM, isTTF=True)
    font.setupGlyphOrder(list(glyphs))
    font.setupCharacterMap(cmap)
    font.setupGlyf(glyphs)
    font.setupHorizontalMetrics(metrics)
    font.setupHorizontalHeader(ascent=850, descent=-150)
    font.setupNameTable(
        dict(
            familyName="Miru Twemoji",
            styleName="Regular",
            uniqueFontIdentifier="MiruTwemoji-17.0.3",
            fullName="Miru Twemoji",
            psName="MiruTwemoji",
            copyright="Twemoji graphics by Twitter, Inc. and other contributors. CC BY 4.0.",
            licenseInfoURL="https://creativecommons.org/licenses/by/4.0/",
        )
    )
    font.setupOS2(
        sTypoAscender=850,
        sTypoDescender=-150,
        usWinAscent=850,
        usWinDescent=150,
        fsType=0,
    )
    font.setupPost()
    f = font.font
    f["COLR"] = buildCOLR(layers, version=0, glyphMap=f.getReverseGlyphMap())
    f["CPAL"] = buildCPAL([[tuple(v / 255 for v in color) for color in colors]])
    # Some paragraph engines discard a variation selector when a typeface is
    # reached by fallback. Encoding selectors as shaping inputs also works in
    # engines that use only the nominal Unicode cmap during fallback.
    variants = []
    for cp in sorted(variation_bases & cmap.keys()):
        variants.append(f"sub {cmap[cp]} vsfe0f by {singles.get(cp,cmap[cp])};")
        variants.append(f"sub {cmap[cp]} vsfe0e by {alternatives.get(cp,cmap[cp])};")

    def input_glyph(cp):
        return (
            "[" + singles[cp] + " " + alternatives[cp] + "]"
            if cp in alternatives
            else cmap[cp]
        )

    rules = [
        "sub " + " ".join(input_glyph(cp) for cp in seq) + " by " + name + ";"
        for seq, name in sorted(sequences.items(), key=lambda p: (-len(p[0]), p[0]))
    ]
    addOpenTypeFeaturesFromString(
        f,
        "languagesystem DFLT dflt; feature ccmp { lookup presentations {\n"
        + "\n".join(variants)
        + "\n} presentations; lookup sequences {\n"
        + "\n".join(rules)
        + "\n} sequences; } ccmp;",
    )
    f.recalcTimestamp = False
    f["head"].created = f["head"].modified = 3800000000
    f.save(out)
    print(
        len(files),
        "assets,",
        len(paths),
        "unique vector contours,",
        len(sequences),
        "sequences",
    )


def build_presentation_faces(resources, font_dir, dart_output):
    """Pin single-grapheme variation presentation for CanvasKit."""
    from fontTools import subset
    from fontTools.ttLib import TTFont

    f = TTFont(font_dir / "Twemoji.ttf")
    bases = sorted(
        {
            int(line.split()[0], 16)
            for line in (resources / "emoji-variation-sequences.txt")
            .read_text()
            .splitlines()
            if line.strip() and not line.startswith("#")
        }
    )
    bases = [
        cp
        for cp in bases
        if f"e{cp:x}" in f["COLR"].ColorLayers and f"e{cp:x}text" in f["glyf"]
    ]
    for variant, suffix in [("Color", ""), ("Text", "text")]:
        f = TTFont(font_dir / "Twemoji.ttf")
        cmap = {cp: f"e{cp:x}{suffix}" for cp in bases}
        FontBuilder(font=f).setupCharacterMap(cmap)
        opts = subset.Options()
        opts.name_IDs = ["*"]
        ss = subset.Subsetter(options=opts)
        ss.populate(unicodes=bases)
        ss.subset(f)
        f["name"].setName(f"Miru Twemoji {variant}", 1, 3, 1, 0x409)
        f["name"].setName(f"MiruTwemoji-{variant}", 6, 3, 1, 0x409)
        f.save(font_dir / f"Twemoji{variant}.ttf")
    (dart_output).write_text(
        "// Standardized Unicode 17 presentation bases with official Twemoji artwork.\n"
        "// Generated by tool/design_assets/build_twemoji.py.\n"
        "const emojiPresentationBases = <int>{\n"
        + "".join(f"  0x{cp:x},\n" for cp in bases)
        + "};\n"
    )


if __name__ == "__main__":
    resources = Path(sys.argv[1])
    font_dir = Path(sys.argv[2])
    build(resources, font_dir / "Twemoji.ttf")
    build_presentation_faces(resources, font_dir, Path(sys.argv[3]))
