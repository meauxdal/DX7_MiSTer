#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""The on-screen editor's program (sw/editor.asm, sim/out/editor.bin) on
the HD6303 model, next to the DX7 board model (sim/dx7_board.py) running
the real firmware: the editor reads the firmware's RAM and presses its
panel switches, as rtl/board/dx7_editor.sv wires it. PC keys go to the
editor; the script prints the firmware's edit state and the screen as
text after each step, and can save the DX7's RAM for sim/tb_video.sv.

The editor CPU runs slower than on the FPGA (EDRATIO E cycles per main E
cycle instead of about 10.6); that is enough for its per-frame work and
keeps the run time down. Frames are 1/60 s of firmware time.

Usage: python -I sim/editor_board.py <firmware> [--sub ROM] [--bank .syx]
       [--steps "F1 RIGHT ..."] [--ram out.hex] [--picture out.ppm]
Keys: F1 F2 F3 F4 F5 ESC SPACE A Z DOT T Y F6 F7 F8 F9 TAB UP DOWN LEFT RIGHT DEC INC HOME END PGUP PGDN MINUS EQ,
ENTER KPENTER SHIFT+1-6 (operator on/off), PADA PADX (joypad A and X),
WAIT (one second), Pn (a hand tap of panel switch n, dx7_panel_kbd order)
"""

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dx7_board import Board, E_HZ  # noqa: E402
from hd6303 import HD6303  # noqa: E402

EDRATIO = 2
FRAME = E_HZ / 60
# DEC / INC alias the - / = keys.
KEYS = {"F1": (0x05, 0), "F2": (0x06, 0), "F3": (0x04, 0), "F4": (0x0C, 0),
        "F5": (0x03, 0), "ESC": (0x76, 0), "SPACE": (0x29, 0),
        "A": (0x1C, 0), "Z": (0x1A, 0), "DOT": (0x49, 0),
        "T": (0x2C, 0), "Y": (0x35, 0), "F6": (0x0B, 0),
        "F7": (0x83, 0), "F8": (0x0A, 0),
        "F9": (0x01, 0), "TAB": (0x0D, 0),
        "UP": (0x75, 1), "DOWN": (0x72, 1),
        "LEFT": (0x6B, 1), "RIGHT": (0x74, 1), "HOME": (0x6C, 1),
        "END": (0x69, 1), "DEC": (0x4E, 0), "INC": (0x55, 0), "PGUP": (0x7D, 1), "PGDN": (0x7A, 1),
        "MINUS": (0x4E, 0), "EQ": (0x55, 0),
        "ENTER": (0x5A, 0), "KPENTER": (0x5A, 1),
        "1": (0x16, 0), "2": (0x1E, 0), "3": (0x26, 0), "4": (0x25, 0),
        "5": (0x2E, 0), "6": (0x36, 0),
        # joypad buttons with their own codes (dx7_pad.sv)
        "PADA": (0x91, 0), "PADX": (0x92, 0)}


KEYS.update({"SHIFT+" + k: (KEYS[k][0], 4) for k in "123456"})

MSX = [bytes.fromhex(v) for v in (
    "000000 000000 00BF92 F6B938 5455ED 7D76FC D4524D 42EBF5 "
    "FC5554 FF7978 D4C154 E6CE80 21B03B C95BBA CCCCCC FFFFFF").split()]


class Editor:
    def __init__(self, board, rom):
        assert len(rom) == 24576
        self.b = board
        self.rom = rom
        self.wrk = bytearray(2048)
        self.scr = bytearray(4096)
        self.bmp = bytearray(8192)     # graphics: cell * 8 + pixel row
        self.kev = None            # (code, flags) waiting
        self.bank_error = False
        self.keys_on = True        # OSD: the PC keyboard drives the editor
        self.taps = []             # (main cycle, switch, pressed)
        self.cpu = HD6303(self.read, self.write)

    def vblank(self):
        return (self.b.cpu.cycles % FRAME) < FRAME * 0.07

    def read(self, a):
        if a >= 0xA000:
            return self.rom[a - 0xA000]
        if 0x6000 <= a < 0x7000:
            return self.b.read(a - 0x2000)      # the cartridge
        if 0x0800 <= a < 0x1000:
            return self.wrk[a - 0x0800]
        if 0x1000 <= a < 0x2800:
            return self.b.ram[a - 0x1000]
        if 0x3000 <= a < 0x3080:
            return self.b.cpu.ram[a - 0x3000]
        if 0x4000 <= a < 0x5000:
            return self.scr[a - 0x4000]
        if a == 0x5000:
            return (int(self.vblank()) | 34 | (16 if self.bank_error else 0) | (4 if self.keys_on else 0)
                    | (8 if getattr(self.b, "cart", None) else 0))
        if a == 0x5001:
            return self.b.leds[1]
        if a == 0x5002:
            return self.b.leds[0]
        if a == 0x5007:
            return self.b.sub.adc_in[0]
        if a == 0x5003:
            return self.kev[0] if self.kev else 0
        if a == 0x5004:
            return (0x80 | self.kev[1]) if self.kev else 0
        return 0xFF

    def write(self, a, v):
        if 0x0800 <= a < 0x1000:
            self.wrk[a - 0x0800] = v
        elif 0x4000 <= a < 0x5000:
            self.scr[a - 0x4000] = v
        elif 0x8000 <= a < 0xA000:
            self.bmp[a - 0x8000] = v & 0x3F
        elif a == 0x5004:
            self.kev = None
        elif a == 0x5007:
            self.b.sub.adc_in[0] = v
        elif a == 0x5006:
            n = v & 0x3F
            if n < 48:
                bit = 1 << (n % 8)
                p = self.b.sub.panel
                p[n // 8] = (p[n // 8] | bit) if v & 0x80 else \
                    (p[n // 8] & ~bit)
                self.taps.append((self.b.cpu.cycles, n, v >> 7))

    def text(self):
        rows = []
        for r in range(26):
            s = ""
            for c in range(40):
                ch = self.scr[(r * 40 + c) * 2]
                s += chr(ch) if 0x20 <= ch < 0x7F else " "
            rows.append(s.rstrip())
        return "\n".join(rows)

    def pixels(self, r, c, rows, cols):
        """Graphics of a block of cells: one string of # and . per line"""
        return ["".join(format(self.bmp[((r + y // 8) * 40 + c + x) * 8
                                        + y % 8], "06b")
                        for x in range(cols)).translate({48: ".", 49: "#"})
                for y in range(rows * 8)]

    def picture(self, path):
        """The 40 x 26 cells as dx7_video.sv draws them, 2x, without the
        LCD and the LED digits."""
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(here, "..", "rtl", "mem",
                               "ed_font.hex")) as f:
            font = [int(v, 16) for v in f.read().split()]
        out = bytearray()
        for y in range(26 * 8):
            line = bytearray()
            for c in range(40):
                n = y // 8 * 40 + c
                ch, at = self.scr[2 * n], self.scr[2 * n + 1]
                bits = font[ch * 8 + y % 8]
                if n < 1024:
                    bits |= self.bmp[n * 8 + y % 8]
                for x in range(6):
                    line += MSX[at >> 4 if bits >> (5 - x) & 1
                                else at & 15] * 2
            out += line * 2
        with open(path, "wb") as f:
            f.write(b"P6\n480 416\n255\n" + out)

    def attr_at(self, r, c):
        return self.scr[(r * 40 + c) * 2 + 1]


def run(b, ed, secs, keys=()):
    """Run both CPUs for secs; keys = [(time offset, code, ext)] taps."""
    end = b.cpu.cycles + int(secs * E_HZ)
    events = []
    for t, code, ext in keys:
        c0 = b.cpu.cycles + int(t * E_HZ)
        events += [(c0, code, ext | 2), (c0 + int(0.08 * E_HZ), code, ext)]
    events.sort()
    while b.cpu.cycles < end:
        if events and b.cpu.cycles >= events[0][0] and ed.kev is None:
            _, code, fl = events.pop(0)
            ed.kev = (code, fl)
        b.run(1)
        while ed.cpu.cycles < b.cpu.cycles * EDRATIO:
            ed.cpu.step()
            ed.cpu.trace.clear()


def state(b):
    r = b.ram
    ir = b.cpu.ram
    return ("mode %d par E%d op OP%d kbd %02X eg %d osc %d" % (
        r[0x10A1], r[0x10A3] + 1, 6 - r[0x109F], ir[0x14], ir[0x15],
        ir[0x16]))


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser()
    ap.add_argument("firmware")
    ap.add_argument("--sub", default=os.path.join(
        here, "..", "rom", "dx7", "hd6805s1p-a33.ic13"))
    ap.add_argument("--bank", default=os.path.join(
        here, "..", "rom", "DX7-ROM1A.syx"))
    ap.add_argument("--editor", default=os.path.join(
        here, "out", "editor.bin"))
    ap.add_argument("--boot", type=float, default=1.5)
    ap.add_argument("--steps", default="")
    ap.add_argument("--ram", help="write the DX7 RAM + on-chip RAM (hex)")
    ap.add_argument("--picture", help="write the editor's screen (.ppm)")
    args = ap.parse_args()

    b = Board(open(args.firmware, "rb").read(), open(args.sub, "rb").read())
    syx = open(args.bank, "rb").read()
    b.ram[0:4096] = syx[6:6 + 4096]
    ed = Editor(b, open(args.editor, "rb").read())
    run(b, ed, args.boot)
    print("boot: " + state(b))
    for step in args.steps.split():
        if step == "WAIT":
            run(b, ed, 1.0)
        elif step[0] == "P" and step[1:].isdigit():   # Pn: tap panel switch n by hand
            n = int(step[1:])
            b.sub.panel[n // 8] |= 1 << (n % 8)
            run(b, ed, 0.1)
            b.sub.panel[n // 8] &= ~(1 << (n % 8))
            run(b, ed, 1.0)
        else:
            code, ext = KEYS[step]
            run(b, ed, 1.5, [(0.0, code, ext)])
        print("%-6s %s  taps %d" % (step, state(b), len(ed.taps) // 2))
    print("LCD |%s|%s|" % b.lcd.lines())
    print(ed.text())
    if args.picture:
        ed.picture(args.picture)
    if args.ram:
        with open(args.ram, "w", newline="\n") as f:
            for v in bytes(b.ram) + bytes(b.cpu.ram):
                f.write("%02X\n" % v)


if __name__ == "__main__":
    main()
