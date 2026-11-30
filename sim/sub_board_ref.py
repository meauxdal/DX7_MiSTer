#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Reference run for sim/tb_sub.sv: the sub-CPU board alone (SubBoard from
dx7_board.py) with a stub main CPU that holds BUSY high and answers every
request with ACEPT a fixed time later.

Writes the pin events of a scripted session (keys, panel switches, A/D
moves) for the testbench, and prints the messages the sub-CPU sends as
"us byte0 byte1" lines. tb_sub.sv replays the same events through
rtl/board/dx7_sub.sv and prints the same format; sim/run_subboard.sh
compares the two.

Events, like the model, are applied at instruction boundaries, the first
one at or after their time; so is ACEPT, timed from the start of the
instruction that dropped C0.

Usage: python -I sim/sub_board_ref.py <sub rom> <events out> [ms, 300]
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dx7_board import SubBoard   # noqa: E402

ACK_US = 30
E_BRK, E_MK, E_SW, E_ADC = 0, 1, 2, 3


class StubMain:
    def __init__(self):
        self.ddr2 = 1
        self.p2 = 1          # P20 high: ready
        self.p1_in = 0xFF
        self.p2_in = 0xFF
        self.irq1 = False


def session():
    """(us, type, index, value) pin events."""
    ev = []

    def key(t_ms, note, travel_ms, up_ms):
        i, t, up = note - 36, int(t_ms * 1000), int(up_ms * 1000)
        ev.extend([(t, E_BRK, i, 0), (t + int(travel_ms * 1000), E_MK, i, 1),
                   (up, E_MK, i, 0), (up + 5000, E_BRK, i, 1)])

    def switch(t_ms, n, up_ms):
        ev.extend([(int(t_ms * 1000), E_SW, n, 1),
                   (int(up_ms * 1000), E_SW, n, 0)])

    # The power-up burst of 61 key-offs lasts until about 75 ms; one key
    # pressed during it shows how the ROM handles that, the rest come after.
    key(40, 72, 10, 90)
    key(100, 60, 3, 160)
    key(110, 64, 8, 170)       # overlaps key 60
    key(180, 36, 1, 200)       # lowest C (group 12)
    key(180, 96, 30, 240)      # highest C, slow strike
    key(250, 37, 0.5, 251)     # very fast strike, short note
    key(260, 50, 20, 275)      # released before the make contact closes
    switch(120, 0, 140)        # member button 1 (row 0, B4)
    switch(190, 47, 210)       # FUNCTION (row 5, B5)
    switch(192, 24, 212)       # first B5 row
    # power-up A/D values (SubBoard.ADC_POWER_UP) at t = 0, then moves
    ev += [(0, E_ADC, c, v) for c, v in enumerate(SubBoard.ADC_POWER_UP[:7])]
    ev += [(30000, E_ADC, 0, 0x80), (130000, E_ADC, 5, 0x33),
           (200000, E_ADC, 2, 0xFF), (205000, E_ADC, 1, 0x81),
           (215000, E_ADC, 1, 0x80), (220000, E_ADC, 3, 0x41)]
    return sorted(ev)


def main():
    rom = open(sys.argv[1], "rb").read()
    assert len(rom) == 2048, "sub-CPU ROM must be 2 KB"
    ms = float(sys.argv[3]) if len(sys.argv) > 3 else 300
    ev = session()
    with open(sys.argv[2], "w") as f:
        f.write("%d\n" % ACK_US)
        for e in ev:
            f.write("%d %d %d %d\n" % e)

    main_cpu = StubMain()
    sb = SubBoard(main_cpu, rom)
    cpu = sb.cpu
    end = int(ms * 1000)
    q = list(ev)
    while cpu.cycles < end:
        now = cpu.cycles
        while q and q[0][0] <= now:
            _, typ, i, v = q.pop(0)
            if typ == E_BRK:
                sb.brk[i + 31] = v
            elif typ == E_MK:
                sb.mk[i + 31] = v
            elif typ == E_SW:
                r, b = divmod(i, 8)
                sb.panel[r] = (sb.panel[r] & ~(1 << b)) | (v << b)
            else:
                sb.adc_in[i] = v
        if sb.ff and sb.sent and now >= sb.sent[-1][0] + ACK_US:
            sb.acept()
        sb._events(now)
        cpu.step()
    for t, b0, b1 in sb.messages():
        print("%d %02X %02X" % (t, b0, b1))


if __name__ == "__main__":
    main()
