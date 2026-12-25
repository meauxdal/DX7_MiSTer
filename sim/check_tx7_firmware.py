#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Compare what the TX7 v1.4 and DX7 v1.8 firmwares write to the EGS and OPS.

Both get the voices and notes of tools/make_tx7_test.py over MIDI. The
steps that measure the chips (sections 0 to 5 and 7) must give the same
operator, voice pitch and OPS registers, so that a difference in the TX7
recording there comes from the chips or the analogue side, not from the
firmware. The factory voices do differ: the total levels are listed, and so
is a velocity sweep, because the TX7 has its own velocity table and puts
keyboard scaling breakpoints one semitone higher.

The TX7 board here is only what this needs: memory map from the service
manual, the HD6303X's extra ports and RAM, MIDI bytes delivered straight to
the serial receiver. No LCD, cassette or panel.

Usage: python sim/check_tx7_firmware.py     (about a minute)
"""
from concurrent.futures import ProcessPoolExecutor
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "tools"))
import check_tx7_midi                       # noqa: E402
from hd6303 import HD6303                   # noqa: E402
from make_tx7_test import dump, make_test, operator, voice  # noqa: E402

TX7_ROM = os.path.join(ROOT, "rom", "Yamaha TX7 (v1.4)",
                       "Yamaha TX7 (v1.4).bin")
TX7_E_HZ = 4.71e6 / 4
STEP_DB = 6.0206 / 16                       # one total level step
COMMON = [*range(0x20, 0x2C), *range(0x30, 0x36), *range(0x40, 0x58),
          *range(0x60, 0x78), *range(0xE0, 0xE6)]   # same for all voices
VELOCITIES = [1, *range(8, 128, 8), 100, 127]


class HD6303X(HD6303):
    """HD6303R model plus ports 5 and 6 and RAM from $40."""

    EXTERNAL_REGS = ()

    def __init__(self, *bus):
        self.p5 = 0x4F              # no switch pressed, battery not checked
        self.p6 = self.ddr6 = 0     # LCD data; reads 0 = never busy
        self.low = bytearray(64)    # $40-$7F
        self.rx, self.rx_at, self.tx_at = [], 0, None
        super().__init__(*bus)

    def internal(self, a):
        return "reg" if a < 0x20 else "ram" if 0x80 <= a <= 0xFF else None

    def reg_read(self, a):
        extra = {0x0F: 0, 0x15: self.p5, 0x17: self.p6 & self.ddr6}
        return extra[a] if a in extra else super().reg_read(a)

    def reg_write(self, a, v):
        if a == 0x17:
            self.p6 = v
        elif a == 0x16:
            self.ddr6 = v
        elif a != 0x0F:
            super().reg_write(a, v)

    def sci_tick(self):
        if self.rx and self.cycles >= self.rx_at:
            assert not self.trcsr & 0x80, "MIDI overrun"
            self.rdr = self.rx.pop(0)
            self.trcsr |= 0x80
            self.rx_at += TX7_E_HZ / 3125
        if not self.trcsr & 0x20:
            if self.tx_at is None:
                self.tx_at = self.cycles + TX7_E_HZ / 3125
            elif self.cycles >= self.tx_at:
                self.trcsr |= 0x20
                self.tx_at = None


class Tx7:
    hz = TX7_E_HZ

    def __init__(self):
        with open(TX7_ROM, "rb") as f:
            self.rom = f.read()
        self.ram = bytearray(0x2000)
        self.egs_log, self.ops_log = [], []
        self.cpu = HD6303X(self.read, self.write)
        self.run(1.6)
        # Key limits belong to the stored function data, which is blank
        # here. $6E = 0 plays every key.
        self.cpu.low[0x6E - 0x40] = 0

    def read(self, a):
        if a >= 0xC000:
            return self.rom[a - 0xC000]
        if 0x6000 <= a < 0x8000:
            return self.ram[a - 0x6000]
        if 0x40 <= a < 0x80:
            return self.cpu.low[a - 0x40]
        return 0 if 0x4000 <= a < 0x4800 else 0xFF

    def write(self, a, v):
        if 0x6000 <= a < 0x8000:
            self.ram[a - 0x6000] = v
        elif 0x40 <= a < 0x80:
            self.cpu.low[a - 0x40] = v
        elif 0x5000 <= a < 0x5800:
            self.egs_log.append((a & 0xFF, v))
        elif 0x5800 <= a < 0x6000:
            self.ops_log.append((a & 1, v))
        elif 0x4800 <= a < 0x5000 and v >= 0x20:
            # The battery test ramps the volume voltage until it passes the
            # battery's; below $17 the firmware calls the battery empty
            self.cpu.p5 &= ~0x40

    def run(self, secs):
        end = self.cpu.cycles + int(secs * self.hz)
        while self.cpu.cycles < end:
            self.cpu.step()
            self.cpu.trace.clear()

    def send(self, data, wait):
        self.cpu.rx += data
        self.cpu.rx_at = max(self.cpu.rx_at, self.cpu.cycles)
        self.run(len(data) / 3125 + wait)

    def edit(self):
        return self.ram[0x101E:0x101E + 155]

    def logs(self):
        return self.egs_log, self.ops_log


class Dx7:
    def __init__(self):
        self.b = check_tx7_midi.boot(check_tx7_midi.rom1a())

    def send(self, data, wait):
        self.b.queue(data)
        self.b.run(int((len(data) / 3125 + wait) * check_tx7_midi.E_HZ))

    def edit(self):
        return self.b.ram[check_tx7_midi.EDIT:check_tx7_midi.EDIT + 155]

    def logs(self):
        return ([e[1:] for e in self.b.egs_log],
                [(a & 1, v) for _, a, v in self.b.ops_log])


def play(synth, vced, chords):
    """Registers after each chord, a tuple (common, pitches, OPS, levels)."""
    out = []
    synth.send(dump(vced), 0.35)
    assert bytes(synth.edit()) == bytes(vced), "voice not received"
    for notes, velocity in chords:
        first = len(synth.logs()[0])
        synth.send(b"".join(bytes([0x90, n, velocity]) for n in notes), 0.06)
        egs, ops = synth.logs()
        r = dict(egs)
        on = {v >> 2 & 15 for a, v in egs[first:] if a == 0xF1 and v & 1}
        assert len(on) == len(notes), "%d notes, %d voices" % (
            len(notes), len(on))
        out.append(([r[a] for a in COMMON],
                    sorted(r[2 * k] << 8 | r[2 * k + 1] for k in on),
                    ops[-2:],
                    sorted([r[0x80 + 16 * op + k] for op in range(6)]
                           for k in on)))
        synth.send(b"".join(bytes([0x80, n, 64]) for n in notes), 0.06)
    return out


def job(synth, items):
    s = synth()
    return [play(s, *i) for i in items]


def main():
    groups = []                     # (voice, chords, texts)
    for st in make_test(check_tx7_midi.rom1a()).steps:
        velocity = (int(st["text"].split()[-1])
                    if "velocity" in st["text"] else 100)
        if not groups or groups[-1][0] != st["voice"]:
            groups.append((st["voice"], [], []))
        groups[-1][1].append((st["notes"], velocity))
        groups[-1][2].append((st["section"], st["text"]))
    # Every 8th note of the long sweeps is enough
    groups = [(v, c, t) if len(c) < 10 else (v, c[::8], t[::8])
              for v, c, t in groups]
    ops = {k: operator(80) for k in range(1, 7)}
    for k in ops:
        ops[k][15] = 8 - k          # operator 1: sensitivity 7 ... 6: 2
    items = [(v, c) for v, c, _ in groups] + [
        (voice("VELOCITY", ops), [([60], x) for x in VELOCITIES])]

    parts = max(1, min(8, (os.cpu_count() or 2) // 2))
    with ProcessPoolExecutor(parts) as pool:
        # The DX7 model also runs its sub-CPU, so it gets more of the workers
        few = max(1, parts // 4)
        futures = [[pool.submit(job, s, items[w::n]) for w in range(n)]
                   for s, n in ((Dx7, max(1, parts - few)), (Tx7, few))]
        dx, tx = ([f[i % len(f)].result()[i // len(f)]
                   for i in range(len(items))] for f in futures)

    same, bad = 0, 0
    print("Total levels, operator 6 to 1, where they differ")
    for (_, _, texts), a, b in zip(groups, dx, tx):
        for (section, text), d, t in zip(texts, a, b):
            if d == t:
                same += 1
                continue
            if section[0] != "6" or d[:3] != t[:3]:
                bad += 1
                print("ERROR", section, text, d, t)
                continue
            for x, y in zip(d[3], t[3]):
                print("  %-34s DX7 %s   TX7 %s" % (
                    (section[2:] + ", " + text)[:34],
                    " ".join("%3d" % v for v in x),
                    " ".join("%3d" % v for v in y)))
    print("\nVelocity: TX7 louder than the DX7 by, dB")
    print("  sensitivity" + "".join("%7d" % s for s in range(2, 8)))
    for v, d, t in sorted(zip(VELOCITIES, dx[-1], tx[-1])):
        print("  vel %3d    " % v + "".join(
            "%7.1f" % ((x - y) * STEP_DB) for x, y in zip(d[3][0], t[3][0])))
    print("\n%d steps identical" % same)
    if bad:
        sys.exit("FAIL")
    print("PASS")


if __name__ == "__main__":
    main()
