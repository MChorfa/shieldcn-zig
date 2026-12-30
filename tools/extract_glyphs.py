#!/usr/bin/env python3
"""Turn font files into the Zig glyph tables in src/render/fonts/.

    npm install --prefix /tmp/fonts @fontsource/inter@6.0.2 \
        @fontsource/geist-sans@6.0.2 @fontsource/geist-mono@6.0.2
    pip install fonttools brotli
    tools/extract_glyphs.py /tmp/fonts/node_modules/@fontsource

Only use fonts whose license allows redistribution. These three are under the
SIL Open Font License; their license texts are in fonts/.
"""
import sys
import unicodedata
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

FONTS = {"inter": "inter", "geist": "geist-sans", "geist_mono": "geist-mono"}


def table(source: Path) -> str:
    font = TTFont(source)
    cmap, glyphs, hhea = font.getBestCmap(), font.getGlyphSet(), font["hhea"]

    def glyph(code: int) -> str:
        name = cmap[code]  # A missing ASCII glyph should stop the build, not draw a gap.
        pen = SVGPathPen(glyphs)
        glyphs[name].draw(TransformPen(pen, (1, 0, 0, -1, 0, 0)))  # SVG y points down
        return f'.{{ .advance_width = {font["hmtx"][name][0]}, .path = "{pen.getCommands()}" }}'

    # Accents, punctuation and currency. Marks that combine with a letter are left out,
    # because nothing here can position them.
    more = [c for c in sorted(cmap) if c >= 0xA0 and c != 0xAD and unicodedata.category(chr(c))[0] not in "MC"]
    out = [
        f"// Generated from {source.name} by tools/extract_glyphs.py. Do not edit.",
        "// License: SIL Open Font License 1.1, see fonts/.",
        'const Font = @import("../glyphs.zig").Font;',
        "",
        "pub const font: Font = .{",
        f"    .units_per_em = {font['head'].unitsPerEm},",
        f"    .ascent = {hhea.ascent},",
        f"    .descent = {-hhea.descent},",
        "    .ascii = &.{",
        *(f"        {glyph(c)}, // 0x{c:02X}" for c in range(0x20, 0x7F)),
        "    },",
        "    .more = &.{",
        *(f"        .{{ .code = 0x{c:04X}, .glyph = {glyph(c)} }}," for c in more),
        "    },",
    ]
    return "\n".join(out + ["};", ""])


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = Path(__file__).parent.parent / "src/render/fonts"
    out.mkdir(exist_ok=True)
    for name, package in FONTS.items():
        source = Path(sys.argv[1]) / package / "files" / f"{package}-latin-500-normal.woff2"
        (out / f"{name}.zig").write_text(table(source))
        print(f"wrote src/render/fonts/{name}.zig")


main()
