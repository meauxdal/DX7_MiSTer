#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Generate the three ROMs of the YM21280 OPS as hex files for rtl/sound.

All contents come from Ken Shirriff's die readouts (refs/, "DX7 reverse-
engineering" parts II-IV), not from any emulator:

  ops_logsin.hex  1024 x 14  quarter-wave -log2(sin), Q10.  Part III: for
                  n = 0..1023, w = (n + .5) / 1024 * pi/2, the value is
                  int(-log2(sin(w)) * 1024 + .5002) (the .5002 matches the
                  die in one entry where plain rounding does not).
  ops_exp.hex     1024 x 11  2^frac without its leading 1.  Part II: after
                  the delta adder and the implied leading 1 the ROM gives
                  exactly round(2^(n/1024) * 2048); we store that - 2048.
  ops_alg.hex      192 x 9   algorithm ROM, address alg * 6 + column,
                  column 0 = the step where operator 6 is at the output
                  (Shirriff's leftmost column), 5 = operator 1 at the
                  output.  Bits: [8:6] SEL, [5] A (FREN), [4] C, [3] D
                  (MREN), [2:0] COM.  Part IV note 5, "SEL/ACD/COM".

Usage: python tools/gen_ops_roms.py   (writes rtl/mem/ops_*.hex)
"""
import math
import os

# Part IV, note 5: one row per algorithm 1..32, six "SEL/ACD/COM" entries.
ALG_TABLE = """
1/100/0 1/000/0 1/000/1 0/001/0 1/010/1 5/011/0
1/000/0 1/000/0 1/000/1 5/001/0 1/110/1 0/011/0
1/100/0 1/000/1 0/001/0 1/010/0 1/010/1 5/011/0
1/000/0 1/000/1 0/101/0 1/010/0 1/010/1 5/011/0
1/100/2 0/001/0 1/010/2 0/011/0 1/010/2 5/011/0
1/000/2 0/101/0 1/010/2 0/011/0 1/010/2 5/011/0
1/100/0 0/001/0 2/011/1 0/001/0 1/010/1 5/011/0
1/000/0 5/001/0 2/111/1 0/001/0 1/010/1 0/011/0
1/000/0 0/001/0 2/011/1 5/001/0 1/110/1 0/011/0
0/001/0 2/011/1 5/001/0 1/110/0 1/010/1 0/011/0
0/101/0 2/011/1 0/001/0 1/010/0 1/010/1 5/011/0
0/001/0 0/011/0 2/011/1 5/001/0 1/110/1 0/011/0
0/101/0 0/011/0 2/011/1 0/001/0 1/010/1 5/011/0
0/101/0 2/011/0 1/000/1 0/001/0 1/010/1 5/011/0
0/001/0 2/011/0 1/000/1 5/001/0 1/110/1 0/011/0
1/100/0 0/001/0 1/010/0 0/011/0 2/011/0 5/001/0
1/000/0 0/001/0 1/010/0 5/011/0 2/111/0 0/001/0
1/000/0 1/000/0 5/001/0 0/111/0 2/011/0 0/001/0
1/100/2 4/001/2 0/011/0 1/010/0 1/010/2 5/011/0
0/001/0 2/011/2 5/001/0 1/110/2 4/011/2 0/011/0
1/001/3 3/001/3 5/011/0 1/110/3 4/011/3 0/011/0
1/100/3 4/001/3 4/011/3 0/011/0 1/010/3 5/011/0
1/100/3 4/001/3 0/011/0 1/010/3 0/011/3 5/011/0
1/100/4 4/001/4 4/011/4 0/011/4 0/011/4 5/011/0
1/100/4 4/001/4 0/011/4 0/011/4 0/011/4 5/011/0
0/101/0 2/011/2 0/001/0 1/010/2 0/011/2 5/011/0
0/001/0 2/011/2 5/001/0 1/110/2 0/011/2 0/011/0
5/001/0 1/110/0 1/010/2 0/011/0 1/010/2 0/011/2
1/100/3 0/001/0 1/010/3 0/011/3 0/011/3 5/011/0
5/001/0 1/110/0 1/010/3 0/011/3 0/011/3 0/011/3
1/100/4 0/001/4 0/011/4 0/011/4 0/011/4 5/011/0
0/101/5 0/011/5 0/011/5 0/011/5 0/011/5 5/011/5
"""


def logsin_rom():
    out = []
    for n in range(1024):
        w = (n + 0.5) / 1024 * math.pi / 2
        out.append(int(-math.log2(math.sin(w)) * 1024 + 0.5002))
    return out


def exp_rom():
    return [int(2 ** (n / 1024) * 2048 + 0.5) - 2048 for n in range(1024)]


def alg_rom():
    out = []
    rows = [r.split() for r in ALG_TABLE.strip().splitlines()]
    assert len(rows) == 32 and all(len(r) == 6 for r in rows)
    for row in rows:
        for entry in row:
            sel, acd, com = entry.split("/")
            a, c, d = (int(ch) for ch in acd)
            out.append(int(sel) << 6 | a << 5 | c << 4 | d << 3 | int(com))
    return out


def write_hex(path, values, bits):
    width = (bits + 3) // 4
    assert all(0 <= v < 1 << bits for v in values)
    with open(path, "w", newline="\n") as f:
        for v in values:
            f.write("%0*x\n" % (width, v))


def main():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    mem = os.path.join(root, "rtl", "mem")
    write_hex(os.path.join(mem, "ops_logsin.hex"), logsin_rom(), 14)
    write_hex(os.path.join(mem, "ops_exp.hex"), exp_rom(), 11)
    write_hex(os.path.join(mem, "ops_alg.hex"), alg_rom(), 9)


if __name__ == "__main__":
    main()
