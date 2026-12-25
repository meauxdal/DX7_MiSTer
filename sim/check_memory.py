#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Yamaha v1.8 with a cartridge and with battery-backed memory, on the
Python board. sim/run_save.sh checks the files behind them.

  play    voices from a cartridge, no cartridge, format check
  store   storing a voice, saving all 32 and loading them back, both
          protections
  format  the cartridge format function
  power   voices, settings and an unsaved edit survive a power cycle, even
          if everything that dx7_nvram.sv does not watch is random

Usage: python sim/check_memory.py [play|store|format|power ...]
The sections are independent, so they can run side by side; default all.
"""

import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "sim"))
sys.path.insert(0, str(ROOT / "tools"))
from check_tx7_midi import MidiBoard        # noqa: E402
from dx7_board import E_HZ                  # noqa: E402
from make_tx7_test import unpack            # noqa: E402

STORE, PROT_INT, PROT_CRT, EDIT, INT, CRT, FUNC, NO, YES = (
    32, 33, 34, 36, 37, 38, 39, 40, 41)


def bank(name):
    return (ROOT / "rom" / f"DX7-ROM{name}.syx").read_bytes()


def kept(a):
    """The addresses whose changes dx7_nvram.sv saves (quick or slow)"""
    return (a < 0x209F or a == 0x20AF or 0x20A1 <= a <= 0x20AB
            or a in (0x2311, 0x2312, 0x2328, 0x2329, 0x2573, 0x257D)
            or 0x232E <= a <= 0x233C and not a & 1)


class Synth:
    def __init__(self, ram=None, cart=None, protect=True):
        self.b = MidiBoard(
            (ROOT / "rom/DX7-V1-8/DX7-V1-8.OBJ").read_bytes(),
            (ROOT / "rom/dx7/hd6805s1p-a33.ic13").read_bytes())
        self.b.ram[:4096] = bank("1A")[6:4102]
        if ram:
            self.b.ram[:] = ram
        self.b.insert(cart, protect)
        self.run(2.0)

    def run(self, secs):
        self.b.run(int(secs * E_HZ))

    def press(self, *switches, secs=.3):
        """Tap a switch, or hold all but the last one while tapping it.
        Returns the LCD as it was while they were down."""
        panel = self.b.sub.panel
        for n in switches:
            panel[n // 8] |= 1 << n % 8
            self.run(.1)
        shown = self.lcd()
        for n in reversed(switches):
            panel[n // 8] &= ~(1 << n % 8)
            self.run(.1)
        self.run(secs)
        return shown

    def lcd(self):
        return "|".join(self.b.lcd.lines())

    def at(self, a):
        return self.b.ram[a - 0x1000]

    def edit(self):
        return bytes(self.b.ram[0x1000:0x109B])

    def wait(self, text, secs=8.0):
        for _ in range(int(secs / .1)):
            if text in self.lcd():
                return
            self.run(.1)
        raise AssertionError((text, self.lcd()))


def check_play():
    s = Synth(cart=bank("3A")[6:4102])
    s.press(CRT)
    s.press(4)
    want = bytes(unpack(bank("3A"), 5))
    assert s.at(0x20AF) and s.at(0x209D) == 4, s.lcd()
    assert s.edit() == want, s.lcd()
    assert want[145:].decode() in s.lcd() and "CRT" in s.lcd(), s.lcd()
    s.press(INT)
    s.press(4)
    assert not s.at(0x20AF) and s.edit() == bytes(unpack(bank("1A"), 5))
    s.b.insert(None)
    s.press(CRT)
    assert "NOT READY" in s.lcd() or "INSERT" in s.lcd(), s.lcd()
    s.press(5)
    assert s.edit() == bytes(unpack(bank("1A"), 6)), s.lcd()
    # Memory that is not voices: the firmware tests the last 32 bytes
    s.b.insert([0xFF] * 4096)
    s.press(CRT)
    s.press(4)
    assert "FORMAT CONFLICT" in s.lcd(), s.lcd()
    print("PASS: cartridge voices, empty slot, foreign format")


def check_store():
    rom = bank("2A")[6:4102]
    s = Synth(cart=rom)
    s.press(PROT_CRT)
    s.press(NO)                             # the firmware's protection off
    s.press(INT)
    s.press(6)                              # internal voice 7
    s.press(CRT)
    lcd = s.press(STORE)
    assert "PROTECTED" in lcd, lcd
    s.press(STORE, 9)                       # so this only picks voice 10
    assert s.b.cart == rom and s.at(0x209D) == 9, s.lcd()

    s.b.insert(rom, protect=False)          # the switch on the cartridge
    s.press(INT)
    s.press(6)
    s.press(CRT)
    s.press(STORE, 9, secs=1.5)
    one = bytearray(rom)
    one[9 * 128:10 * 128] = bank("1A")[6 + 6 * 128:6 + 7 * 128]
    bad = [i for i in range(4096) if s.b.cart[i] != one[i]]
    assert not bad, (s.lcd(), bad[:9])

    s.press(FUNC)
    s.press(14)                             # button 15: save
    assert "SAVE" in s.lcd(), s.lcd()
    s.press(YES)
    s.press(YES, secs=1)
    s.wait("COMPLETED")
    assert s.b.cart == bank("1A")[6:4102], s.lcd()

    s.b.insert(rom)
    s.press(PROT_INT)
    s.press(NO)
    s.press(FUNC)
    s.press(15)                             # button 16: load
    assert "LOAD" in s.lcd(), s.lcd()
    s.press(YES)
    s.press(YES, secs=1)
    s.wait("COMPLETED")
    assert s.b.ram[:4096] == rom
    print("PASS: store, save all, load all, both protections")


def check_format():
    s = Synth(cart=[0xFF] * 4096, protect=False)
    s.press(PROT_CRT)
    s.press(NO)
    s.press(FUNC)
    s.press(10)                             # button 11
    assert "CARTRIDGE FORM" in s.lcd(), s.lcd()
    s.press(YES)
    s.press(YES, secs=1)
    s.wait("FORMATTING END", 20)
    one = bytes(s.b.cart[:128])
    assert one[118:].startswith(b"INIT VOICE") and bytes(s.b.cart) == one * 32
    s.press(CRT)
    s.press(3)
    assert "INIT VOICE" in s.lcd(), s.lcd()
    print("PASS: a blank cartridge formats to 32 INIT VOICEs")


def sound(s):
    """The sound chips' settings while a note is held, without the LFO"""
    s.b.queue(bytes([0x90, 60, 100]))
    s.run(.5)
    return {r: v for r, v in s.b.egs.items() if r < 0xF0}, s.b.ops_log[-1][2]


def check_power():
    s = Synth()
    s.press(6)
    s.press(PROT_INT)
    s.press(NO)
    s.press(INT)
    s.press(6)
    s.press(STORE, 20, secs=1)              # voice 7 over voice 21
    s.press(FUNC)
    s.press(1)
    s.press(YES)                            # mono
    s.press(2)
    for _ in range(3):
        s.press(YES)                        # bend range
    s.press(7)
    s.press(YES)                            # MIDI channel 2
    s.press(6)
    for _ in range(4):
        s.press(YES)                        # portamento time
    s.press(17)
    s.press(YES)                            # mod wheel
    s.press(INT)
    s.press(10)
    s.press(EDIT)
    s.press(6)
    s.press(YES)                            # an unsaved edit: algorithm
    ram = bytes(s.b.ram)
    voices = ram[:4096]
    assert voices[20 * 128:21 * 128] == voices[6 * 128:7 * 128]

    rnd = random.Random(4)
    part = bytes(v if kept(i + 0x1000) else rnd.randrange(256)
                 for i, v in enumerate(ram))
    whole, partial = Synth(ram), Synth(part)
    for t in (whole, partial):
        assert t.b.ram[:4096] == voices
        assert t.edit() == s.edit() and t.at(0x20A5) == s.at(0x20A5)
        for a in (0x20A9, 0x2328, 0x2329, 0x2573, 0x257D, *range(
                0x232E, 0x233E, 2)):
            assert t.at(a) == s.at(a), hex(a)
        assert t.b.leds == s.b.leds
    assert whole.lcd() == partial.lcd(), (whole.lcd(), partial.lcd())
    for t in (whole, partial):
        t.b.ram[0x1573] = 0                 # channel 1 for sound()
        # A glide starts from the voice's last pitch, which is not saved
        t.b.ram[0x157D] = 0
        t.run(1.0)
    a, b = sound(whole), sound(partial)
    assert len(a[0]) == 200 and a[1] == b[1]
    diff = {hex(r): (v, b[0].get(r)) for r, v in a[0].items()
            if v != b[0].get(r)}
    assert not diff, ("the note differs", diff)
    print("PASS: power cycle, also with random work memory")


CHECKS = {"play": check_play, "store": check_store, "format": check_format,
          "power": check_power}

if __name__ == "__main__":
    for section in sys.argv[1:] or CHECKS:
        CHECKS[section]()
