#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Random-program differential test for the HD6303 model and RTL.

Fills all 64 KB with random bytes (so every op code, addressing mode,
on-chip register and interrupt path gets hit), runs sim/hd6303.py with
random IRQ1 / port input activity, and writes a bus-cycle trace for
sim/tb_hd6303.sv to replay against the RTL.

Usage: python -I sim/cpu_fuzz.py <trace> [cycles] [seed]
"""

import os
import random
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hd6303 import HD6303  # noqa: E402


def main():
    out = sys.argv[1]
    cycles = int(sys.argv[2]) if len(sys.argv) > 2 else 1000000
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    rnd = random.Random(seed)
    mem = bytearray(rnd.getrandbits(8) for _ in range(65536))

    def rd(a):
        return mem[a]

    def wr(a, v):
        mem[a] = v

    cpu = HD6303(rd, wr)
    state = {'sclk': 0}

    def hook():
        # Pins for the next cycle: IRQ1 in occasional bursts, port inputs
        # changing now and then, a fast SCI clock and random RX line.
        if rnd.random() < 0.0005:
            cpu.irq1 = not cpu.irq1
        if rnd.random() < 0.01:
            cpu.p1_in = rnd.getrandbits(8)
        if rnd.random() < 0.01:
            cpu.p2_in = (cpu.p2_in & 0x04) | (rnd.getrandbits(5) & 0x1B)
        state['sclk'] += 1
        if state['sclk'] >= 2:
            state['sclk'] = 0
            cpu.p2_in ^= 0x04

    cpu.hook = hook
    cpu.cycles = 0
    cpu.reset()
    ops = Counter()
    episodes = 0
    with open(out, "w", newline="\n") as f:
        start = 0
        while cpu.cycles < cycles:
            if not (cpu.sleeping or cpu.waiting) and cpu.pending() is None:
                ops[cpu.op] += 1
            cpu.step()
            for a, rw, v, ext, irq, p1, p2 in cpu.trace:
                f.write("%04X %d %s %d %d %02X %02X\n" % (
                    a, rw == 'r', "XX" if v is None else "%02X" % v,
                    ext, irq, p1, p2))
            cpu.trace.clear()
            # Random code soon parks in WAI/SLP with interrupts masked or in
            # a tight loop; start a new episode with fresh memory instead.
            stuck = (cpu.sleeping or cpu.waiting) and cpu.cc & 0x10
            if stuck or cpu.cycles - start > 4000:
                episodes += 1
                for i in range(0, 65536, 4096):
                    mem[i:i + 4096] = rnd.randbytes(4096)
                f.write("R\n")
                cpu.irq1 = False
                cpu.sleeping = cpu.waiting = False
                cpu.reset()
                start = cpu.cycles
    print("%d cycles, %d episodes, %d distinct op codes, least: %s" % (
        cpu.cycles, episodes, len(ops),
        ' '.join('%02X:%d' % kv for kv in sorted(ops.items(),
                                                 key=lambda kv: kv[1])[:6])))


if __name__ == "__main__":
    main()
