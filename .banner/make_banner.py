#!/usr/bin/env python3
"""Generate the Nexus banner (1300x372) for Distribution Network.

Theme: dark space-industrial. A network of distribution hubs (nodes) linked by
freight routes, evoking the mod's core loop: collect -> sync -> distribute.
"""
import math
import random
from PIL import Image, ImageDraw, ImageFont, ImageFilter, ImageChops

W, H = 1300, 372
random.seed(7)  # deterministic layout

# ── Palette (X4-ish: deep blue void, cyan data, amber cargo) ──
BG_TOP, BG_BOT = (8, 14, 26), (3, 6, 12)
CYAN, AMBER = (74, 200, 226), (240, 168, 72)
FONT_DIR = "/usr/share/fonts/liberation/"


def load_font(name, size):
    """Load a Liberation font, falling back to PIL default if unavailable."""
    try:
        return ImageFont.truetype(FONT_DIR + name, size)
    except OSError:
        return ImageFont.load_default()


def vertical_gradient():
    """Return the base image: vertical gradient + subtle starfield."""
    img = Image.new("RGB", (W, H))
    px = img.load()
    for y in range(H):
        t = y / (H - 1)
        px_row = tuple(int(BG_TOP[c] + (BG_BOT[c] - BG_TOP[c]) * t) for c in range(3))
        for x in range(W):
            px[x, y] = px_row
    d = ImageDraw.Draw(img)
    for _ in range(220):
        x, y, v = random.randint(0, W), random.randint(0, H), random.randint(30, 90)
        d.point((x, y), fill=(v, v, v + 10))
    return img


# ── Build the distribution-network motif (central ref hub + satellites) ──
cx, cy = 880, 186
nodes = [(cx, cy, 16, AMBER)]
SAT = 7
for i in range(SAT):
    ang = (2 * math.pi * i / SAT) + 0.3
    rad = random.randint(120, 200)
    nx = int(cx + math.cos(ang) * rad)
    ny = int(cy + math.sin(ang) * rad * 0.62)
    nodes.append((nx, ny, random.randint(6, 11), CYAN))

# Glow layer: routes bloom additively under the crisp render.
glow = Image.new("RGB", (W, H), (0, 0, 0))
gd = ImageDraw.Draw(glow)
for nx, ny, _, _ in nodes[1:]:
    gd.line((cx, cy, nx, ny), fill=(28, 90, 110), width=2)
for i in range(1, len(nodes)):              # faint satellite mesh
    for j in range(i + 1, len(nodes)):
        if random.random() < 0.22:
            gd.line((nodes[i][0], nodes[i][1], nodes[j][0], nodes[j][1]),
                    fill=(18, 46, 60), width=1)
glow = glow.filter(ImageFilter.GaussianBlur(3))

base = ImageChops.add(vertical_gradient(), glow)
draw = ImageDraw.Draw(base)

# Crisp routes over the glow.
for nx, ny, _, _ in nodes[1:]:
    draw.line((cx, cy, nx, ny), fill=(46, 120, 142), width=2)

# Nodes, each with a soft halo.
for nx, ny, rad, col in nodes:
    halo = Image.new("RGB", (W, H), (0, 0, 0))
    ImageDraw.Draw(halo).ellipse(
        (nx - rad * 2, ny - rad * 2, nx + rad * 2, ny + rad * 2),
        fill=tuple(c // 3 for c in col))
    base = ImageChops.add(base, halo.filter(ImageFilter.GaussianBlur(rad)))
    draw = ImageDraw.Draw(base)
    draw.ellipse((nx - rad, ny - rad, nx + rad, ny + rad), fill=col)
    draw.ellipse((nx - rad // 2, ny - rad // 2, nx + rad // 2, ny + rad // 2),
                 fill=(255, 255, 255))

# ── Left-edge veil for text legibility ──
veil = Image.new("L", (W, H), 0)
vd = ImageDraw.Draw(veil)
for x in range(W):
    vd.line((x, 0, x, H), fill=max(0, int(190 * (1 - x / 720))))
base = Image.composite(Image.new("RGB", (W, H), BG_BOT), base, veil)
draw = ImageDraw.Draw(base)

# ── Title + subtitle ──
title_font = load_font("LiberationSans-Bold.ttf", 86)
sub_font = load_font("LiberationSans-Bold.ttf", 28)
tag_font = load_font("LiberationSans-Regular.ttf", 22)

tx, ty = 70, 96
draw.rectangle((tx, ty + 6, tx + 8, ty + 178), fill=AMBER)            # accent bar
draw.text((tx + 30, ty), "DISTRIBUTION", font=title_font, fill=(236, 244, 250))
draw.text((tx + 30, ty + 92), "NETWORK", font=title_font, fill=CYAN)
draw.text((tx + 34, ty + 200), "Automated logistics for your X4 empire",
          font=sub_font, fill=(150, 170, 190))
draw.text((tx + 34, ty + 236), "collect  ·  synchronise  ·  distribute by priority",
          font=tag_font, fill=AMBER)

out = "/home/jesai/X4/x4/My Extension Work/My MODS/dn_distribution_network/.banner/banner.png"
base.save(out)
print("wrote", out, base.size)
