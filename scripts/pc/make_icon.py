#!/usr/bin/env python3
"""Icône Windows de Sidenotes pour PC : même logo que l'app (scripts/render_app_icons.swift, palette lavande).

Usage : python3 scripts/pc/make_icon.py pc/Sidenotes.PC/Sidenotes.ico
"""
import sys
from PIL import Image, ImageDraw

S = 1024            # dessin en 100 unités, comme le logo de l'app
BG, TOP, BOTTOM = (0xC8, 0xBC, 0xE6), (0x54, 0x45, 0x75), (0xFC, 0xF9, 0xFF)

def quad(p0, c, p1, n=24):
    return [((1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * c[0] + t * t * p1[0],
             (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * c[1] + t * t * p1[1]) for t in (i / n for i in range(1, n + 1))]

def block(top):
    if top:
        pts = [(19, 30)] + quad((19, 30), (19, 21), (28, 21)) + [(65, 21)] + quad((65, 21), (77, 21), (77, 32)) \
            + [(77, 40), (39, 40)] + quad((39, 40), (29, 40), (29, 50)) + [(29, 57), (19, 57)]
    else:
        pts = [(81, 70)] + quad((81, 70), (81, 79), (72, 79)) + [(35, 79)] + quad((35, 79), (23, 79), (23, 68)) \
            + [(23, 60), (61, 60)] + quad((61, 60), (71, 60), (71, 50)) + [(71, 43), (81, 43)]
    # Même cadrage que l'app : décalage 8,5 puis échelle 0,83.
    return [((8.5 + 0.83 * x) * S / 100, (8.5 + 0.83 * y) * S / 100) for x, y in pts]

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
d.rounded_rectangle((0, 0, S - 1, S - 1), radius=int(S * 0.22), fill=BG + (255,))
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).polygon([(x, y + S * 0.012) for x, y in block(False)], fill=(0, 0, 0, 50))
img.alpha_composite(shadow)
d.polygon(block(True), fill=TOP + (255,))
d.polygon(block(False), fill=BOTTOM + (255,))
img.save(sys.argv[1], sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
img.resize((256, 256), Image.LANCZOS).save(sys.argv[1].replace(".ico", "-256.png"))
