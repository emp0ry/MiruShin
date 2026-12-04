"""Prepare the bundled text faces from the pinned upstream fonts and Twemoji.ttf.

The regional CJK overlays contain only cmap differences in the source OTC.
Keep shaping tables for complex scripts and native Unicode text throughout.
"""

from pathlib import Path
from tempfile import NamedTemporaryFile
import subprocess, sys
from fontTools.ttLib import TTFont, TTCollection
from fontTools.ttLib.tables import otTables
from fontTools.colorLib.builder import buildCOLR
from fontTools.otlLib.builder import buildLigatureSubstSubtable, buildLookup
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools import unicodedata
from build_twemoji import add_variants, unicode_properties


def subset(source, dest, points, *options):
    with NamedTemporaryFile(mode="w") as f:
        f.write(",".join(f"{cp:X}" for cp in sorted(points)))
        f.flush()
        subprocess.run(
            [
                "hb-subset",
                str(source),
                "--unicodes-file=" + f.name,
                "--name-IDs=*",
                "--layout-features=*",
                "--glyph-names",
                "--output-file=" + str(dest),
                *options,
            ],
            check=True,
        )


def rename(f, family, style="Regular"):
    for table in list(f["name"].names):
        value = {
            1: family,
            2: style,
            3: family + " " + style,
            4: family + " " + style,
            6: (family + "-" + style).replace(" ", ""),
            16: family,
            17: style,
        }.get(table.nameID)
        if value is not None:
            table.string = value.encode(table.getEncoding())


def cjk(resources, out):
    path = resources / "CJK.ttc"
    faces = TTCollection(path, lazy=True).fonts[:5]
    base = faces[2].getBestCmap()
    relevant = {
        cp
        for cp in base
        if unicodedata.script(chr(cp))
        in {"Hani", "Hira", "Kana", "Hang", "Bopo", "Yiii"}
        or 0x3000 <= cp <= 0x303F
        or 0xFF01 <= cp <= 0xFFEF
    }
    for i, region in enumerate(["JP", "KR", "SC", "TC", "HK"]):
        face = faces[i]
        cmap = face.getBestCmap()
        reference = faces[
            {"JP": 2, "KR": 0, "SC": 2, "TC": 2, "HK": 3}[region]
        ].getBestCmap()
        pts = (
            relevant
            if region == "SC"
            else {cp for cp in relevant if cmap.get(cp) != reference.get(cp)}
        )
        dest = out / f"Han{region}.otf"
        subset(
            path,
            dest,
            pts,
            f"--face-index={i}",
            "--layout-features=ccmp,ljmo,vjmo,tjmo,vert,vrt2",
        )
        f = TTFont(dest)
        rename(f, "Miru Han " + region)
        f.save(dest)
        print(region, len(pts), dest.stat().st_size, flush=True)


def add_keycap_lookup(f, rules):
    gsub = f["GSUB"].table
    # Append to existing ccmp (if absent, add a dedicated required feature).
    lookup = buildLookup([buildLigatureSubstSubtable(rules)])
    index = len(gsub.LookupList.Lookup)
    gsub.LookupList.Lookup.append(lookup)
    gsub.LookupList.LookupCount = index + 1
    targets = [
        (i, r.Feature)
        for i, r in enumerate(gsub.FeatureList.FeatureRecord)
        if r.FeatureTag == "ccmp"
    ]
    if not targets:
        rec = otTables.FeatureRecord()
        rec.FeatureTag = "ccmp"
        rec.Feature = otTables.Feature()
        rec.Feature.FeatureParams = None
        rec.Feature.LookupListIndex = []
        targets = [(len(gsub.FeatureList.FeatureRecord), rec.Feature)]
        gsub.FeatureList.FeatureRecord.append(rec)
        gsub.FeatureList.FeatureCount = len(gsub.FeatureList.FeatureRecord)
    for _, feat in targets:
        feat.LookupListIndex.insert(0, index)
        feat.LookupCount = len(feat.LookupListIndex)
    for sr in gsub.ScriptList.ScriptRecord:
        for ls in [
            sr.Script.DefaultLangSys,
            *[a.LangSys for a in sr.Script.LangSysRecord],
        ]:
            if ls is not None and not any(i in ls.FeatureIndex for i, _ in targets):
                ls.FeatureIndex.append(targets[0][0])
                ls.FeatureCount = len(ls.FeatureIndex)


def primary(resources, out, emoji):
    default_emoji = unicode_properties(
        resources / "emoji-data.txt", "Emoji_Presentation"
    )
    e = TTFont(emoji)
    emap = e.getBestCmap()
    for source in sorted((resources / "mplusrounded1c").glob("*.ttf")):
        style = source.stem.split("-")[-1]
        dest = out / ("Rounded" + style + ".ttf")
        orig = TTFont(source).getBestCmap()
        points = {
            cp
            for cp in orig
            if cp not in default_emoji
            and unicodedata.script(chr(cp))
            not in {"Arab", "Hebr", "Beng", "Deva", "Thai", "Armn", "Geor", "Hang"}
        }
        subset(source, dest, points)
        f = TTFont(dest)
        rename(f, "Miru Rounded", style)
        cmap = f.getBestCmap()
        # Variation selectors and keycaps must shape with their base even when
        # the text face already covers the base. Share the other artwork via fallback.
        keybases = list(map(ord, "#*0123456789"))
        color_glyphs = e["COLR"].ColorLayers
        compatible = {
            cp: f"e{cp:x}"
            for cp in cmap.keys() & emap.keys()
            if f"e{cp:x}" in color_glyphs
        }
        caps = {cp: "e" + f"{cp:x}_20e3" for cp in keybases}
        art = {n: color_glyphs[n] for n in [*compatible.values(), *caps.values()]}
        glyphs = set(art) | {
            record.name for records in art.values() for record in records
        }
        for name in sorted(glyphs):
            f["glyf"][name] = e["glyf"][name]
            f["hmtx"][name] = e["hmtx"][name]
        mark = "combiningKeycap"
        f["glyf"][mark] = TTGlyphPen(None).glyph()
        f["hmtx"][mark] = (0, 0)
        for table in f["cmap"].tables:
            if table.isUnicode() and table.format in (4, 12):
                table.cmap[0x20E3] = mark
        add_variants(
            f,
            {
                0xFE0F: [*compatible.items(), *[(cp, None) for cp in keybases]],
                0xFE0E: [(cp, None) for cp in compatible],
            },
        )
        add_keycap_lookup(f, {(cmap[cp], mark): glyph for cp, glyph in caps.items()})
        f["COLR"] = buildCOLR(
            {n: [(r.name, r.colorID) for r in records] for n, records in art.items()},
            version=0,
            glyphMap=f.getReverseGlyphMap(),
        )
        f["CPAL"] = e["CPAL"]
        f.save(dest)
        print(style, len(points), len(art), flush=True)


def build(resources, out):
    cjk(resources, out)
    for name, script in [
        ("NotoSans", ""),
        ("NotoSansArmenian", "Armn"),
        ("NotoSansGeorgian", "Geor"),
        ("NotoSansArabic", "Arab"),
        ("NotoSansHebrew", "Hebr"),
        ("NotoSansThai", "Thai"),
        ("NotoSansDevanagari", "Deva"),
        ("NotoSansBengali", "Beng"),
        ("JetBrainsMono", ""),
    ]:
        source = next((resources / name.lower()).glob("*.ttf"))
        font = TTFont(source)
        points = set(font.getBestCmap())
        if script:
            points = {
                cp
                for cp in points
                if unicodedata.script(chr(cp)) in {script, "Zinh", "Zyyy"}
            }
        dest = out / (name + ".ttf")
        subset(
            source,
            dest,
            points,
            (
                "--variations=wght=400 wdth=100"
                if name != "JetBrainsMono"
                else "--variations=wght=500"
            ),
        )
        print(name, len(points), flush=True)
    primary(resources, out, out / "Twemoji.ttf")
    from fontTools import subset as font_subset

    symbols = TTFont(resources / "Symbols.ttf")
    options = font_subset.Options()
    options.name_IDs = ["*"]
    shaper = font_subset.Subsetter(options=options)
    shaper.populate(unicodes=symbols.getBestCmap())
    shaper.subset(symbols)
    symbols.save(out / "NotoSansSymbols2.ttf")


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
