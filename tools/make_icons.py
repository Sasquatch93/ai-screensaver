#!/usr/bin/env python3
"""Rasterise the pixel-art icon (icon.svg is just squares) to PNG/ICO and raw ARGB for the Linux tray helper."""
import re, struct, os
from PIL import Image, ImageDraw
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
svg = open(os.path.join(root, "icon.svg")).read()
rects = re.findall(r'<rect ([^>]*)/>', svg)
def render(size):
    im = Image.new("RGBA", (size * 4, size * 4), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    s = size * 4 / 64.0
    for r in rects:
        a = dict(re.findall(r'([a-z]+)="([^"]*)"', r))
        x, y = float(a.get("x", 0)), float(a.get("y", 0))
        w, h = float(a["width"]), float(a["height"])
        col = a["fill"]
        rad = float(a.get("rx", 0)) * s
        box = [x * s, y * s, (x + w) * s - 1, (y + h) * s - 1]
        if rad:
            d.rounded_rectangle(box, radius=rad, fill=col)
        else:
            d.rectangle(box, fill=col)
    return im.resize((size, size), Image.LANCZOS)
render(256).save(os.path.join(root, "icon.png"))
render(256).save(os.path.join(root, "icon.ico"), sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
render(1024).save(os.path.join(root, "icon_mac.png"))
out = os.path.join(root, "helpers", "linux-helper", "icons")
os.makedirs(out, exist_ok=True)
for n in (16, 22, 32, 48, 64):
    im = render(n)
    data = bytearray()
    for r, g, b, a in im.getdata():
        data += bytes((a, r, g, b))  # SNI pixmaps are ARGB32 in network byte order
    open(os.path.join(out, "icon%d.argb" % n), "wb").write(data)
print("icons ok")
