#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Play tools/make_tx7_test.py's MIDI file into the Python DX7 board.

The file is parsed from disk and sent to the v1.8 firmware as a 31,250
baud serial line. Every voice dump must arrive unchanged in the edit
buffer, every note must start and stop one EGS voice, and the sine
sections must reach the EGS as the frequencies in the cue sheet. Waits
longer than GAP are cut short, so this checks events, not real time. The
factory voices are compared with the firmware's own unpacking. It runs DX7
firmware; check_tx7_firmware.py compares that with the TX7's own.

The file is cut at voice dumps into parts that run side by side, each on a
freshly booted board.

Usage: python sim/check_tx7_midi.py [folder with the .mid files]
"""
from concurrent.futures import ProcessPoolExecutor
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "tools"))
from dx7_board import Board, E_HZ       # noqa: E402
from egs_model import Egs               # noqa: E402
from make_tx7_test import FACTORY, unpack   # noqa: E402
from ops_model import read_hex          # noqa: E402

GAP = 0.12                              # longest wait simulated, seconds
EDIT = 0x1000                           # edit buffer, offset in RAM
FS = 9.4265e6 / 2 / 96                  # OPS sample rate


def parse(path):
    """Return [(ms, message bytes)] and the total length in ms."""
    d = open(path, "rb").read()
    assert d[:14] == b"MThd\0\0\0\6\0\0\0\1" + (500).to_bytes(2, "big")
    assert d[14:18] == b"MTrk"
    assert int.from_bytes(d[18:22], "big") == len(d) - 22
    p, t, out = 22, 0, []

    def vlq():
        nonlocal p
        n = 0
        while True:
            b = d[p]
            p += 1
            n = n << 7 | b & 127
            if b < 128:
                return n

    while p < len(d):
        t += vlq()
        st = d[p]
        p += 1
        if st == 0xFF:
            kind = d[p]
            p += 1
            n = vlq()
            body = d[p:p + n]
            p += n
            if kind == 0x51:
                assert int.from_bytes(body, "big") == 500000
            if kind == 0x2F:
                assert p == len(d)
        elif st == 0xF0:
            n = vlq()
            out.append((t, b"\xF0" + d[p:p + n]))
            p += n
        else:
            assert 0x80 <= st < 0xF0
            n = 1 if st & 0xE0 == 0xC0 else 2
            out.append((t, d[p - 1:p + n]))
            p += n
    return out, t


class MidiBoard(Board):
    """Board with a MIDI line on the CPU's P23."""

    def __init__(self, *args):
        self.line, self.pos, self.t0 = [], 0, 0
        super().__init__(*args)

    def queue(self, data):
        self.line = [b for v in data
                     for b in (0, *(v >> i & 1 for i in range(8)), 1)]
        self.t0 = self.cpu.cycles

    def hook(self):
        super().hook()
        if self.line:
            i = int((self.cpu.cycles - self.t0) * 31250 / E_HZ)
            if i >= len(self.line):
                self.line = []
                self.cpu.p2_in |= 8
            elif self.line[i]:
                self.cpu.p2_in |= 8
            else:
                self.cpu.p2_in &= ~8


def boot(bank):
    rom = os.path.join(ROOT, "rom")
    b = MidiBoard(
        open(os.path.join(rom, "DX7-V1-8", "DX7-V1-8.OBJ"), "rb").read(),
        open(os.path.join(rom, "dx7", "hd6805s1p-a33.ic13"), "rb").read())
    b.ram[:4096] = bank[6:4102]
    b.run(int(1.6 * E_HZ))
    # What the user sets on the panel: Memory Protect off, SYS INFO AVAIL
    ram = b.cpu.ram
    ram[0x88 - 0x80] &= ~0x40
    ram[0xF8 - 0x80] = 1
    return b


def rom1a():
    return open(os.path.join(ROOT, "rom", "DX7-ROM1A.syx"), "rb").read()


def check_unpack(number):
    """Let the firmware unpack the voice with a program change."""
    bank = rom1a()
    b = boot(bank)
    b.queue(bytes([0xC0, number - 1]))
    b.run(int(0.4 * E_HZ))
    return b.ram[EDIT:EDIT + 155] == bytes(unpack(bank, number))


def split(events, total, parts):
    """Cut before voice dumps, near equal numbers of messages."""
    out, start = [], 0
    for i, (t, m) in enumerate(events):
        if m[0] == 0xF0 and i - start >= len(events) / parts:
            out.append((events[start:i], t))
            start = i
    return out + [(events[start:], total)]


def play(part):
    events, total = part
    b = boot(rom1a())
    exp = read_hex("ops_exp.hex")
    egs, seen = Egs(), 0
    held, voices = [], 0
    vced, worst, sines, most = None, 0.0, 0, 0
    errors = []

    def err(t, msg):
        errors.append("%9.3f s: %s" % (t / 1000, msg))

    i = 0
    while i < len(events):
        t = events[i][0]
        group = []
        while i < len(events) and events[i][0] == t:
            group.append(events[i][1])
            i += 1
        until = events[i][0] if i < len(events) else total
        data = b"".join(group)
        b.queue(data)
        sent = len(data) * 10 / 31250
        if sent * 1000 > until - t:
            err(t, "%.1f ms of data in a %d ms gap" % (sent * 1000,
                                                       until - t))
        b.run(int((sent + min((until - t) / 1000, GAP)) * E_HZ))

        keys = []
        for _, a, v in b.egs_log[seen:]:
            egs.write(a, v)
            if a == 0xF1:
                keys.append(v)
        seen = len(b.egs_log)

        for m in group:
            if m[0] == 0xF0:
                assert len(m) == 163 and sum(m[6:162]) & 127 == 0
                vced = m[6:161]
                if bytes(b.ram[EDIT:EDIT + 155]) != vced:
                    err(t, "voice dump not in the edit buffer")
        ons = [m[1] for m in group if m[0] == 0x90]
        offs = [m[1] for m in group if m[0] == 0x80]
        for n in offs:
            held.remove(n)
        held += ons
        most = max(most, len(held))
        if ons and sum(v & 1 for v in keys) != len(ons):
            err(t, "%d notes, key events %s" % (len(ons), keys))
        if sum(egs.gate) != len(held):
            err(t, "%d notes held, %d voices gated" % (len(held),
                                                       sum(egs.gate)))
        voices += len(ons)

        # Operator 1 alone at any ratio: check the frequency number
        if ons and all(vced[21 * k + 16] == 0 for k in range(5)):
            got = []
            for v in range(16):
                if egs.gate[v]:
                    f = egs.freq(80 + v)
                    step = ((2048 + exp[f & 1023]) << (f >> 10)) >> 5
                    got.append(step * FS / 2 ** 22)
            ratio = (vced[123] or 0.5) * (1 + vced[124] / 100)
            want = [440 * 2 ** ((n - 69) / 12) * ratio for n in held]
            for g, w in zip(sorted(got), sorted(want)):
                cents = 1200 * math.log2(g / w)
                worst = max(worst, abs(cents))
                if abs(cents) > 5:
                    err(t, "%.1f Hz, wanted %.1f" % (g, w))
            sines += 1

    return voices, most, sines, worst, errors


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        HERE, "out", "tx7")
    workers = max(1, min(8, (os.cpu_count() or 2) // 2))
    failed = False
    with ProcessPoolExecutor(workers) as pool:
        jobs = []
        for name in ("tx7_test.mid", "tx7_level.mid"):
            events, total = parse(os.path.join(folder, name))
            parts = split(events, total, 12) if "test" in name else [
                (events, total)]
            assert sum(len(p[0]) for p in parts) == len(events)
            jobs.append((name, len(events), total,
                         [pool.submit(play, p) for p in parts]))
        unpacked = pool.map(check_unpack, [n for n, _ in FACTORY])
        for name, count, total, futures in jobs:
            res = [f.result() for f in futures]
            errors = [e for x in res for e in x[4]]
            print("%s: %d:%02d, %d messages, %d notes, up to %d held" % (
                name, *divmod(total // 1000, 60), count,
                sum(x[0] for x in res), max(x[1] for x in res)))
            print("  %d sine steps, worst pitch error %.2f cents" % (
                sum(x[2] for x in res), max(x[3] for x in res)))
            for e in errors[:30]:
                print("  ERROR", e)
            failed |= bool(errors)
        for (_, name), ok in zip(FACTORY, unpacked):
            if not ok:
                print("ERROR %s differs from the firmware's copy" % name)
                failed = True
    if failed:
        sys.exit("FAIL")
    print("PASS")


if __name__ == "__main__":
    main()
