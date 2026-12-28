"""Draws the app icon: a stack of tabs on vermilion. Usage: python3 scripts/generate_icon.py"""
from pathlib import Path

from PIL import Image, ImageDraw

SCALE = 2
S = 1024 * SCALE
OUT = Path(__file__).parent.parent / "Kami/Assets.xcassets/AppIcon.appiconset/AppIcon.png"


def box(draw, x0, y0, x1, y1, radius, fill):
    draw.rounded_rectangle([v * SCALE for v in (x0, y0, x1, y1)], radius * SCALE, fill=fill)


image = Image.new("RGB", (S, S), "#d9472b")
draw = ImageDraw.Draw(image)
box(draw, 322, 214, 702, 500, 52, "#f0a08e")
box(draw, 274, 278, 750, 600, 60, "#f8d0c6")
box(draw, 222, 352, 802, 812, 74, "#ffffff")
box(draw, 292, 430, 732, 500, 35, "#17181b")
box(draw, 292, 560, 732, 596, 18, "#dededa")
box(draw, 292, 640, 600, 676, 18, "#dededa")
image.resize((1024, 1024), Image.LANCZOS).save(OUT)
