#!/usr/bin/env python3
"""Generate the app-icon and splash source images for Jadavil.

Produces:

  assets/branding/icon_source.png    1024x1024, gold "جداول" on opaque navy,
                                     framed by a thin ruled table motif
  assets/branding/splash_source.png  1024x1024, same wordmark on transparent

flutter_launcher_icons + flutter_native_splash consume these (config blocks in
pubspec.yaml). PIL does not shape Arabic, so the text goes through
arabic-reshaper + python-bidi first.

Usage:
    python3 tools/generate_icon.py
Then:
    fvm dart run flutter_launcher_icons && fvm dart run flutter_native_splash:create
Or run the "Regenerate branding" GitHub workflow, which does all three.

Deps: Pillow, arabic-reshaper, python-bidi.
"""
from __future__ import annotations

from pathlib import Path

import arabic_reshaper
from bidi.algorithm import get_display
from PIL import Image, ImageDraw, ImageFont

NAVY = (11, 37, 69, 255)  # #0B2545
GOLD = (201, 162, 75, 255)  # #C9A24B
CANVAS = 1024
WORDMARK = "جداول"

REPO_ROOT = Path(__file__).resolve().parent.parent
FONT = REPO_ROOT / "fonts" / "Amiri-Bold.ttf"
OUT_DIR = REPO_ROOT / "assets" / "branding"


def _shaped(text: str) -> str:
    return get_display(arabic_reshaper.reshape(text))


def _fit_font(draw: ImageDraw.ImageDraw, text: str, max_w: int) -> ImageFont.FreeTypeFont:
    size = 400
    while size > 40:
        font = ImageFont.truetype(str(FONT), size)
        l, t, r, b = draw.textbbox((0, 0), text, font=font)
        if r - l <= max_w:
            return font
        size -= 10
    return ImageFont.truetype(str(FONT), size)


def _render(background: tuple[int, int, int, int], with_frame: bool) -> Image.Image:
    img = Image.new("RGBA", (CANVAS, CANVAS), background)
    draw = ImageDraw.Draw(img)
    text = _shaped(WORDMARK)
    # Keep the wordmark inside the adaptive-icon safe zone (~66% of canvas).
    font = _fit_font(draw, text, int(CANVAS * 0.56))
    l, t, r, b = draw.textbbox((0, 0), text, font=font)
    x = (CANVAS - (r - l)) // 2 - l
    y = (CANVAS - (b - t)) // 2 - t
    draw.text((x, y), text, font=font, fill=GOLD)

    if with_frame:
        # Ruled "table" lines above and below the wordmark.
        inset = int(CANVAS * 0.24)
        w = 6
        for yy in (y + t - 60, y + b + 60):
            draw.line([(inset, yy), (CANVAS - inset, yy)], fill=GOLD, width=w)
    return img


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    _render(NAVY, with_frame=True).save(OUT_DIR / "icon_source.png")
    _render((0, 0, 0, 0), with_frame=False).save(OUT_DIR / "splash_source.png")
    print(f"wrote {OUT_DIR / 'icon_source.png'} and splash_source.png")


if __name__ == "__main__":
    main()
