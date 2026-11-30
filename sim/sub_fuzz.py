#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Random-program differential test for the HD6805 model and RTL.

Each episode loads a fresh random 2 KB ROM (illegal op codes mostly
replaced, plus a sprinkling of CLI and timer register writes so timer
interrupts happen), picks random timer mask options, resets, and runs
sim/hd6805.py with random port pins, /INT and TIMER activity. The episode
ends after ~4000 cycles or at an illegal op code (undocumented, so not
compared). Output is a step trace for sim/tb_hd6805.sv.

Usage: python -I sim/sub_fuzz.py <trace> [cycles] [seed]
"""

import os
import random
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hd6805 import (HD6805, OPS, IllegalOp, trace_rom,  # noqa: E402
                    trace_reset, trace_step)

# CLI, CLR TCR, BCLR6 TCR, STA TDR, LDA TDR, BRSET7 TCR
SNIPPETS = [[0x9A], [0x3F, 0x09], [0x1D, 0x09], [0xB7, 0x08], [0xB6, 0x08],
            [0x0E, 0x09, 0x00]]


def make_rom(rnd):
    legal = sorted(OPS)
    rom = bytearray()
    for _ in range(0x800):
        b = rnd.getrandbits(8)
        if b not in OPS and rnd.random() < 0.97:
            b = rnd.choice(legal)
        rom.append(b)
    for _ in range(40):
        s = rnd.choice(SNIPPETS)
        at = rnd.randrange(0x80, 0x7F8 - len(s))
        rom[at:at + len(s)] = bytes(s)
    return bytes(rom)


def main():
    out = sys.argv[1]
    cycles = int(sys.argv[2]) if len(sys.argv) > 2 else 1000000
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    rnd = random.Random(seed)
    pins = [0xFF, 0xFF, 0x0F]
    cpu = HD6805(make_rom(rnd), lambda n: pins[n])
    cpu.trace = []
    ops = Counter()
    irqs = Counter()
    entry = cpu.interrupt

    def interrupt(vec):
        irqs[{0x7F8: "timer", 0x7FA: "int", 0x7FC: "swi"}[vec]] += 1
        return entry(vec)
    cpu.interrupt = interrupt
    episodes = 0
    with open(out, "w", newline="\n") as f:
        while cpu.cycles < cycles:
            episodes += 1
            cpu.rom = make_rom(rnd)
            cpu.timer_div = rnd.randrange(8)
            cpu.timer_ext = (1, rnd.randrange(2, 9)) if rnd.random() < 0.7 \
                else None
            cpu._tacc = 0
            cpu.reset()
            f.write(trace_rom(cpu.rom))
            f.write(trace_reset(cpu, cpu.cycles))
            start = cpu.cycles
            while cpu.cycles - start < 4000:
                if rnd.random() < 0.05:
                    pins[rnd.randrange(3)] = rnd.getrandbits(8)
                if rnd.random() < 0.02:
                    cpu.int_pin = not cpu.int_pin
                if rnd.random() < 0.2:
                    cpu.timer_pin = not cpu.timer_pin
                try:
                    cpu.step()
                except IllegalOp:
                    cpu.trace.clear()
                    break
                for e in cpu.trace:
                    f.write(trace_step(e))
                    if e[21] >= 0:
                        ops[e[21]] += 1
                cpu.trace.clear()
    print("%d cycles, %d episodes, %d of %d op codes, interrupts %s, "
          "least: %s" % (
              cpu.cycles, episodes, len(ops), len(OPS),
              dict(irqs),
              ' '.join('%02X:%d' % kv for kv in sorted(
                  ops.items(), key=lambda kv: kv[1])[:6])))


if __name__ == "__main__":
    main()
