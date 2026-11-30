#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Stimulus for the OPS test (sim/run_ops.sh): hand-written EGS inputs.

Covers every algorithm and feedback level (per-voice algorithm writes, so
16 algorithms run at once), broadcast writes as the firmware does them,
key sync with KON strobes, mute, levels from silent to full with COM
clamping, and F from 0 to the top. Deterministic (fixed seed).
"""
import random
import sys

rnd = random.Random(7)
out = []


def w(ds, d):
    out.append("W %d %02x" % (ds, d))


def p(slot, f, ec):
    out.append("P %d %04x %03x" % (slot, f, ec))


def run(n):
    out.append("R %d" % n)


def musical_slots(lo=0xA00, hi=0xFFF):
    # F around 100 Hz .. 5 kHz (see sim/ops_model.py: inc = 2^(F/1024) / 32)
    for s in range(96):
        p(s, rnd.randint(0x2000, 0x3000), rnd.randint(lo, hi))


# 1. firmware style: key sync off, one algorithm for all voices
w(0, 0x50)
w(1, 22 << 3 | 7)
musical_slots()
run(150)

# 2. per-voice algorithms 0-15 then 16-31, feedback 0-7 in turn
for base in (0, 16):
    for v in range(16):
        w(0, v)
        w(1, (base + v) << 3 | (v & 7))
    musical_slots(0x800)
    run(200)

# 3. key sync on (broadcast through $30), KON strobes on a few slots
w(0, 0x30)
w(1, 1 << 3 | 5)
musical_slots()
run(40)
for s in (0, 17, 34, 51, 68, 85, 95):
    out.append("K %d" % s)
run(40)

# 4. levels: silent, quiet, full; F extremes
for s in range(96):
    p(s, rnd.choice([0, 0x3FFF, rnd.randint(0, 0x3FFF)]),
      rnd.choice([0, 1, 0x100, 0xFFF, rnd.randint(0, 0xFFF)]))
w(0, 0x50)
w(1, 31 << 3 | 6)
run(60)

# 5. mute (test reset) for a while, then back
w(0, 0x80)
run(5)
w(0, 0x50)
w(1, 4 << 3 | 3)
run(40)

# 6. a writes that must be ignored: select pattern ?1?1?? leaves the
# A register alone
w(0, 0x14)
w(1, 0xFF)
run(20)

sys.stdout.write("\n".join(out) + "\n")
