#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
"""Chance that a voice reset leaves the envelope at zero, by release rate.

A voice dump pulses the gate for about 1.9 samples at the previous voice's
rates. The TX7 recording tx7_env6 shows how often that leaves the level at
zero instead of 512 (docs/DAC_PLAN.md, "The climb explained"). This runs
the same reset on sim/egs_model.py at many clock phases. About 10 seconds.
"""
import random

from egs_model import Egs

PULSE = 1.876                   # samples, 45 CPU cycles
SLOT = 80                       # operator 1, voice 1
# Prior attack and release rate: trials at zero of 32 on the TX7
TX7 = {(12, 38): 0, (12, 48): 2, (12, 52): 0, (12, 56): 1, (12, 57): 6,
       (12, 58): 12, (12, 59): 11, (12, 60): 20, (12, 61): 16,
       (12, 62): 23, (12, 63): 26, (63, 38): 24}


def reset(attack, release, rnd):
    e = Egs()
    e.n = rnd.randrange(1 << 14)

    def run(count):
        for _ in range(count):
            e.slot(SLOT)
            e.n = e.n + 1 & 0x3FFF

    def finish():
        while e.stage[SLOT] != 4:
            run(1)

    def pulse():
        start = rnd.random()
        run(1)
        e.write(0xF1, 1)
        run(int(start + PULSE))
        e.write(0xF1, 2)

    # Fast release of a note, then the reset by the dump of the prior voice
    e.eg_rate[20:24] = [63] * 4
    e.total_level[SLOT] = 15
    e.level[SLOT] = rnd.randrange(3840, 4080)
    e.stage[SLOT] = 3
    finish()
    e.total_level[SLOT] = 0xFF
    pulse()
    run(4)
    finish()
    # The reset under test runs at the prior voice's rates for 199 samples
    e.eg_rate[20:24] = [attack, 63, 63, release]
    pulse()
    run(199)
    e.eg_rate[20:24] = [12, 63, 63, 63]
    finish()
    return e.level[SLOT] < 16


def main():
    rnd = random.Random(6)
    chance = {}
    for rates, count in TX7.items():
        chance[rates] = sum(reset(*rates, rnd) for _ in range(300)) / 300
        print("attack q%d, release q%d: model %3.0f%%, TX7 %3.0f%%" % (
            *rates, 100 * chance[rates], 100 * count / 32))
    slow = [chance[12, q] for q in (38, 48, 52, 56)]
    climb = [chance[12, q] for q in (57, 58, 59, 60)]
    assert max(slow) < 0.08, "slow releases must leave 512"
    assert 0.1 < climb[0] < climb[1] < climb[2] < climb[3], "no climb"
    assert min(chance[12, q] for q in (60, 61, 62, 63)) > 0.7
    assert chance[63, 38] > 0.65, "a fast attack must reach zero"
    print("PASS: the reset depends on the release rate as on the TX7")


if __name__ == "__main__":
    main()
