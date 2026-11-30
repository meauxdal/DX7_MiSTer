#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Write rtl/mem/lcd_a00.hex, the HD44780 A00 character ROM (5x8 cells,
row 8 is the cursor line and stays blank), for rtl/board/dx7_video.sv.

Glyphs for $20-$7F follow the A00 table in the HD44780U data sheet
(refs/HD44780U_(LCD-II)_datasheet_*.pdf): ASCII except $5C = yen, $7E =
right arrow, $7F = left arrow. $00-$0F are CGRAM (the renderer reads
those from the LCD itself). $80-$FF (katakana and symbols) are not drawn
yet: blank cells.

Each glyph is 7 rows of 5 bits, MSB = left column.
Output: 256 chars x 8 rows, one hex value per line (index = char * 8 + row).

Usage: python -I tools/gen_lcd_font.py [--preview out.ppm]
"""
import os
import sys

A00 = {
    0x20: "00 00 00 00 00 00 00", 0x21: "04 04 04 04 00 00 04",
    0x22: "0A 0A 0A 00 00 00 00", 0x23: "0A 0A 1F 0A 1F 0A 0A",
    0x24: "04 0F 14 0E 05 1E 04", 0x25: "18 19 02 04 08 13 03",
    0x26: "0C 12 14 08 15 12 0D", 0x27: "0C 04 08 00 00 00 00",
    0x28: "02 04 08 08 08 04 02", 0x29: "08 04 02 02 02 04 08",
    0x2A: "00 04 15 0E 15 04 00", 0x2B: "00 04 04 1F 04 04 00",
    0x2C: "00 00 00 00 0C 04 08", 0x2D: "00 00 00 1F 00 00 00",
    0x2E: "00 00 00 00 00 0C 0C", 0x2F: "00 01 02 04 08 10 00",
    0x30: "0E 11 13 15 19 11 0E", 0x31: "04 0C 04 04 04 04 0E",
    0x32: "0E 11 01 02 04 08 1F", 0x33: "1F 02 04 02 01 11 0E",
    0x34: "02 06 0A 12 1F 02 02", 0x35: "1F 10 1E 01 01 11 0E",
    0x36: "06 08 10 1E 11 11 0E", 0x37: "1F 01 02 04 08 08 08",
    0x38: "0E 11 11 0E 11 11 0E", 0x39: "0E 11 11 0F 01 02 0C",
    0x3A: "00 0C 0C 00 0C 0C 00", 0x3B: "00 0C 0C 00 0C 04 08",
    0x3C: "02 04 08 10 08 04 02", 0x3D: "00 00 1F 00 1F 00 00",
    0x3E: "08 04 02 01 02 04 08", 0x3F: "0E 11 01 02 04 00 04",
    0x40: "0E 11 01 0D 15 15 0E", 0x41: "0E 11 11 11 1F 11 11",
    0x42: "1E 11 11 1E 11 11 1E", 0x43: "0E 11 10 10 10 11 0E",
    0x44: "1C 12 11 11 11 12 1C", 0x45: "1F 10 10 1E 10 10 1F",
    0x46: "1F 10 10 1E 10 10 10", 0x47: "0E 11 10 17 11 11 0F",
    0x48: "11 11 11 1F 11 11 11", 0x49: "0E 04 04 04 04 04 0E",
    0x4A: "07 02 02 02 02 12 0C", 0x4B: "11 12 14 18 14 12 11",
    0x4C: "10 10 10 10 10 10 1F", 0x4D: "11 1B 15 15 11 11 11",
    0x4E: "11 11 19 15 13 11 11", 0x4F: "0E 11 11 11 11 11 0E",
    0x50: "1E 11 11 1E 10 10 10", 0x51: "0E 11 11 11 15 12 0D",
    0x52: "1E 11 11 1E 14 12 11", 0x53: "0F 10 10 0E 01 01 1E",
    0x54: "1F 04 04 04 04 04 04", 0x55: "11 11 11 11 11 11 0E",
    0x56: "11 11 11 11 11 0A 04", 0x57: "11 11 11 15 15 15 0A",
    0x58: "11 11 0A 04 0A 11 11", 0x59: "11 11 11 0A 04 04 04",
    0x5A: "1F 01 02 04 08 10 1F", 0x5B: "0E 08 08 08 08 08 0E",
    0x5C: "11 0A 1F 04 1F 04 04", 0x5D: "0E 02 02 02 02 02 0E",
    0x5E: "04 0A 11 00 00 00 00", 0x5F: "00 00 00 00 00 00 1F",
    0x60: "08 04 02 00 00 00 00", 0x61: "00 00 0E 01 0F 11 0F",
    0x62: "10 10 16 19 11 11 1E", 0x63: "00 00 0E 10 10 11 0E",
    0x64: "01 01 0D 13 11 11 0F", 0x65: "00 00 0E 11 1F 10 0E",
    0x66: "06 09 08 1C 08 08 08", 0x67: "00 0F 11 11 0F 01 0E",
    0x68: "10 10 16 19 11 11 11", 0x69: "04 00 0C 04 04 04 0E",
    0x6A: "02 00 06 02 02 12 0C", 0x6B: "10 10 12 14 18 14 12",
    0x6C: "0C 04 04 04 04 04 0E", 0x6D: "00 00 1A 15 15 11 11",
    0x6E: "00 00 16 19 11 11 11", 0x6F: "00 00 0E 11 11 11 0E",
    0x70: "00 00 1E 11 1E 10 10", 0x71: "00 00 0D 13 0F 01 01",
    0x72: "00 00 16 19 10 10 10", 0x73: "00 00 0E 10 0E 01 1E",
    0x74: "08 08 1C 08 08 09 06", 0x75: "00 00 11 11 11 13 0D",
    0x76: "00 00 11 11 11 0A 04", 0x77: "00 00 11 11 15 15 0A",
    0x78: "00 00 11 0A 04 0A 11", 0x79: "00 00 11 11 0F 01 0E",
    0x7A: "00 00 1F 02 04 08 1F", 0x7B: "02 04 04 08 04 04 02",
    0x7C: "04 04 04 04 04 04 04", 0x7D: "08 04 04 02 04 04 08",
    0x7E: "00 04 02 1F 02 04 00", 0x7F: "00 04 08 1F 08 04 00",
}


def rows(c):
    g = A00.get(c)
    return [int(v, 16) for v in g.split()] + [0] if g else [0] * 8


def main():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    out = os.path.join(root, "rtl", "mem", "lcd_a00.hex")
    with open(out, "w", newline="\n") as f:
        for c in range(256):
            for r in rows(c):
                f.write("%02X\n" % r)
    if "--preview" in sys.argv:
        # 16 x 6 grid of $20-$7F, 4 px per dot, 1 px gaps
        w, h = 16 * 6 * 4, 6 * 9 * 4
        img = bytearray(b"\x90\xa8\x66" * w * h)
        for c in range(0x20, 0x80):
            gx, gy = (c - 0x20) % 16, (c - 0x20) // 16
            for r, bits in enumerate(rows(c)):
                for col in range(5):
                    if bits & (0x10 >> col):
                        for dy in range(3):
                            for dx in range(3):
                                x = (gx * 6 + col) * 4 + dx
                                y = (gy * 9 + r) * 4 + dy
                                img[3 * (y * w + x):3 * (y * w + x) + 3] = \
                                    b"\x20\x2a\x14"
        p = sys.argv[sys.argv.index("--preview") + 1]
        with open(p, "wb") as f:
            f.write(b"P6\n%d %d\n255\n" % (w, h) + bytes(img))


if __name__ == "__main__":
    main()
