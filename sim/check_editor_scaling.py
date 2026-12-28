#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Check Edit's keyboard scaling view (F3) against Yamaha v1.8 and its LCD.

Usage: python sim/check_editor_scaling.py [edit|breakpoint|panel|values ...]
The sections are independent, so they can run side by side; default all.
"""

import sys

from check_editor_directory import Bench
from editor_board import run

CURSOR = 0xF8                       # the field the firmware has selected
BP, LDEPTH, RDEPTH, LCURVE, RCURVE = range(8, 13)
CURVES = ["-LIN", "-EXP", "+EXP", "+LIN"]


def block(op):
    """Top left cell of operator op's block."""
    return 8 + (op - 1) // 2 * 5, 0 if op % 2 else 20


class Scaling(Bench):
    def cells(self, op, dr, dc, width):
        r, c = block(op)
        row = self.ed.text().splitlines()[r + dr].ljust(40)
        return row[c + dc:c + dc + width]

    def param(self, op, offset):
        return self.ram(0x2000 + (6 - op) * 21 + offset)

    def at(self, op, dr, dc, button, side=None):
        """The firmware and the red cursor are both on this field."""
        r, c = block(op)

        def test():
            return (self.ram(0x20A1) == 1 and self.ram(0x20A3) == button - 1
                    and self.ram(0x209F) == 6 - op
                    and (side is None or bool(self.b.cpu.ram[0x14]) == side)
                    and self.ed.attr_at(r + dr, c + dc) == CURSOR)
        self.wait(f"OP{op} E{button} {side}", test, 3)

    def lcd(self):
        return self.b.lcd.lines()[1]

    def scaling_page(self):
        self.key("F1")
        self.wait("Edit", lambda: self.page("Voice Edit"))
        self.key("F3")
        self.wait("scaling", lambda: self.cells(1, 1, 0, 3) == "Lft")


def check_edit():
    t = Scaling()
    t.scaling_page()
    op = 6 - t.ram(0x209F)
    t.at(op, 3, 15, 23)                     # F3 selects the break point
    t.key("UP", .3)
    t.at(op, 2, 17, 20)                     # detune is the nearest above
    t.key("LEFT", .3)
    t.at(op, 2, 9, 25, True)                # then the right depth
    for side, dr, curve, depth in ((True, 2, RCURVE, RDEPTH),
                                   (False, 1, LCURVE, LDEPTH)):
        if not side:
            t.key("UP")
        t.at(op, dr, 9, 25, side)
        old = t.param(op, depth)
        step = 1 if old < 99 else -1
        t.key("INC" if step > 0 else "DEC", .3)
        assert t.param(op, depth) == old + step
        t.wait("depth drawn", lambda: t.cells(op, dr, 9, 2)
               == f"{old + step:02d}")
        assert f"{old + step}" in t.lcd(), t.lcd()
        t.key("LEFT")
        t.at(op, dr, 4, 24, side)
        for name in ("DEC", "DEC", "DEC", "INC", "INC", "INC"):
            t.key(name, .25)
            value = t.param(op, curve)
            t.wait("curve drawn", lambda: t.cells(op, dr, 4, 4)
                   == CURVES[value])
            assert CURVES[value] in t.lcd(), (CURVES[value], t.lcd())
        assert value == 3
        t.key("RIGHT")
    print("PASS: F3, both curves and depths, LCD names")


def check_breakpoint():
    t = Scaling()
    t.scaling_page()
    op = 6 - t.ram(0x209F)
    t.at(op, 3, 15, 23)
    address = 0x1000 + (6 - op) * 21 + BP
    for start in (0, 1, 2, 11, 13, 38, 98):     # A-1, A#-1, octave edges, C8
        t.b.ram[address] = start
        t.key("INC", .3)
        assert t.param(op, BP) == start + 1
        t.wait(f"break point {start + 1}",
               lambda: t.cells(op, 3, 15, 4).replace(" ", "") != "" and
               t.cells(op, 3, 15, 4).replace(" ", "")
               in t.lcd().replace(" ", ""))
    assert t.cells(op, 3, 15, 4) == "C8  "
    print("PASS: break point names match the LCD")


def check_panel():
    t = Scaling()
    t.panel(36)
    t.panel(20)                             # E21, EG rate
    assert t.cells(1, 1, 0, 1) == "R"
    t.panel(23)                             # E24 opens the scaling view
    op = 6 - t.ram(0x209F)
    side = bool(t.b.cpu.ram[0x14])
    t.at(op, 2 if side else 1, 4, 24, side)
    t.panel(23)                             # again: the other side
    t.at(op, 1 if side else 2, 4, 24, not side)
    t.panel(35)                             # OP SELECT: the next operator
    other = 6 - t.ram(0x209F)
    assert other != op
    t.at(other, 1 if side else 2, 4, 24, not side)
    t.panel(26)                             # E27, shared by both views
    t.at(other, 0, 7, 27)
    assert t.cells(1, 1, 0, 3) == "Lft"
    t.panel(21)                             # E22 brings the EG back
    t.wait("EG view", lambda: t.cells(1, 1, 0, 1) == "R")
    stage = t.b.cpu.ram[0x15]
    t.at(other, 2, 2 + 3 * stage, 22)
    print("PASS: the view follows E21-E25 and OP SELECT")


def check_values():
    t = Scaling()
    t.scaling_page()
    t.at(6 - t.ram(0x209F), 3, 15, 23)
    for op in range(1, 7):                  # every block shows its own bytes
        for dr, curve, depth in ((1, LCURVE, LDEPTH), (2, RCURVE, RDEPTH)):
            assert t.cells(op, dr, 4, 4) == CURVES[t.param(op, curve)]
            assert t.cells(op, dr, 9, 2) == f"{t.param(op, depth):02d}"
    t.key("F2", .6)                         # both alternate views together
    text = t.ed.text().splitlines()
    assert "Pitch EG" in text[3] and t.cells(6, 1, 0, 3) == "Lft"
    t.wait("E29", lambda: t.ram(0x20A3) == 28 and
           t.ed.attr_at(4, 26 + 3 * t.b.cpu.ram[0x15]) == CURSOR)
    t.key("F3")
    op = 6 - t.ram(0x209F)
    t.at(op, 1, 2, 21)                      # back to the operator's EG rate 1
    text = t.ed.text().splitlines()
    assert "Pitch EG" in text[3] and t.cells(1, 1, 0, 3) != "Lft"
    assert text[24].endswith("F2 LFO F3 Scale"), text[24]
    before = t.param(op, 0)
    t.key("DEC" if before else "INC", .3)
    assert abs(t.param(op, 0) - before) == 1
    # the view survives a visit to the Directory
    t.key("F3")
    t.key("F1")
    t.wait("Directory", lambda: t.page("Directory"))
    t.key("F1")
    t.wait("scaling kept", lambda: t.cells(1, 1, 0, 3) == "Lft")
    run(t.b, t.ed, .1)
    print("PASS: all six operators, F2 with F3, EG return, page round trip")


CHECKS = {"edit": check_edit, "breakpoint": check_breakpoint,
          "panel": check_panel, "values": check_values}

if __name__ == "__main__":
    for section in sys.argv[1:] or CHECKS:
        CHECKS[section]()
