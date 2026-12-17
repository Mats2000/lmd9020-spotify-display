#!/usr/bin/env python3
"""Derives Pris's two display versions from the master, which stays as it is:

    tools/showcontrol/pris/Pris-original-avatar.png   the master (never edited)
    src/render/pris_avatar.h                          the whole unicorn for the LMD-9020's card
    tools/showcontrol/pris/led-head.png               the head and neck fold, 16 wide, for the LED sign

Run it again only when the master changes. Needs Pillow.
"""
import os
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PRIS = os.path.join(ROOT, "tools", "showcontrol", "pris")
master = Image.open(os.path.join(PRIS, "Pris-original-avatar.png")).convert("RGBA")

# The LMD: the whole unicorn, 72 rows tall, its width narrowed by the display's wide pixels
# (include/config.h DISPLAY_PIXEL_ASPECT), on black, each pixel the nearest RGB332 colour (no dither:
# clean facets read better on composite than speckle).
ASPECT, ROWS, CARD = 1.273, 72, (0, 0, 0)
box = master.getchannel("A").point(lambda a: 255 if a > 24 else 0).getbbox()
whole = master.crop(box)
w = round(ROWS * whole.width / whole.height / ASPECT)
small = whole.resize((w, ROWS), Image.LANCZOS)
card = Image.new("RGBA", small.size, CARD + (255,))
card.alpha_composite(small)
pal = Image.new("P", (1, 1))
pal.putpalette([v for i in range(256) for v in ((i >> 5) * 255 // 7, ((i >> 2) & 7) * 255 // 7, (i & 3) * 85)])
idx = card.convert("RGB").quantize(palette=pal, dither=Image.Dither.NONE)
data = list(idx.get_flattened_data())
with open(os.path.join(ROOT, "src", "render", "pris_avatar.h"), "w") as f:
    f.write("// Pris, whole, for the LMD-9020's card: from tools/showcontrol/pris/Pris-original-avatar.png\n")
    f.write("// by tools/make_pris.py (on black, RGB332). Don't edit.\n#pragma once\n\n#include <stdint.h>\n\n")
    f.write(f"constexpr int PRIS_W = {w}, PRIS_H = {ROWS};\n")
    f.write("const uint8_t PRIS_AVATAR[PRIS_W * PRIS_H] = {\n")
    for y in range(ROWS):
        f.write("    " + ", ".join(f"0x{v:02x}" for v in data[y * w:(y + 1) * w]) + ",\n")
    f.write("};\n")
# What the LMD shows, at its own resolution, for checking.
idx.convert("RGB").save(os.path.join(PRIS, "lmd-avatar.png"))

# The LED sign: the head with the neck's fold, cut from the same master, 16 wide.
head = master.crop((322, 0, 482, 262))
tall = round(16 * head.height / head.width)
head.resize((16, tall), Image.LANCZOS).save(os.path.join(PRIS, "led-head.png"))
print(f"LMD unicorn {w} x {ROWS} from {box}; LED head 16 x {tall}")
