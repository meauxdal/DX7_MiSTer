#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Check the Function page against Yamaha v1.8 after building the editor ROM.

Usage: python sim/check_editor_function.py [settings|trips|wheel|foot|aftertouch|breath ...]
The sections are independent, so they can run side by side; default all.
"""

import sys
from pathlib import Path

from editor_board import Board, Editor, KEYS, run


# key, title, first Function button, address of the range, range at first
CONTROLLERS = {
    "wheel": ("F6", "Mod Wheel", 17, 0x1336, 50),
    "foot": ("F7", "Foot Controller", 21, 0x1338, 50),
    "aftertouch": ("F8", "Channel Aftertouch", 29, 0x133C, 50),
    "breath": ("F9", "Breath Controller", 25, 0x133A, 0)}


def check_section(section):
    root = Path(__file__).resolve().parents[1]
    rom = root / "rom"
    board = Board((rom / "DX7-V1-8/DX7-V1-8.OBJ").read_bytes(),
                  (rom / "dx7/hd6805s1p-a33.ic13").read_bytes())
    board.ram[:4096] = (rom / "DX7-ROM1A.syx").read_bytes()[6:4102]
    editor = Editor(board, (root / "sim/out/editor.bin").read_bytes())
    value_col = 23

    def key(name, seconds=.32):
        code, extended = KEYS[name]
        run(board, editor, seconds, [(0, code, extended)])

    def panel(switch):
        mask = 1 << (switch % 8)
        board.sub.panel[switch // 8] |= mask
        run(board, editor, .10)
        board.sub.panel[switch // 8] &= ~mask
        run(board, editor, .21)

    def value(row):
        return editor.text().splitlines()[row][value_col:]

    def check(button, row, expected, lcd_fragment):
        lcd = board.lcd.lines()[1]
        assert board.ram[0x10A1] == 2, lcd
        assert board.ram[0x10A8] == button - 1, (button, lcd)
        assert lcd_fragment in lcd, (lcd_fragment, lcd)
        assert value(row) == expected, (expected, value(row))
        assert all(editor.attr_at(row, col) == 0xF8
                   for col in range(value_col, value_col + len(expected)))

    run(board, editor, 1.5)
    assert "Directory" in editor.text()
    key("TAB", .55)
    assert "Function" in editor.text().splitlines()[2]
    check(2, 5, "Poly", "POLY MODE")

    if section == "settings":
        key("DOWN")
        bend_range = board.ram[0x1328] + 1
        key("INC")
        assert board.ram[0x1328] == bend_range < 12
        check(3, 7, f"{bend_range:02d}", str(bend_range))
        key("DOWN")
        check(4, 9, "00", "P BEND STEP=")
        key("INC")
        assert board.ram[0x1329] == 1
        check(4, 9, "01", "1")
        key("UP")
        check(3, 7, "12", "12")
        key("DOWN")
        key("DEC")
        assert board.ram[0x1329] == 0
        assert value(7) == f"{bend_range:02d}"

        key("DOWN")
        check(5, 11, "SUS-KEY P RETAIN", "SUS-KEY P RETAIN")
        key("INC")
        check(5, 11, "SUS-KEY P FOLLOW", "SUS-KEY P FOLLOW")
        panel(1)
        key("INC")
        check(2, 5, "Mono", "MONO MODE")
        assert value(11) == "FULL TIME PORTA"
        panel(4)
        check(5, 11, "FULL TIME PORTA", "FULL TIME PORTA")
        key("DEC")
        check(5, 11, "FINGERED PORTA", "FINGERED PORTA")
        print("PASS: pitch bend range and step, all four Poly/Mono portamento labels")
    elif section == "trips":
        panel(1)                  # Mono, with Portamento Mode selected
        key("INC")
        check(2, 5, "Mono", "MONO MODE")
        panel(4)
        check(5, 11, "FINGERED PORTA", "FINGERED PORTA")
        key("DOWN")
        check(6, 13, "off", "GLISSANDO=OFF")
        key("INC")
        check(6, 13, "on", "GLISSANDO=ON")
        key("DEC")
        check(6, 13, "off", "GLISSANDO=OFF")
        key("DOWN")
        port_time = board.ram[0x157D] + 10
        key("PGUP", 1.2)
        assert board.ram[0x157D] == port_time
        check(7, 15, f"{port_time:02d}", str(port_time))
        panel(1)
        key("DEC")
        check(2, 5, "Poly", "POLY MODE")
        key("TAB")
        assert "Directory" in editor.text()

        panel(36)
        panel(6)
        algorithm = board.ram[0x1086]
        key("TAB", .55)
        check(2, 5, "Poly", "POLY MODE")
        key("TAB")
        assert "Voice Edit" in editor.text()
        key("INC", .5)
        assert board.ram[0x10A1] == 1 and board.ram[0x10A3] == 6
        assert board.ram[0x1086] == algorithm + 1
        key("F1")
        assert "Directory" in editor.text()
        key("F1")
        assert "Voice Edit" in editor.text()
        panel(39)
        check(2, 5, "Poly", "POLY MODE")
        print("PASS: Glissando, Portamento Time, panel cursor sync, "
              "and Directory/Edit round trips")
    else:
        shortcut, label, button, addr, initial = CONTROLLERS[section]
        others = {a: board.ram[a] for a in range(0x132E, 0x133E, 2)
                  if a not in (addr, addr - 8)}
        key(shortcut)
        assert editor.text().splitlines()[2].startswith(label)
        check(button, 7, f"{initial:02d}", "RANGE")
        key("INC")
        assert board.ram[addr] == initial + 1
        check(button, 7, f"{initial+1:02d}", "RANGE")
        for index in range(3):
            key("DOWN")
            was_on = index == 0 and initial != 0
            row = 9 + index * 2
            check(button + index + 1, row, "on" if was_on else "off",
                  "ON" if was_on else "OFF")
            key("DEC" if was_on else "INC")
            assert bool(board.ram[addr - 8] & (1 << index)) != was_on
            check(button + index + 1, row, "off" if was_on else "on",
                  "OFF" if was_on else "ON")
        assert others == {a: board.ram[a] for a in others}, "another changed"
        key(shortcut)
        check(2, 5, "Poly", "POLY MODE")
        # straight from one controller to the next, and back
        for name in ("wheel", "aftertouch", section):
            if editor.text().splitlines()[2].startswith(CONTROLLERS[name][1]):
                continue
            key(CONTROLLERS[name][0])
            assert editor.text().splitlines()[2].startswith(
                CONTROLLERS[name][1])
            check(CONTROLLERS[name][2], 7,
                  f"{board.ram[CONTROLLERS[name][3]]:02d}", "RANGE")
        print("PASS:", label, "range, pitch, amplitude and EG bias")


if __name__ == "__main__":
    sections = ("settings", "trips", *CONTROLLERS)
    for name in sys.argv[1:] or sections:
        assert name in sections, name
        check_section(name)
