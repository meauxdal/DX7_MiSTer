#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Check the joypad's A and X buttons against Yamaha v1.8. The other
buttons send ordinary editor keys; sim/run_pad.sh checks the hardware side.

Usage: python sim/check_editor_pad.py
"""

from check_editor_directory import Bench


def main():
    t = Bench()
    t.panel(0)
    t.wait("voice 1", lambda: t.loaded(0))
    t.key("PADX")                               # cartridge and back
    t.wait("cartridge", lambda: "Empty Slot" in t.ed.text())
    t.key("PADX")
    t.wait("internal", lambda: "Internal" in t.ed.text())
    t.key("DOWN")
    t.cursor(1)
    assert t.page("Directory") and not t.ed.taps
    t.key("PADA")
    t.wait("A loads voice 2", lambda: t.loaded(1))
    t.key("F1")
    t.wait("Edit", lambda: t.page("Voice Edit"))
    t.panel(36)
    t.panel(6)                                  # algorithm
    before = t.ram(0x2000 + 134)
    t.key("PADA", .4)
    assert t.ram(0x2000 + 134) == before + 1, "A is +1 in Edit"
    t.key("MINUS", .4)
    assert t.ram(0x2000 + 134) == before
    t.key("PADX", .3)
    t.wait("EG graphs", lambda: any(t.ed.bmp[9 * 320:]))
    t.key("PADX", .6)                           # then as F3
    t.wait("scaling view", lambda: 20 <= t.ram(0x20A3) <= 24)
    t.key("PADX", .3)
    t.wait("scaling graphs", lambda: any(t.ed.bmp[9 * 320:]))
    t.key("PADX", .6)
    t.wait("EG view", lambda: t.ram(0x20A3) in (20, 21))
    assert not any(t.ed.bmp[9 * 320:])
    t.key("TAB", .6)
    t.wait("Function", lambda: t.page("Function"))
    for title in ("Mod Wheel", "Foot Controller", "Channel Aftertouch",
                  "Breath Controller"):
        t.key("PADX")
        t.wait(title, lambda: title in t.ed.text())
    t.key("PADX")
    t.wait("general", lambda: t.page("Function")
           and "Breath Controller" not in t.ed.text())
    print("PASS: joypad A (load, +1) and X (views of Edit and Function)")


if __name__ == "__main__":
    main()
