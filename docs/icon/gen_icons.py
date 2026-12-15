#!/usr/bin/env python3
"""Generate the Appwright app-icon SVGs: the "blueprint" direction.

usage: gen_icons.py OUT_DIR

Writes blueprint-{hero,becoming,exploded}.svg (three concepts) and
appwright-{light,dark,tinted}.svg (the shipped concept in the three iOS 18
appearances: dark on a transparent background, tinted as grayscale on black).
Render with rsvg-convert. Earlier wood/craft concepts live in git history.
"""
from __future__ import annotations

import math
import sys
from dataclasses import dataclass
from pathlib import Path

SIZE = 1024
C = SIZE / 2

Point = tuple[float, float]


@dataclass(frozen=True)
class Palette:
    bg: tuple[tuple[float, str], ...] | None   # radial stops; None = transparent
    line: str          # primary drawing line
    soft: str          # construction / dimension line
    grid: str
    grid_opacity: float
    fill: tuple[tuple[float, str], ...]        # the "real" (built) tile
    gloss: str
    gloss_opacity: float


PALETTES = {
    "light": Palette(
        bg=((0, "#2370D2"), (0.55, "#1450A6"), (1, "#0A2C6A")),
        line="#F4FBFF", soft="#B9E4FF", grid="#9FD3FF", grid_opacity=0.16,
        fill=((0, "#FFFFFF"), (1, "#CDE9FF")), gloss="#FFFFFF", gloss_opacity=0.55,
    ),
    "dark": Palette(
        bg=None,
        line="#CDEBFF", soft="#7FC4F5", grid="#7FC4F5", grid_opacity=0.0,
        fill=((0, "#8FD0FF"), (1, "#2F8CE0")), gloss="#FFFFFF", gloss_opacity=0.35,
    ),
    "tinted": Palette(
        bg=((0, "#000000"), (1, "#000000")),
        line="#E6E6E6", soft="#9A9A9A", grid="#FFFFFF", grid_opacity=0.0,
        fill=((0, "#FFFFFF"), (1, "#D0D0D0")), gloss="#FFFFFF", gloss_opacity=0.4,
    ),
}


# ---------------------------------------------------------------- svg helpers
def svg(defs: list[str], body: list[str]) -> str:
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" '
        f'viewBox="0 0 {SIZE} {SIZE}">\n<defs>\n' + "\n".join(defs)
        + "\n</defs>\n" + "\n".join(body) + "\n</svg>\n"
    )


def stops(pairs) -> str:
    return "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in pairs)


def common_defs(p: Palette) -> list[str]:
    defs = [f'<linearGradient id="fill" x1="0" y1="0" x2="0.3" y2="1">{stops(p.fill)}</linearGradient>']
    if p.bg:
        defs.append(f'<radialGradient id="bg" cx="0.42" cy="0.3" r="0.95">{stops(p.bg)}</radialGradient>')
    return defs


def background(p: Palette, grid: str = "square") -> list[str]:
    if not p.bg:
        return []
    out = [f'<rect width="{SIZE}" height="{SIZE}" fill="url(#bg)"/>']
    if p.grid_opacity:
        out.append(grid_lines(p, grid))
    return out


def grid_lines(p: Palette, kind: str) -> str:
    minor, major = 32, 128
    paths = []
    if kind == "iso":
        t = math.tan(math.radians(30))
        for k in range(-2 * SIZE, 2 * SIZE, minor * 2):
            w = 3 if k % (major * 2) == 0 else 1.5
            paths.append((f"M0 {k} L{SIZE} {k + SIZE * t}", w))
            paths.append((f"M0 {k + SIZE * t} L{SIZE} {k}", w))
    else:
        for k in range(0, SIZE + 1, minor):
            w = 3 if k % major == 0 else 1.5
            paths.append((f"M{k} 0 V{SIZE}", w))
            paths.append((f"M0 {k} H{SIZE}", w))
    return (f'<g stroke="{p.grid}" opacity="{p.grid_opacity}" fill="none">'
            + "".join(f'<path d="{d}" stroke-width="{w}"/>' for d, w in paths) + "</g>")


def line(a: Point, b: Point, colour: str, width: float, dash: str | None = None, cap="butt") -> str:
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return (f'<line x1="{a[0]:.1f}" y1="{a[1]:.1f}" x2="{b[0]:.1f}" y2="{b[1]:.1f}" '
            f'stroke="{colour}" stroke-width="{width}" stroke-linecap="{cap}"{d}/>')


def arrow(tip: Point, toward: Point, colour: str, length=34.0, width=22.0) -> str:
    """Filled arrowhead with its point at tip, opening back toward `toward`."""
    dx, dy = toward[0] - tip[0], toward[1] - tip[1]
    n = math.hypot(dx, dy)
    ux, uy = dx / n, dy / n
    bx, by = tip[0] + ux * length, tip[1] + uy * length
    px, py = -uy * width / 2, ux * width / 2
    return (f'<path d="M{tip[0]:.1f},{tip[1]:.1f} L{bx + px:.1f},{by + py:.1f} '
            f'L{bx - px:.1f},{by - py:.1f}Z" fill="{colour}"/>')


def dimension(a: Point, b: Point, colour: str, width=7.0) -> list[str]:
    return [line(a, b, colour, width), arrow(a, b, colour), arrow(b, a, colour)]


def cross(c: Point, colour: str, arm=22.0, width=5.0) -> list[str]:
    x, y = c
    return [line((x - arm, y), (x + arm, y), colour, width), line((x, y - arm), (x, y + arm), colour, width)]


@dataclass(frozen=True)
class Tile:
    x: float
    y: float
    s: float

    @property
    def r(self) -> float:          # iOS-like corner ratio
        return self.s * 0.2237

    def rect(self, **attrs) -> str:
        a = " ".join(f'{k.replace("_", "-")}="{v}"' for k, v in attrs.items())
        return f'<rect x="{self.x}" y="{self.y}" width="{self.s}" height="{self.s}" rx="{self.r:.1f}" {a}/>'


# ---------------------------------------------------------------- concept 1: hero
def hero(p: Palette) -> str:
    t = Tile(282, 282, 460)
    x0, y0, x1, y1 = t.x, t.y, t.x + t.s, t.y + t.s
    dim_y, dim_x = y0 - 86, x1 + 86
    rc = (x0 + t.r, y0 + t.r)                      # top-left corner arc centre
    on_arc = (rc[0] - t.r * math.cos(math.pi / 4), rc[1] - t.r * math.sin(math.pi / 4))
    body = background(p)
    body += [
        # centre lines (dash-dot) through the tile
        line((C, y0 - 40), (C, y1 + 60), p.soft, 5, "40 14 8 14"),
        line((x0 - 60, C), (x1 + 40, C), p.soft, 5, "40 14 8 14"),
        # extension lines
        line((x0, y0 - 24), (x0, dim_y - 26), p.soft, 5),
        line((x1, y0 - 24), (x1, dim_y - 26), p.soft, 5),
        line((x1 + 24, y0), (dim_x + 26, y0), p.soft, 5),
        line((x1 + 24, y1), (dim_x + 26, y1), p.soft, 5),
    ]
    body += dimension((x0, dim_y), (x1, dim_y), p.soft)
    body += dimension((dim_x, y0), (dim_x, y1), p.soft)
    # radius callout: centre mark, leader through the arc, shoulder
    body += cross(rc, p.soft)
    shoulder = (on_arc[0] - 70, on_arc[1] - 70)
    body += [
        line(rc, shoulder, p.soft, 6),
        arrow(on_arc, rc, p.line, 36, 24),
        line(shoulder, (shoulder[0] - 60, shoulder[1]), p.soft, 6),
        t.rect(fill="none", stroke=p.line, stroke_width=22),
    ]
    return svg(common_defs(p), body)


# ---------------------------------------------------------------- concept 2: becoming
def becoming(p: Palette) -> str:
    t = Tile(262, 262, 500)
    x0, y0, x1, y1 = t.x, t.y, t.x + t.s, t.y + t.s
    # the built (filled) part lies below/right of the diagonal through the tile
    off = 40
    built = f"M{x0 - off},{y1 + off} L{x1 + off},{y0 - off} L{SIZE},{y0 - off} L{SIZE},{SIZE} L0,{SIZE}Z"
    drawn = f"M0,0 L{SIZE},0 L{SIZE},{y0 - off} L{x1 + off},{y0 - off} L{x0 - off},{y1 + off} L0,{y1 + off}Z"
    defs = common_defs(p) + [
        f'<clipPath id="built"><path d="{built}"/></clipPath>',
        f'<clipPath id="drawn"><path d="{drawn}"/></clipPath>',
        f'<clipPath id="tile">{t.rect()}</clipPath>',
        '<linearGradient id="gloss" x1="0" y1="0" x2="0" y2="1">'
        f'<stop offset="0" stop-color="{p.gloss}" stop-opacity="{p.gloss_opacity}"/>'
        f'<stop offset="1" stop-color="{p.gloss}" stop-opacity="0"/></linearGradient>',
        '<filter id="lift" x="-20%" y="-20%" width="140%" height="150%">'
        '<feDropShadow dx="0" dy="16" stdDeviation="20" flood-color="#021A45" flood-opacity="0.45"/></filter>',
    ]
    construction = [
        line((x0, y0), (x1, y1), p.soft, 5),                          # diagonal
        f'<circle cx="{C}" cy="{C}" r="{t.s * 0.31:.1f}" fill="none" stroke="{p.soft}" stroke-width="5"/>',
        f'<circle cx="{x0 + t.r}" cy="{y0 + t.r}" r="{t.r:.1f}" fill="none" stroke="{p.soft}" stroke-width="4" stroke-dasharray="14 10"/>',
        line((C, y0 - 60), (C, y1), p.soft, 5, "40 14 8 14"),
        line((x0 - 60, C), (x1, C), p.soft, 5, "40 14 8 14"),
    ]
    body = background(p)
    body += [
        # drawn half: outline + construction + dimensions
        '<g clip-path="url(#drawn)">',
        *construction,
        *cross((x0 + t.r, y0 + t.r), p.soft),
        line((x0, y0 - 24), (x0, y0 - 112), p.soft, 5),
        *dimension((x0, y0 - 86), (C + 60, y0 - 86), p.soft),
        line((x0 - 24, y0), (x0 - 112, y0), p.soft, 5),
        *dimension((x0 - 86, y0), (x0 - 86, C + 60), p.soft),
        t.rect(fill="none", stroke=p.line, stroke_width=20),
        "</g>",
        # built half: the real, glossy tile
        '<g clip-path="url(#built)">',
        f'<g filter="url(#lift)">{t.rect(fill="url(#fill)", stroke=p.line, stroke_width=20)}</g>',
        f'<g clip-path="url(#tile)"><rect x="{x0}" y="{y0}" width="{t.s}" height="{t.s * 0.5}" fill="url(#gloss)"/></g>',
        "</g>",
        # the cut: a crisp seam where drawing becomes tile
        f'<g clip-path="url(#tile)">{line((x0 - off, y1 + off), (x1 + off, y0 - off), p.line, 6)}</g>',
    ]
    return svg(defs, body)


# ---------------------------------------------------------------- concept 2, redrafted
# Every construction line lands on a real feature of the tile:
#   - the diagonal runs between the 45-degree points of two opposite corner arcs,
#     through both arc centres and the tile centre;
#   - the large circle is inscribed in the square of the four corner-arc centres:
#     it touches the lines through those centres where the centre lines cross them;
#   - the dashed circle is the top-left corner arc completed, with its centre marked;
#   - centre lines run through the tile centre and stop a short, fixed overshoot
#     past the outline.
THIN = 5.0            # construction lines share one weight
OUTLINE = 20.0


def app_icon(p: Palette) -> str:
    t = Tile(262, 262, 500)
    x0, y0, x1, y1 = t.x, t.y, t.x + t.s, t.y + t.s
    r = t.s * 0.2237
    rc = (x0 + r, y0 + r)                                   # top-left corner-arc centre
    k = r / math.sqrt(2)
    diag_a, diag_b = (rc[0] - k, rc[1] - k), (x1 - r + k, y1 - r + k)   # 45-degree arc points
    circle_r = C - rc[0]
    off = 40
    built = f"M{x0 - off},{y1 + off} L{x1 + off},{y0 - off} L{SIZE},{y0 - off} L{SIZE},{SIZE} L0,{SIZE}Z"
    drawn = f"M0,0 L{SIZE},0 L{SIZE},{y0 - off} L{x1 + off},{y0 - off} L{x0 - off},{y1 + off} L0,{y1 + off}Z"
    defs = common_defs(p) + [
        f'<clipPath id="built"><path d="{built}"/></clipPath>',
        f'<clipPath id="drawn"><path d="{drawn}"/></clipPath>',
        f'<clipPath id="tile">{t.rect()}</clipPath>',
        '<linearGradient id="gloss" x1="0" y1="0" x2="0" y2="1">'
        f'<stop offset="0" stop-color="{p.gloss}" stop-opacity="{p.gloss_opacity}"/>'
        f'<stop offset="1" stop-color="{p.gloss}" stop-opacity="0"/></linearGradient>',
        '<filter id="lift" x="-20%" y="-20%" width="140%" height="150%">'
        '<feDropShadow dx="0" dy="16" stdDeviation="20" flood-color="#021A45" flood-opacity="0.45"/></filter>',
    ]
    construction = [
        line(diag_a, diag_b, p.soft, THIN),
        f'<circle cx="{C}" cy="{C}" r="{circle_r:.2f}" fill="none" stroke="{p.soft}" stroke-width="{THIN}"/>',
        f'<circle cx="{rc[0]:.2f}" cy="{rc[1]:.2f}" r="{r:.2f}" fill="none" stroke="{p.soft}" stroke-width="4" stroke-dasharray="14 10"/>',
        line((C, y0), (C, y1), p.soft, THIN, "40 14 8 14"),
        line((x0, C), (x1, C), p.soft, THIN, "40 14 8 14"),
        *cross(rc, p.soft, width=THIN),
    ]
    body = background(p)
    body += [
        '<g clip-path="url(#drawn)">',
        *construction,
        t.rect(fill="none", stroke=p.line, stroke_width=OUTLINE),
        "</g>",
        '<g clip-path="url(#built)">',
        f'<g filter="url(#lift)">{t.rect(fill="url(#fill)", stroke=p.line, stroke_width=OUTLINE)}</g>',
        f'<g clip-path="url(#tile)"><rect x="{x0}" y="{y0}" width="{t.s}" height="{t.s * 0.5}" fill="url(#gloss)"/></g>',
        "</g>",
        f'<g clip-path="url(#tile)">{line((x0 - off, y1 + off), (x1 + off, y0 - off), p.line, 6)}</g>',
    ]
    return svg(defs, body)


# ---------------------------------------------------------------- concept 3: exploded isometric
def rounded_square(s: float, r: float, n=24) -> list[Point]:
    """Outline of a centred rounded square in local coords, clockwise."""
    h = s / 2 - r
    pts: list[Point] = []
    for cx, cy, a0 in ((h, -h, -90), (h, h, 0), (-h, h, 90), (-h, -h, 180)):
        for i in range(n + 1):
            a = math.radians(a0 + 90 * i / n)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    return pts


def iso(pts: list[Point], cx: float, cy: float, lift: float = 0.0) -> list[Point]:
    k, j = math.cos(math.radians(30)), math.sin(math.radians(30))
    return [(cx + (x - y) * k, cy + (x + y) * j - lift) for x, y in pts]


def hull(pts: list[Point]) -> list[Point]:
    """Convex hull (monotone chain)."""
    pts = sorted(set(pts))

    def turn(o: Point, a: Point, b: Point) -> float:
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    def half(seq) -> list[Point]:
        out: list[Point] = []
        for q in seq:
            while len(out) >= 2 and turn(out[-2], out[-1], q) <= 0:
                out.pop()
            out.append(q)
        return out

    lower, upper = half(pts), half(reversed(pts))
    return lower[:-1] + upper[:-1]


def poly(pts: list[Point]) -> str:
    return "M" + " L".join(f"{x:.1f},{y:.1f}" for x, y in pts) + "Z"


def slab(pts: list[Point], cx, cy, base, thick, p: Palette, fill: str, width: float) -> list[str]:
    top = iso(pts, cx, cy, base + thick)
    bottom = iso(pts, cx, cy, base)
    return [
        f'<path d="{poly(hull(top + bottom))}" fill="{fill}" stroke="{p.line}" stroke-width="{width}" stroke-linejoin="round"/>',
        f'<path d="{poly(top)}" fill="none" stroke="{p.line}" stroke-width="{width * 0.7}" stroke-linejoin="round"/>',
    ]


def exploded(p: Palette) -> str:
    s, cx, cy = 420, C, C + 150
    base = rounded_square(s, s * 0.2237)
    face = rounded_square(s - 70, (s - 70) * 0.2237)
    thick, gap = 52, 190
    lo, hi = iso(base, cx, cy, thick), iso(face, cx, cy, thick + gap)
    # vertical construction lines from the floating face down to the slab
    ext = [min(hi, key=lambda q: q[0]), max(hi, key=lambda q: q[0]), max(hi, key=lambda q: q[1])]
    body = background(p, "iso")
    body += slab(base, cx, cy, 0, thick, p, "url(#bg)" if p.bg else "none", 14)
    body += [line(q, (q[0], q[1] + gap), p.soft, 5, "18 12") for q in ext]
    body += slab(face, cx, cy, thick + gap, 22, p, "url(#fill)", 10)
    # thickness dimension at the slab's right edge
    rx = max(lo, key=lambda q: q[0])
    body += dimension((rx[0] + 60, rx[1]), (rx[0] + 60, rx[1] + thick), p.soft, 5)
    body += [line((rx[0] + 16, rx[1]), (rx[0] + 84, rx[1]), p.soft, 4),
             line((rx[0] + 16, rx[1] + thick), (rx[0] + 84, rx[1] + thick), p.soft, 4)]
    return svg(common_defs(p), body)


CONCEPTS = {"hero": hero, "becoming": becoming, "exploded": exploded}


def main(out: Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    files = {f"blueprint-{name}.svg": fn(PALETTES["light"]) for name, fn in CONCEPTS.items()}
    files |= {f"appwright-{v}.svg": app_icon(PALETTES[v]) for v in PALETTES}
    for name, text in files.items():
        (out / name).write_text(text)
        print(out / name)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(Path(sys.argv[1]))
