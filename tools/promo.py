#!/usr/bin/env python3
"""Makes promo images for Soundmap Stat Tools: the game (in a phone frame) and the app window,
on a colourful background with a headline, a short description and three feature points.

    python3 tools/promo.py --game game.png --app app.png --out docs/promo-quests.png \
        --title "Quests on autopilot" --text "One sentence about it." \
        --points "First point|Second point|Third point" [--palette quests|trading|trader] \
        [--blur "x,y,w,h;..."] [--side-by-side]   # areas of the game picture to blur (fractions of its width/height, from the top-left)

Needs Pillow (pip3 install pillow).
"""
import argparse, random
from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 2560, 1440
BASE = (15, 16, 19)
CENTER = (30, 31, 35)      # grey-black in the middle of the background
INK = (255, 255, 255)
GREEN = (91, 209, 110)
FONT = "/System/Library/Fonts/SFNSRounded.ttf"
# The app's own colours: Soundmap green and the purple of its background glows, over its near-black base.
G, G2 = (91, 209, 110), (38, 150, 78)          # bright green, deep green
P, P2 = (140, 82, 242), (88, 46, 190)          # app purple, deep violet
PALETTES = {   # four glows at top-left, top-right, bottom-right, bottom-left — a different arrangement per slide
    "quests":  [G, P2, P, G2],
    "trading": [P, G2, G, P2],
    "trader":  [P2, P, G2, G],
    "stats":   [G2, G, P2, P],
}


def font(size, weight="Bold"):
    f = ImageFont.truetype(FONT, size)
    f.set_variation_by_name(weight)
    return f


def background(palette, seed):
    rnd = random.Random(seed)
    img = Image.new("RGB", (W, H), BASE)
    glow = Image.new("RGB", (W, H), BASE)
    d = ImageDraw.Draw(glow)
    spots = [(0.18, 0.15), (0.85, 0.2), (0.7, 0.9), (0.1, 0.95)]
    for (fx, fy), c in zip(spots, palette):
        r = rnd.randint(520, 720)
        x, y = fx * W + rnd.randint(-120, 120), fy * H + rnd.randint(-80, 80)
        d.ellipse((x - r, y - r, x + r, y + r), fill=c)
    glow = glow.filter(ImageFilter.GaussianBlur(260))
    img = Image.blend(img, glow, 0.85)
    # grey-black centre: the colours stay at the corners and edges
    mask = Image.new("L", (W, H), 0)
    ImageDraw.Draw(mask).ellipse((W * 0.10, H * 0.02, W * 0.90, H * 0.98), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(240)).point(lambda v: min(255, int(v * 1.35)))
    img = Image.composite(Image.new("RGB", (W, H), CENTER), img, mask)
    # a little grain so the gradient doesn't band
    noise = Image.effect_noise((W, H), 14).convert("RGB")
    return Image.blend(img, noise, 0.035)


def rounded(im, radius):
    mask = Image.new("L", im.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, im.width - 1, im.height - 1), radius, fill=255)
    out = im.convert("RGBA"); out.putalpha(mask)
    return out


def shadow(canvas, box, radius, blur=60, opacity=150, offset=(0, 30)):
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    x0, y0, x1, y1 = box
    ImageDraw.Draw(layer).rounded_rectangle((x0 + offset[0], y0 + offset[1], x1 + offset[0], y1 + offset[1]), radius, fill=(0, 0, 0, opacity))
    canvas.alpha_composite(layer.filter(ImageFilter.GaussianBlur(blur)))


def blur_areas(im, areas):
    for a in areas:
        x, y, w, h = [float(v) for v in a.split(",")]
        box = (int(x * im.width), int(y * im.height), int((x + w) * im.width), int((y + h) * im.height))
        im.paste(im.crop(box).filter(ImageFilter.GaussianBlur(18)), box)
    return im


def phone(game, height):
    """The game picture inside a simple black phone frame."""
    scale = height / game.height
    screen = game.resize((int(game.width * scale), height), Image.LANCZOS)
    bezel, r = 18, 78
    frame = Image.new("RGBA", (screen.width + 2 * bezel, screen.height + 2 * bezel), (0, 0, 0, 0))
    ImageDraw.Draw(frame).rounded_rectangle((0, 0, frame.width - 1, frame.height - 1), r + bezel, fill=(8, 8, 10, 255),
                                            outline=(70, 72, 80, 255), width=3)
    frame.alpha_composite(rounded(screen, r), (bezel, bezel))
    return frame


def wrap(draw, text, f, width):
    lines, line = [], ""
    for word in text.split():
        trial = (line + " " + word).strip()
        if draw.textlength(trial, font=f) <= width: line = trial
        else: lines.append(line); line = word
    return lines + [line] if line else lines


def make(a):
    canvas = background(PALETTES.get(a.palette, PALETTES["quests"]), a.palette).convert("RGBA")
    d = ImageDraw.Draw(canvas)

    # Left: headline, description, three points
    x, y, colw = 150, 250, 780
    for line in wrap(d, a.title, font(112, "Heavy"), colw):
        d.text((x, y), line, font=font(112, "Heavy"), fill=INK); y += 128
    y += 36
    for line in wrap(d, a.text, font(44, "Medium"), colw):
        d.text((x, y), line, font=font(44, "Medium"), fill=(255, 255, 255, 215)); y += 60
    y += 56
    for p in [p for p in a.points.split("|") if p.strip()]:
        lines = wrap(d, p.strip(), font(38, "Semibold"), colw - 70)
        d.ellipse((x, y + 12, x + 26, y + 38), fill=GREEN)
        for i, line in enumerate(lines):
            d.text((x + 52, y), line, font=font(38, "Semibold"), fill=INK); y += 50
        y += 26
    d.text((x, H - 130), "Soundmap Stat Tools", font=font(40, "Heavy"), fill=INK)
    d.text((x, H - 80), "Unofficial, not affiliated with Soundmap", font=font(28, "Medium"), fill=(255, 255, 255, 150))

    if a.side_by_side:
        # Phone and a wide app picture next to each other, nothing covered (for short, wide pictures)
        game = blur_areas(Image.open(a.game).convert("RGB"), [b for b in (a.blur or "").split(";") if b.strip()])
        game = game.crop((0, int(game.height * a.crop_top), game.width, game.height))
        ph = phone(game, 1100)
        px, py = 1000, (H - ph.height) // 2
        app = Image.open(a.app).convert("RGB")
        aw = W - 110 - (px + ph.width + 60)
        app = app.resize((aw, int(app.height * aw / app.width)), Image.LANCZOS)
        ax, ay = px + ph.width + 60, (H - app.height) // 2
        shadow(canvas, (ax, ay, ax + app.width, ay + app.height), 28)
        canvas.alpha_composite(rounded(app, 28), (ax, ay))
        shadow(canvas, (px, py, px + ph.width, py + ph.height), 96, blur=70, opacity=180)
        canvas.alpha_composite(ph, (px, py))
        canvas.convert("RGB").save(a.out, optimize=True)
        print("saved", a.out)
        return

    # Right: app window behind, phone in front
    app = Image.open(a.app).convert("RGB")
    aw = 1100
    app = app.resize((aw, int(app.height * aw / app.width)), Image.LANCZOS)
    if app.height > 1000:
        app = app.resize((int(app.width * 1000 / app.height), 1000), Image.LANCZOS)
    ax, ay = W - app.width - 120, (H - app.height) // 2 + 40
    shadow(canvas, (ax, ay, ax + app.width, ay + app.height), 28)
    canvas.alpha_composite(rounded(app, 28), (ax, ay))

    game = blur_areas(Image.open(a.game).convert("RGB"), [b for b in (a.blur or "").split(";") if b.strip()])
    # iPhone Mirroring's own toolbar sits above the phone screen: trim it off
    top = int(game.height * a.crop_top)
    game = game.crop((0, top, game.width, game.height))
    ph = phone(game, 1200)
    px, py = ax - int(ph.width * 0.55), (H - ph.height) // 2
    shadow(canvas, (px, py, px + ph.width, py + ph.height), 96, blur=70, opacity=180)
    canvas.alpha_composite(ph, (px, py))

    canvas.convert("RGB").save(a.out, optimize=True)
    print("saved", a.out)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    for k in ["game", "app", "out", "title", "text"]: ap.add_argument("--" + k, required=True)
    ap.add_argument("--points", default="")
    ap.add_argument("--palette", default="quests")
    ap.add_argument("--blur", default="")
    ap.add_argument("--side-by-side", action="store_true", help="phone and app next to each other (for a short, wide app picture)")
    ap.add_argument("--crop-top", type=float, default=0.054, help="fraction of the game picture to trim from the top (iPhone Mirroring toolbar)")
    make(ap.parse_args())
