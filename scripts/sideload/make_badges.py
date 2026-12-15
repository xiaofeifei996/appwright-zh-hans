"""Generate the "Add to SideStore/AltStore" README badges as self-contained SVGs.

usage: python3 -I scripts/sideload/make_badges.py --font-small Inter-Medium.otf --font-large Inter-SemiBold.otf
Needs fontTools. Text is converted to paths, so the SVGs render the same everywhere (GitHub serves them through
<img>, where web fonts and external references don't load). The badges were drawn with Inter 4.0 (SIL OFL).
Writes site/badges/{light,dark}/{sidestore,altstore}.svg. "light" is for light pages (black badge), "dark" for
dark pages (white badge).
"""
import argparse
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[2]
HEIGHT = 56
RADIUS = 14
PAD_X = 18
GLYPH = 28            # the plus-in-a-rounded-square icon, square side
GAP = 11              # icon to text
SMALL = (11.5, 21.5)  # font size, baseline y of "Add to"
LARGE = (20.0, 41.0)  # font size, baseline y of the store name
THEMES = {
    "light": {"bg": "#000000", "fg": "#ffffff", "stroke": "#a6a6a6"},
    "dark": {"bg": "#ffffff", "fg": "#000000", "stroke": "#a6a6a6"},
}
STORES = {"sidestore": "SideStore", "altstore": "AltStore"}


def text_path(font: TTFont, text: str, size: float, x: float, baseline: float) -> tuple[str, float]:
    """Return (SVG path data, advance width in px) for text set at size with its baseline at (x, baseline)."""
    glyphs = font.getGlyphSet()
    cmap = font.getBestCmap()
    scale = size / font["head"].unitsPerEm
    pen = SVGPathPen(glyphs)
    cursor = 0.0
    for ch in text:
        name = cmap[ord(ch)]
        glyphs[name].draw(TransformPen(pen, (scale, 0, 0, -scale, x + cursor * scale, baseline)))
        cursor += glyphs[name].width
    return pen.getCommands(), cursor * scale


def icon(x: float, colour: str) -> str:
    y = (HEIGHT - GLYPH) / 2
    cx, cy, arm = x + GLYPH / 2, HEIGHT / 2, GLYPH * 0.24
    return (
        f'<rect x="{x + 1.25:g}" y="{y + 1.25:g}" width="{GLYPH - 2.5:g}" height="{GLYPH - 2.5:g}" rx="7" '
        f'fill="none" stroke="{colour}" stroke-width="2.5"/>'
        f'<path d="M{cx:g} {cy - arm:g}V{cy + arm:g}M{cx - arm:g} {cy:g}H{cx + arm:g}" '
        f'stroke="{colour}" stroke-width="2.5" stroke-linecap="round"/>'
    )


def badge(small: TTFont, large: TTFont, store: str, theme: dict[str, str]) -> str:
    text_x = PAD_X + GLYPH + GAP
    add_d, add_w = text_path(small, "Add to", SMALL[0], text_x, SMALL[1])
    name_d, name_w = text_path(large, store, LARGE[0], text_x, LARGE[1])
    width = round(text_x + max(add_w, name_w) + PAD_X + 2)
    label = f"Add to {store}"
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{HEIGHT}" '
        f'viewBox="0 0 {width} {HEIGHT}" role="img" aria-label="{label}">'
        f"<title>{label}</title>"
        f'<rect x="0.5" y="0.5" width="{width - 1}" height="{HEIGHT - 1}" rx="{RADIUS}" '
        f'fill="{theme["bg"]}" stroke="{theme["stroke"]}"/>'
        f'{icon(PAD_X, theme["fg"])}'
        f'<path fill="{theme["fg"]}" d="{add_d}"/>'
        f'<path fill="{theme["fg"]}" d="{name_d}"/>'
        "</svg>\n"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--font-small", required=True, help='font for "Add to"')
    parser.add_argument("--font-large", required=True, help="font for the store name")
    args = parser.parse_args()
    small, large = TTFont(args.font_small), TTFont(args.font_large)
    for theme_name, theme in THEMES.items():
        out = ROOT / "site" / "badges" / theme_name
        out.mkdir(parents=True, exist_ok=True)
        for slug, store in STORES.items():
            (out / f"{slug}.svg").write_text(badge(small, large, store, theme))
            print(f"wrote {out.relative_to(ROOT)}/{slug}.svg")


if __name__ == "__main__":
    main()
