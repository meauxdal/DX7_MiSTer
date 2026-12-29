#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Check the Voices's voice selection, the operator keys and long value
changes against Yamaha v1.8.

Usage: python sim/check_editor_directory.py [directory|reload|limits|help|cartridge|
                                             slot|operators|steps|name|store|protected|cartstore|recall ...]
The sections are independent, so they can run side by side; default all.
"""

import sys
from pathlib import Path

from editor_board import Board, Editor, KEYS, run

CURRENT, CURSOR, PLAIN = 0x33, 0x13, 0x74     # voice number attributes


class Bench:
    def __init__(self):
        root = Path(__file__).resolve().parents[1]
        rom = root / "rom"
        self.b = Board((rom / "DX7-V1-8/DX7-V1-8.OBJ").read_bytes(),
                       (rom / "dx7/hd6805s1p-a33.ic13").read_bytes())
        self.b.ram[:4096] = (rom / "DX7-ROM1A.syx").read_bytes()[6:4102]
        self.ed = Editor(self.b, (root / "sim/out/editor.bin").read_bytes())
        # Wait out the splash screen: EDIT pressed during it makes the
        # firmware act on a stale last button (OP1 goes off).
        self.wait("boot", lambda: "INTERNAL VOICE" in self.b.lcd.lines()[0],
                  5.0)

    def key(self, name, seconds=.12):
        code, extended = KEYS[name]
        run(self.b, self.ed, seconds, [(0, code, extended)])

    def panel(self, switch):
        mask = 1 << (switch % 8)
        self.b.sub.panel[switch // 8] |= mask
        run(self.b, self.ed, .10)
        self.b.sub.panel[switch // 8] &= ~mask
        run(self.b, self.ed, .21)

    def wait(self, what, test, seconds=1.0):
        for _ in range(int(seconds / .02)):
            if test():
                return
            run(self.b, self.ed, .02)
        assert test(), (what, self.b.lcd.lines(), self.ed.text())

    def ram(self, address):
        return self.b.ram[address - 0x1000]

    def number_attr(self, voice):
        return self.ed.attr_at(3 + voice % 16, 2 + voice // 16 * 20)

    def marker(self, voice):
        return self.ed.attr_at(3 + voice % 16, voice // 16 * 20)

    def page(self, title):
        return self.ed.text().splitlines()[2].lstrip().startswith(title)

    def loaded(self, voice):
        """The firmware plays this internal voice: number, name, LCD."""
        name = bytes(self.b.ram[voice * 128 + 118:voice * 128 + 128])
        lcd = "".join(self.b.lcd.lines())
        return (self.ram(0x20A1) == 0 and self.ram(0x20AF) == 0
                and self.ram(0x209D) == voice
                and bytes(self.b.ram[0x1091:0x109B]) == name
                and name.decode("ascii") in lcd)

    def cursor(self, voice):
        self.wait(f"cursor {voice}",
                  lambda: self.number_attr(voice) == CURSOR)


def check_directory():
    t = Bench()
    start = t.ram(0x209D)
    t.panel(0)                                  # voice 1
    t.wait("voice 1", lambda: t.loaded(0) and t.marker(0) == CURRENT)
    t.key("UP")                                 # wraps to 32
    t.cursor(31)
    t.key("DOWN")
    t.key("RIGHT")
    t.cursor(16)
    t.key("DOWN")
    t.cursor(17)
    assert t.number_attr(16) == PLAIN
    assert t.loaded(0) and not t.ed.taps, "browsing must not press buttons"
    t.key("ENTER")
    t.wait("load 18", lambda: t.loaded(17) and t.marker(17) == CURRENT)
    t.key("LEFT")
    t.cursor(1)
    t.panel(4)                                  # panel picks voice 5
    t.wait("follow panel", lambda: t.marker(4) == CURRENT)
    assert t.number_attr(1) == PLAIN, "the cursor follows the panel"
    print(f"PASS: Voices cursor, wrapping, Enter, panel sync ({start=})")


def check_reload():
    # Enter while the firmware is in Edit with a changed voice
    t = Bench()
    t.panel(4)
    t.panel(36)
    t.wait("edit", lambda: t.page("Voice Edit"))
    t.panel(6)
    t.key("INC", .3)
    t.key("F1")
    t.wait("Voices", lambda: t.page("Voices"))
    assert t.ram(0x20A1) == 1
    t.key("DOWN")
    t.cursor(5)
    t.key("ENTER", .05)
    t.key("F1")                                 # straight on to Edit
    t.wait("load 6 from edit mode", lambda: t.loaded(5))
    run(t.b, t.ed, .2)
    assert t.page("Voice Edit"), "loading must not flip the page back"
    name = bytes(t.b.ram[5 * 128 + 118:6 * 128]).decode("ascii").rstrip()
    assert name in t.ed.text().splitlines()[3]
    print("PASS: Enter from edit mode, then straight to the Edit page")


def check_name():
    t = Bench()
    t.key("F1")
    t.key("F5", .52)
    assert t.ed.attr_at(3, 0) == 0x1B, t.ed.text()
    assert t.b.lcd.lines()[1].startswith("NAME= "), t.b.lcd.lines()
    keys = "A LEFT Z SPACE 1 MINUS DOT RIGHT T Y ENTER".split()
    run(t.b, t.ed, 1.6, [(i * .05, *KEYS[k]) for i, k in enumerate(keys)])
    name = bytes(t.b.ram[0x1091:0x109B])
    assert name == b"Z 1-. TY1 ", (name, t.b.lcd.lines(), t.ed.taps)
    assert t.ram(0x20A4) == 2 and not t.ram(0x20AE), t.b.lcd.lines()
    assert not t.b.lcd.lines()[1].startswith("NAME= "), t.b.lcd.lines()
    assert t.ram(0x20A3) == 6 and not t.b.cpu.ram[0x19], t.ed.taps
    assert not any(t.b.sub.panel), t.ed.taps
    print("PASS: queued name entry, cursor, CHAR release and return to Algorithm")


def check_protected():
    t = Bench()
    before = bytes(t.b.ram[:4096])
    t.key("DOWN")
    t.key("F2")
    t.key("ENTER", .6)
    assert bytes(t.b.ram[:4096]) == before and t.ram(0x209D) == 0
    assert not any(t.b.sub.panel)
    print("PASS: protected Store leaves the bank and selected voice alone")


def check_cartstore():
    t = Bench()
    before = bytes(t.b.ram[:4096])
    t.b.insert(before, protect=False)
    t.panel(34)
    t.panel(40)
    t.panel(37)
    t.key("F3")
    t.key("DOWN")
    t.key("DOWN")
    t.cursor(1)
    t.key("F2")
    t.key("ENTER", .8)
    assert t.b.cart[246:256] == before[118:128], (t.b.lcd.lines(), t.ed.taps)
    assert t.b.ram[:4096] == before
    assert not any(t.b.sub.panel)
    print("PASS: Store to cartridge leaves internal voices unchanged")


def check_store():
    t = Bench()
    t.panel(33)
    t.panel(40)
    t.panel(37)
    t.key("F1")
    t.key("F5", .5)
    t.key("Z")
    t.key("ENTER", .2)
    t.key("F1")
    t.key("DOWN")
    t.cursor(1)
    before = bytes(t.b.ram[:4096])
    t.key("F2")
    t.key("ESC")
    assert bytes(t.b.ram[:4096]) == before
    t.key("F2")
    t.key("ENTER")
    t.wait("Store accepted", lambda: "Storing voice..." in t.ed.text(), .2)
    run(t.b, t.ed, .68)
    assert t.b.ram[246:256] == b"ZRASS   1 ", (t.b.lcd.lines(), t.ed.taps)
    assert t.b.ram[:128] == before[:128] and t.b.ram[256:4096] == before[256:]
    assert not any(t.b.sub.panel)
    print("PASS: Store edits to slot 2 only")


def check_recall():
    t = Bench()
    t.key("F1")
    t.key("F5", .5)
    t.key("Z")
    t.key("ENTER", .2)
    t.key("F1")
    t.key("DOWN")
    t.key("ENTER", .5)
    assert t.loaded(1)
    t.key("F4")
    t.key("ESC")
    assert t.loaded(1)
    t.key("F4")
    t.key("ENTER")
    t.wait("Recall accepted", lambda: "Recalling edits..." in t.ed.text(), .2)
    run(t.b, t.ed, .88)
    assert t.b.ram[0x1091:0x109B] == b"ZRASS   1 ", (t.b.lcd.lines(), t.ed.taps)
    assert t.page("Voice Edit") and not any(t.b.sub.panel)
    print("PASS: Recall restores edits after loading another voice")


def check_limits():
    t = Bench()
    t.key("END")
    t.cursor(31)
    t.key("PGUP")
    t.cursor(15)
    t.key("PGDN")
    t.cursor(31)
    t.key("HOME")
    t.key("DOWN")
    t.cursor(1)
    assert t.loaded(0)
    t.panel(36)
    t.panel(20)

    def value(key, suffix, seconds=.24):
        t.key(key, seconds)
        assert t.b.lcd.lines()[1].rstrip().endswith(suffix), (key, suffix, t.b.lcd.lines())

    value("END", "= 0")
    value("PGUP", "=10", 1.25)
    value("PGDN", "= 0", 1.25)
    value("EQ", "= 1")
    value("END", "= 0")
    value("HOME", "=99")
    value("MINUS", "=98")
    value("HOME", "=99")
    t.panel(19)
    value("HOME", "=+7")
    value("END", "=-7")
    t.key("TAB", .6)
    t.key("DOWN", .4)
    value("HOME", "=12")
    value("END", "= 0")
    print("PASS: Voices jumps and data entry endpoints, signed detune and pitch bend")


def check_help():
    t = Bench()
    t.wait("Editor", lambda: "Voices / Internal" in t.ed.text())
    t.key("DOWN")
    t.key("ESC", .25)
    assert "Voices / Controls" in t.ed.text()
    t.key("ENTER")
    t.key("ESC", .25)
    t.cursor(1)
    assert t.loaded(0)
    t.key("F4")
    t.wait("Recall prompt", lambda: "Recall edits? Enter yes / Esc cancel" in t.ed.text())
    t.key("ESC")
    t.ed.bank_error = True
    t.wait("reject", lambda: "Bank rejected" in t.ed.text())
    t.key("F2")
    t.wait("Store prompt", lambda: "Overwrite slot? Enter yes / Esc cancel" in t.ed.text())
    t.key("ESC")
    t.wait("reject after cancel", lambda: "Bank rejected" in t.ed.text())
    t.ed.bank_error = False
    t.ed.keys_on = False
    t.wait("Panel footer", lambda: "Panel" in t.ed.text())
    t.key("ESC", .25)
    assert "DX7 Panel / Controls" in t.ed.text()
    t.key("ESC", .25)
    assert "Panel" in t.ed.text() and "F11" not in t.ed.text()
    print("PASS: help follows the keyboard mode")


def check_cartridge():
    t = Bench()
    t.b.ram[0x10AF] = 1                         # a cartridge voice plays
    t.wait("empty slot", lambda: "Empty Slot" in t.ed.text()
           and "BRASS" not in "".join(t.ed.text().splitlines()[3:19]))
    t.key("DOWN")
    t.key("ENTER")
    assert not t.ed.taps, "nothing to load"
    t.key("F3")
    t.wait("internal voices", lambda: "BRASS" in t.ed.text().splitlines()[3])
    t.wait("no current voice", lambda: all(
        t.marker(v) != CURRENT for v in range(32)))
    t.key("DOWN")
    t.cursor(0)
    t.key("DOWN")
    t.key("KPENTER")
    t.wait("load 2", lambda: t.loaded(1) and t.marker(1) == CURRENT)
    print("PASS: internal voice loaded after a cartridge voice")


def check_slot():
    t = Bench()
    voices = (Path(__file__).resolve().parents[1] / "rom" /
              "DX7-ROM3A.syx").read_bytes()[6:4102]
    t.b.insert(voices)
    t.panel(2)
    t.wait("voice 3", lambda: t.loaded(2) and t.marker(2) == CURRENT)
    t.key("PADX")                               # as F3
    t.wait("cartridge", lambda: "Cartridge" in t.ed.text().splitlines()[2])
    name = [voices[v * 128 + 118:][:10].decode("ascii") for v in range(32)]
    t.wait("second column", lambda: name[-1].rstrip() in t.ed.text().splitlines()[18][20:])
    rows = t.ed.text().splitlines()
    for v in range(32):
        assert name[v].rstrip() in rows[3 + v % 16][v // 16 * 20:], v
    assert t.marker(2) != CURRENT and not t.ed.taps
    t.key("DOWN")
    t.cursor(0)
    t.key("DOWN")
    t.cursor(1)
    t.key("ENTER")
    t.wait("cartridge voice 2", lambda: t.ram(0x20AF) == 1
           and t.ram(0x209D) == 1 and t.marker(1) == CURRENT)
    assert bytes(t.b.ram[0x1091:0x109B]).decode("ascii") == name[1]
    t.panel(37)                                 # the panel goes back
    t.panel(8)
    t.wait("internal again", lambda: t.loaded(8)
           and t.marker(8) == CURRENT
           and "Internal" in t.ed.text().splitlines()[2])
    print("PASS: cartridge Voices, loading from it, following the panel")


def check_operators():
    t = Bench()
    t.key("F1")
    t.wait("Edit page", lambda: t.page("Voice Edit"))
    assert t.ram(0x20A1) == 0
    all_on = t.ram(0x209B)
    assert all_on == 0x3F, hex(all_on)
    before = bytes(t.b.ram[0x1000:0x109B])
    t.key("1")
    assert not t.ed.taps
    t.key("SHIFT+1", .04)                             # queued behind EDIT
    t.key("SHIFT+6", .04)
    t.key("SHIFT+3", .04)
    t.wait("OP1, OP3, OP6 off", lambda: t.ram(0x209B) == 0b010110)
    for op, row, col, on in ((1, 8, 0, 0), (2, 8, 20, 1), (3, 13, 0, 0),
                             (4, 13, 20, 1), (5, 18, 0, 1), (6, 18, 20, 0)):
        want = 0x1A if on else 0xF5
        t.wait(f"OP{op} title", lambda: t.ed.attr_at(row, col) == want)
    for name in "136":
        t.key("SHIFT+" + name, .25)
    t.wait("all on", lambda: t.ram(0x209B) == 0x3F)
    assert bytes(t.b.ram[0x1000:0x109B]) == before, "voice data changed"
    rows = t.ed.text().splitlines()
    assert "Arrows" not in rows[23] and "[Esc] Controls" in rows[25], rows[23:]
    t.key("SHIFT+2", .3)
    t.key("F2", .6)                             # editing still works after it
    assert "Pitch EG" in t.ed.text().splitlines()[3]
    t.wait("E29 selected", lambda: t.ram(0x20A3) == 28)
    print("PASS: operator keys 1-6, titles, voice data, Edit footer")


def check_steps():
    t = Bench()
    t.panel(36)
    t.panel(9)                                  # LFO speed
    t.wait("LFO speed", lambda: t.ram(0x20A3) == 9)
    # 70 steps: the editor used to give up 60 presses after the last key
    t.b.ram[0x1000 + 137] = 29
    for _ in range(7):
        t.key("PGUP", .04)
    t.wait("29 to 99", lambda: t.ram(0x2000 + 137) == 99, 15)
    run(t.b, t.ed, .3)
    t.key("DEC", .3)
    assert t.ram(0x2000 + 137) == 98, "leftover steps"
    print("PASS: a 70-step change arrives complete")


CHECKS = {"name": check_name, "store": check_store, "recall": check_recall,
          "directory": check_directory, "reload": check_reload,
          "limits": check_limits, "help": check_help, "cartridge": check_cartridge,
          "slot": check_slot, "protected": check_protected, "cartstore": check_cartstore,
          "operators": check_operators, "steps": check_steps}

if __name__ == "__main__":
    for section in sys.argv[1:] or CHECKS:
        CHECKS[section]()
