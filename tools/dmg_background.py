#!/usr/bin/env python3
"""Draws the background of the installer disk image: the app's grey-black with green and purple glows,
an arrow from the app to Applications, and the copyright line in small text.

    python3 tools/dmg_background.py OUT_DIR     # writes bg.png (660×400) and bg@2x.png (1320×800)

Icon positions must match tools/make_dmg.sh (app at 165,190; Applications at 495,190). Needs Pillow.
"""
import random, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 660, 400
APP_X, APPS_X, ICON_Y = 165, 495, 190
LABEL_Y = 265                 # middle of the name Finder draws under each icon
CENTER = (30, 31, 35)
G, G2 = (91, 209, 110), (38, 150, 78)
P, P2 = (140, 82, 242), (88, 46, 190)
FONT = "/System/Library/Fonts/SFNSRounded.ttf"


def font(size, weight):
    f = ImageFont.truetype(FONT, size)
    f.set_variation_by_name(weight)
    return f


def draw(scale):
    w, h = W * scale, H * scale
    img = Image.new("RGB", (w, h), (15, 16, 19))
    glow = Image.new("RGB", (w, h), (15, 16, 19))
    d = ImageDraw.Draw(glow)
    for (fx, fy), c in zip([(0.0, 0.05), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)], [G, P2, P, G2]):
        r = 0.42 * w
        d.ellipse((fx * w - r, fy * h - r, fx * w + r, fy * h + r), fill=c)
    img = Image.blend(img, glow.filter(ImageFilter.GaussianBlur(70 * scale)), 0.8)
    # grey-black centre
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).ellipse((0.12 * w, 0.04 * h, 0.88 * w, 0.96 * h), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(60 * scale)).point(lambda v: min(255, int(v * 1.3)))
    img = Image.composite(Image.new("RGB", (w, h), CENTER), img, mask)
    img = Image.blend(img, Image.effect_noise((w, h), 14).convert("RGB"), 0.03).convert("RGBA")

    over = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(over)
    s = scale

    def centred(text, y, f, fill):
        d.text(((w - d.textlength(text, font=f)) / 2, y * s), text, font=f, fill=fill)

    centred("Soundmap Stat Tools", 34, font(26 * s, "Heavy"), (255, 255, 255, 255))
    centred("Drag the app into Applications to install it", 70, font(14 * s, "Medium"), (255, 255, 255, 185))

    # arrow from the app to Applications
    x0, x1, y = (APP_X + 78) * s, (APPS_X - 78) * s, (ICON_Y - 8) * s
    d.rounded_rectangle((x0, y - 3 * s, x1 - 14 * s, y + 3 * s), 3 * s, fill=G + (255,))
    d.polygon([(x1, y), (x1 - 20 * s, y - 13 * s), (x1 - 20 * s, y + 13 * s)], fill=G + (255,))

    # Finder draws the icon names in black over a background picture, so give each a light pill to sit on
    for cx, label_w in [(APP_X, 156), (APPS_X, 104)]:
        d.rounded_rectangle(((cx - label_w / 2) * s, (LABEL_Y - 12) * s, (cx + label_w / 2) * s, (LABEL_Y + 12) * s),
                            12 * s, fill=(236, 237, 241, 235))

    centred("© 2026 ZephyrPotts. Released under the MIT License.", 352, font(11 * s, "Medium"), (255, 255, 255, 150))
    centred("Unofficial, not affiliated with or endorsed by Soundmap.", 368, font(11 * s, "Medium"), (255, 255, 255, 120))
    img.alpha_composite(over)
    return img.convert("RGB")


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "."
    draw(1).save(f"{out}/bg.png")
    draw(2).save(f"{out}/bg@2x.png")
    print("saved", out)
