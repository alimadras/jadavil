#!/usr/bin/env python3
"""Build Jadavil's app-icon and splash sources from the artwork.

Source: tools/branding/artwork.png (kept out of assets/ so it is not
bundled into the app) (2688x1512, the leather-bound book with
the "جداول" emblem on its cover, on white).

Produces, in assets/branding/:

  icon_source.png        1024x1024 opaque. The cover emblem, straightened from
                         its perspective ellipse into a circle, cut round, on
                         the leather colour. Legacy Android, iOS and web icons.
  icon_foreground.png    1024x1024 transparent. The same emblem cut round and
                         kept inside the adaptive icon's safe zone (66%);
                         the background is the leather colour (pubspec).
  splash_source.png      The whole book, cropped, on white: the pre-Android-12
                         and web splash (shown on white).
  splash12_source.png    1152x1152 transparent. The round emblem inside the
                         768 px circle Android 12+ shows.

flutter_launcher_icons + flutter_native_splash consume these (config blocks in
pubspec.yaml).

Usage:
    python3 tools/generate_icon.py
Then:
    fvm dart run flutter_launcher_icons && fvm dart run flutter_native_splash:create
Or run the "Regenerate branding" GitHub workflow, which does all three.

Deps: Pillow.
"""
from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "assets" / "branding"
ART = ROOT / "tools" / "branding" / "artwork.png"

# The emblem's outer ring on the cover, in artwork pixels: an ellipse (the
# book is photographed at an angle). Fitted by eye against an overlay.
CX, CY = 1386.0, 562.0
SEMI_A, SEMI_B = 308.0, 210.0
TILT_DEG = 10.0

# Turn of the straightened emblem so the lettering sits level (the circle
# has no "up" of its own after unwarping).
TURN_DEG = -30.0

# Margin around the ring in the straightened emblem (flourishes poke out).
MARGIN = 1.10

LEATHER = (32, 47, 63)  # median of the cover around the emblem


def straightened(art: Image.Image, size: int, ring_frac: float) -> Image.Image:
    """The emblem mapped from its ellipse to a circle of radius
    ring_frac * size / 2, centred in a size x size square."""
    r = ring_frac * size / 2
    t = math.radians(TILT_DEG)
    ca, sa = math.cos(t), math.sin(t)
    f = math.radians(TURN_DEG)
    cf, sf = math.cos(f), math.sin(f)
    # output (u, v) -> unit circle q = Rot(f) . ((u - s/2) / r, (v - s/2) / r)
    # -> source = c + Rot(t) . diag(a, b) . q
    m11, m12 = SEMI_A * ca, -SEMI_B * sa
    m21, m22 = SEMI_A * sa, SEMI_B * ca
    a11, a12 = (m11 * cf + m12 * sf) / r, (-m11 * sf + m12 * cf) / r
    a21, a22 = (m21 * cf + m22 * sf) / r, (-m21 * sf + m22 * cf) / r
    h = size / 2
    coeffs = (a11, a12, CX - (a11 + a12) * h, a21, a22, CY - (a21 + a22) * h)
    return art.transform((size, size), Image.Transform.AFFINE, coeffs, Image.Resampling.BICUBIC)


def round_mask(size: int, frac: float, feather: float = 2.0) -> Image.Image:
    big = size * 4
    m = Image.new("L", (big, big), 0)
    rr = frac * big / 2
    ImageDraw.Draw(m).ellipse((big / 2 - rr, big / 2 - rr, big / 2 + rr, big / 2 + rr), fill=255)
    return m.resize((size, size), Image.Resampling.LANCZOS).filter(ImageFilter.GaussianBlur(feather))


def book_crop(art: Image.Image) -> Image.Image:
    """The book (and its shadow) on white, cropped with some air."""
    grey = art.convert("L")
    ink = grey.point(lambda p: 255 if p < 225 else 0)
    x0, y0, x1, y1 = ink.getbbox()
    pad = int(0.04 * max(x1 - x0, y1 - y0))
    w, h = art.size
    box = (max(0, x0 - pad), max(0, y0 - pad), min(w, x1 + pad), min(h, y1 + pad))
    book = art.crop(box)
    side = max(book.size)
    sq = Image.new("RGB", (side, side), (255, 255, 255))
    sq.paste(book, ((side - book.width) // 2, (side - book.height) // 2))
    return sq.resize((1200, 1200), Image.Resampling.LANCZOS)


def main() -> None:
    art = Image.open(ART).convert("RGB")

    emblem = straightened(art, 1024, 1 / MARGIN)
    disc = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    disc.paste(emblem, (0, 0), round_mask(1024, 1.0, feather=3))

    # 1. Full icon: the round emblem on the leather colour, nearly edge to edge.
    icon = Image.new("RGBA", (1024, 1024), LEATHER + (255,))
    big = disc.resize((940, 940), Image.Resampling.LANCZOS)
    icon.alpha_composite(big, ((1024 - 940) // 2, (1024 - 940) // 2))
    icon.convert("RGB").save(OUT / "icon_source.png", optimize=True)

    # 2. Adaptive foreground: the round emblem within the 66% safe zone.
    fg = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    inner = disc.resize((660, 660), Image.Resampling.LANCZOS)
    fg.alpha_composite(inner, ((1024 - 660) // 2, (1024 - 660) // 2))
    fg.save(OUT / "icon_foreground.png", optimize=True)

    # 3. Splash (pre-12, web): the book on white.
    book_crop(art).save(OUT / "splash_source.png", optimize=True)

    # 4. Android 12+ splash: round emblem inside the visible 768 px circle.
    s12 = Image.new("RGBA", (1152, 1152), (0, 0, 0, 0))
    em = disc.resize((720, 720), Image.Resampling.LANCZOS)
    s12.alpha_composite(em, ((1152 - 720) // 2, (1152 - 720) // 2))
    s12.save(OUT / "splash12_source.png", optimize=True)
    print("wrote", ", ".join(p.name for p in sorted(OUT.glob("*_source.png")) + [OUT / "icon_foreground.png"]))


if __name__ == "__main__":
    main()
