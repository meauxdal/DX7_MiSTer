#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Reference run for sim/tb_main.sv: the Python DX7 board (dx7_board.py)
boots the firmware with a voice bank in RAM, member button 5 is tapped
twice (the firmware ignores the first press after boot), and the LCD and
LEDs are printed after boot and at the end, in tb_main.sv's format.

Usage: python -I sim/main_board_ref.py <firmware> <sub rom> <bank .syx>
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dx7_board import Board, E_HZ   # noqa: E402

# Times in E cycles, shared with tb_main.sv (+tap, +hold, +end)
TAP = int(1.6 * E_HZ)               # first tap; the second at TAP + GAP
GAP = int(0.3 * E_HZ)
HOLD = int(0.15 * E_HZ)
END = int(2.4 * E_HZ)
SW = 4                              # member button 5


def show(b):
    l1, l2 = b.lcd.lines()
    print("LCD1 |%s|" % l1)
    print("LCD2 |%s|" % l2)
    print("LED %02X %02X" % (b.leds[1], b.leds[0]))


def main():
    fw = open(sys.argv[1], "rb").read()
    sub = open(sys.argv[2], "rb").read()
    syx = open(sys.argv[3], "rb").read()
    b = Board(fw, sub)
    b.ram[0:4096] = syx[6:6 + 4096]
    b.run(TAP)
    show(b)
    r, bit = divmod(SW, 8)
    for _ in range(2):
        b.sub.panel[r] |= 1 << bit
        b.run(HOLD)
        b.sub.panel[r] &= ~(1 << bit)
        b.run(GAP - HOLD)
    b.run(END - b.cpu.cycles)
    show(b)
    print("E cycles %d" % b.cpu.cycles)


if __name__ == "__main__":
    main()
