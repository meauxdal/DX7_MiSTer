#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Check Edit's LFO and Pitch EG views against Yamaha v1.8."""

from pathlib import Path

from editor_board import Board, Editor, KEYS, run


def main():
    root = Path(__file__).resolve().parents[1]
    rom = root / "rom"
    board = Board((rom / "DX7-V1-8/DX7-V1-8.OBJ").read_bytes(),
                  (rom / "dx7/hd6805s1p-a33.ic13").read_bytes())
    board.ram[:4096] = (rom / "DX7-ROM1A.syx").read_bytes()[6:4102]
    editor = Editor(board, (root / "sim/out/editor.bin").read_bytes())

    def key(name, seconds=.32):
        code, extended = KEYS[name]
        run(board, editor, seconds, [(0, code, extended)])

    def panel(switch):
        mask = 1 << (switch % 8)
        board.sub.panel[switch // 8] |= mask
        run(board, editor, .10)
        board.sub.panel[switch // 8] &= ~mask
        run(board, editor, .21)

    def wait_for_highlight(row, col):
        # The model can stop between drawing values and painting the cursor.
        for _ in range(6):
            if editor.attr_at(row, col) == 0xF8:
                return
            run(board, editor, .003)
        assert editor.attr_at(row, col) == 0xF8, (row, col, editor.text())

    def check_pitch(row, stage):
        wait_for_highlight(row, 26 + stage * 3)
        rows = editor.text().splitlines()
        assert rows[3][20:] == "Pitch EG", rows[3]
        button = 28 if row == 4 else 29
        assert board.ram[0x10A3] == button, rows[24]
        assert board.cpu.ram[0x15] == stage, rows[24]
        assert f"E{button + 1} Pitch EG" in rows[24], rows[24]
        lcd = " ".join(board.lcd.lines()[1].split())
        assert f"EG {('RATE' if row == 4 else 'LEVEL')} {stage + 1}" in lcd, lcd
        for r, offset in ((4, 126), (5, 130)):
            for i, col in enumerate(range(26, 36, 3)):
                assert rows[r][col:col + 2] == f"{board.ram[0x1000 + offset + i]:02d}"
                attr = 0xF8 if (r, i) == (row, stage) else 0xF4
                actual = (editor.attr_at(r, col), editor.attr_at(r, col + 1))
                assert actual == (attr, attr), (r, i, actual, attr)

    def edit(row, stage):
        address = 0x1000 + (126 if row == 4 else 130) + stage
        before = bytes(board.ram[0x107E:0x1086])
        change = 1 if board.ram[address] < 99 else -1
        key("INC" if change == 1 else "DEC")
        expected = bytearray(before)
        expected[address - 0x107E] += change
        assert board.ram[0x107E:0x1086] == expected
        check_pitch(row, stage)

    run(board, editor, 1.5)
    panel(36)
    assert "LFO" in editor.text().splitlines()[3]
    key("F2")
    check_pitch(4, 0)
    key("RIGHT")
    edit(4, 1)
    key("DOWN", .5)
    edit(5, 1)
    key("RIGHT")
    key("RIGHT")
    check_pitch(5, 3)
    print("PASS: Pitch EG values, stage navigation, highlighting, and E29/E30 edits")

    panel(30)  # Transpose is left of the Pitch EG levels.
    key("RIGHT", .65)
    check_pitch(5, 0)
    key("F2")
    wait_for_highlight(3, 30)
    assert "LFO" in editor.text().splitlines()[3]
    assert "Pitch EG" not in editor.text()
    assert board.ram[0x10A3] == 8 and editor.attr_at(3, 30) == 0xF8
    panel(28)
    check_pitch(4, board.cpu.ram[0x15])
    panel(9)
    wait_for_highlight(4, 26)
    assert "LFO" in editor.text().splitlines()[3]
    assert board.ram[0x10A3] == 9 and editor.attr_at(4, 26) == 0xF8
    print("PASS: shared-field navigation, F2 return, and panel-driven view changes")


if __name__ == "__main__":
    main()
