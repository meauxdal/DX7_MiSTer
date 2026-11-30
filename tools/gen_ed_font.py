#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Write rtl/mem/ed_font.hex, the 6x8 font of the on-screen editor
(rtl/board/dx7_video.sv), from rtl/mem/lcd_a00.hex (tools/gen_lcd_font.py).

One ROM serves both the LCD strip and the editor grid:
  $00-$1F  blank (the LCD draws $00-$0F from its CGRAM instead)
  $20-$7F  HD44780 A00 glyphs, 5 columns in bits 5..1, bit 0 = gap
  $80-$9F  editor graphics (below); the firmware never writes these
           codes to the LCD
  $A0-$FF  A00 glyphs as in lcd_a00.hex (blank until that file has them)

Each row is 6 bits, MSB = left column. Output: 256 chars x 8 rows, one
hex value per line (index = char * 8 + row).

Usage: python -I tools/gen_ed_font.py
"""
import os

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def graphics():
    """Editor glyphs $80-$9F, each a list of 8 six-bit rows."""
    g = {}
    # $80-$86: horizontal bar segment with n of 6 columns filled
    # (rows 1-6), so a bar of any length is whole cells of $86 plus one
    # partial cell
    for n in range(7):
        fill = (0x3F << (6 - n)) & 0x3F
        g[0x80 + n] = [0] + [fill] * 6 + [0]
    g[0x87] = [0x3F] * 8                       # full block
    g[0x88] = [0x3F] + [0] * 7                 # line along the top
    g[0x89] = [0] * 7 + [0x3F]                 # line along the bottom
    g[0x8A] = [0x20] * 8                       # line down the left
    g[0x8B] = [0x01] * 8                       # line down the right
    g[0x8C] = [0x3F] + [0x20] * 7              # top left corner
    g[0x8D] = [0x3F] + [0x01] * 7              # top right corner
    g[0x8E] = [0x20] * 7 + [0x3F]              # bottom left corner
    g[0x8F] = [0x01] * 7 + [0x3F]              # bottom right corner
    g[0x90] = [0x00, 0x08, 0x0C, 0x0E, 0x0C, 0x08, 0x00, 0x00]  # cursor
    g[0x91] = [0x0C] * 8                       # thin vertical line
    g[0x92] = [0, 0, 0, 0x3F, 0, 0, 0, 0]      # thin horizontal line
    return g


def main():
    with open(os.path.join(ROOT, "rtl/mem/lcd_a00.hex")) as f:
        a00 = [int(v, 16) for v in f.read().split()]
    assert len(a00) == 2048
    out = [0] * 2048
    for ch in range(0x20, 0x100):
        if 0x80 <= ch < 0xA0:
            continue
        for row in range(8):
            out[ch * 8 + row] = (a00[ch * 8 + row] << 1) & 0x3F
    for ch, rows in graphics().items():
        for row, v in enumerate(rows):
            out[ch * 8 + row] = v
    with open(os.path.join(ROOT, "rtl/mem/ed_font.hex"), "w",
              newline="\n") as f:
        f.write("".join("%02X\n" % v for v in out))


if __name__ == "__main__":
    main()
