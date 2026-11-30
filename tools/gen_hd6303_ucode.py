#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Generate the HD6303 bus-cycle microcode ROM (rtl/cpu/hd6303_ucode.hex).

Every entry describes one E cycle: which address goes on the bus, read or
write, what is written, where read data goes, stack pointer adjustment,
whether the instruction's ALU operation completes on this cycle, and
whether this cycle ends the instruction. The sequences transcribe Table
3-3-1 "Cycle by Cycle Operation" of the HD6301V1/HD6303R User's Manual
(Hitachi HD6301/HD6303 Series Handbook, 1989, pp. 176-181); sim/hd6303.py
follows the same table.

ROM index = page << 12 | opcode << 4 | step  (page 1 holds the special
sequences: interrupt entry, vector fetch, wake from sleep).

Usage: python tools/gen_hd6303_ucode.py
"""

import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "rtl", "cpu", "hd6303_ucode.hex")

# Address select
(A_OPC1, A_OPC2, A_OPC3, A_EA, A_EA1, A_SP, A_SP1, A_FFFF, A_VEC, A_VEC1,
 A_OPC) = range(11)
# Write data select
(W_NONE, W_ACC, W_A, W_B, W_XH, W_XL, W_SPH, W_SPL, W_RETH, W_RETL, W_CC,
 W_RES, W_ZERO) = range(13)
# Read data destination
(L_NONE, L_EAH, L_EAL, L_EADIR, L_EAIDX, L_IMM, L_DATH, L_NOP, L_POPCC,
 L_POPA, L_POPB, L_POPXH, L_POPXL, L_OFF, L_OFFB) = range(15)
# Stack pointer: post-decrement (push) / increment (pull from SP+1)
SP_NONE, SP_DEC, SP_INC = range(3)
# Special state entered after this cycle
SPEC_NONE, SPEC_WAI, SPEC_SLP = range(3)

# Page 1 sequence numbers
P1_INT, P1_VECTOR, P1_SLPINT, P1_SLPWAKE = range(4)


def c(asel, rw=1, wsel=W_NONE, ld=L_NONE, sp=SP_NONE, ex=0, last=0,
      early=0, spec=SPEC_NONE):
    return dict(asel=asel, rw=rw, wsel=wsel, ld=ld, sp=sp, ex=ex,
                last=last, early=early, spec=spec)


def rd(asel, **k):
    return c(asel, 1, **k)


def wr(asel, wsel, **k):
    return c(asel, 0, wsel, **k)


def fetch(asel, **k):
    return c(asel, 1, last=1, **k)


def dummy(**k):
    return c(A_FFFF, 1, **k)


def push(wsel, **k):
    return wr(A_SP, wsel, sp=SP_DEC, **k)


def pull(ld, **k):
    return rd(A_SP1, ld=ld, sp=SP_INC, **k)


PUSH_ALL = [push(W_RETL), push(W_RETH), push(W_XL), push(W_XH), push(W_A),
            push(W_B), push(W_CC)]
VECTOR = [rd(A_VEC, ld=L_EAH), rd(A_VEC1, ld=L_EAL), fetch(A_EA)]

RMW_OPS = {0x0, 0x3, 0x4, 0x6, 0x7, 0x8, 0x9, 0xA, 0xC}   # + TST D, CLR F
ACC_OPS = RMW_OPS | {0xD, 0xF}


def opcode(op):
    """Return (length, [cycles]) for an opcode, or None if undefined."""
    hi, lo = op >> 4, op & 0xF
    one = (1, [fetch(A_OPC1, ex=1)])

    if op < 0x20:
        if op in (0x01, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B,
                  0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x16, 0x17, 0x1B):
            return one
        if op in (0x18, 0x19):                       # XGDX DAA
            return 1, [rd(A_OPC1, ld=L_NOP), dummy(ex=1, last=1, early=1)]
        if op == 0x1A:                               # SLP
            return 1, [rd(A_OPC1), dummy(spec=SPEC_SLP)]
        return None
    if hi == 0x2:                                    # branches
        return 2, [rd(A_OPC1, ld=L_OFF), dummy(), fetch(A_EA)]
    if hi == 0x3:
        if op in (0x30, 0x31, 0x34, 0x35, 0x3A):
            return one
        if op in (0x32, 0x33):
            ld = L_POPA if op == 0x32 else L_POPB
            return 1, [rd(A_OPC1, ld=L_NOP), dummy(),
                       pull(ld, last=1, early=1)]
        if op in (0x36, 0x37):
            return 1, [rd(A_OPC1), dummy(),
                       push(W_A if op == 0x36 else W_B), fetch(A_OPC1)]
        if op == 0x38:                               # PULX
            return 1, [rd(A_OPC1, ld=L_NOP), dummy(), pull(L_POPXH),
                       pull(L_POPXL, last=1, early=1)]
        if op == 0x39:                               # RTS
            return 1, [rd(A_OPC1), dummy(), pull(L_EAH), pull(L_EAL),
                       fetch(A_EA)]
        if op == 0x3B:                               # RTI
            return 1, [rd(A_OPC1), dummy(), pull(L_POPCC), pull(L_POPB),
                       pull(L_POPA), pull(L_POPXH), pull(L_POPXL),
                       pull(L_EAH), pull(L_EAL), fetch(A_EA)]
        if op == 0x3C:                               # PSHX
            return 1, [rd(A_OPC1), dummy(), push(W_XL), push(W_XH),
                       fetch(A_OPC1)]
        if op == 0x3D:                               # MUL
            return 1, ([rd(A_OPC1, ld=L_NOP)] + [dummy()] * 5 +
                       [dummy(ex=1, last=1, early=1)])
        if op == 0x3E:                               # WAI
            seq = [rd(A_OPC1), dummy()] + [dict(p) for p in PUSH_ALL]
            seq[-1]['spec'] = SPEC_WAI
            return 1, seq
        if op == 0x3F:                               # SWI
            return 1, [rd(A_OPC1), dummy()] + PUSH_ALL + VECTOR
        return None
    if hi in (0x4, 0x5):
        return one if lo in ACC_OPS else None
    if hi in (0x6, 0x7):
        idx = hi == 0x6
        if lo in (0x1, 0x2, 0x5, 0xB):               # AIM OIM EIM TIM
            if idx:
                addr = [rd(A_OPC1, ld=L_IMM), rd(A_OPC2, ld=L_EAIDX), dummy()]
            else:
                addr = [rd(A_OPC1, ld=L_IMM), rd(A_OPC2, ld=L_EADIR)]
            if lo == 0xB:
                return 3, addr + [rd(A_EA, ex=1), fetch(A_OPC3)]
            return 3, addr + [rd(A_EA, ex=1), dummy(), wr(A_EA, W_RES),
                              fetch(A_OPC3)]
        if idx:
            n, addr = 2, [rd(A_OPC1, ld=L_EAIDX), dummy()]
        else:
            n, addr = 3, [rd(A_OPC1, ld=L_EAH), rd(A_OPC2, ld=L_EAL)]
        nxt = A_OPC2 if n == 2 else A_OPC3
        if lo == 0xE:                                # JMP
            return n, addr + [fetch(A_EA)]
        if lo == 0xD:                                # TST
            return n, addr + [rd(A_EA, ex=1), fetch(nxt)]
        if lo == 0xF:                                # CLR
            return n, addr + [rd(A_EA, ex=1), wr(A_EA, W_ZERO), fetch(nxt)]
        if lo in RMW_OPS:
            return n, addr + [rd(A_EA, ex=1), dummy(), wr(A_EA, W_RES),
                              fetch(nxt)]
        return None

    # 0x80-0xFF
    accb = hi >= 0xC
    mode = hi & 0x3
    n = 3 if mode == 3 else 2
    nxt = A_OPC3 if n == 3 else A_OPC2
    if mode == 1:
        addr = [rd(A_OPC1, ld=L_EADIR)]
    elif mode == 2:
        addr = [rd(A_OPC1, ld=L_EAIDX), dummy()]
    else:
        addr = [rd(A_OPC1, ld=L_EAH), rd(A_OPC2, ld=L_EAL)]

    wide = lo in (0x3, 0xC, 0xE)                     # SUBD/ADDD CPX/LDD LDS/LDX
    if wide:
        if mode == 0:
            return 3, [rd(A_OPC1, ld=L_DATH), rd(A_OPC2, ex=1),
                       fetch(A_OPC3)]
        return n, addr + [rd(A_EA, ld=L_DATH), rd(A_EA1, ex=1), fetch(nxt)]
    if lo == 0x7:                                    # STA
        if mode == 0:
            return None
        return n, addr + [wr(A_EA, W_ACC, ex=1), fetch(nxt)]
    if lo == 0xF:                                    # STS / STX
        if mode == 0:
            return None
        hiw, low = (W_XH, W_XL) if accb else (W_SPH, W_SPL)
        return n, addr + [wr(A_EA, hiw, ex=1), wr(A_EA1, low), fetch(nxt)]
    if lo == 0xD:
        if accb:                                     # STD
            if mode == 0:
                return None
            return n, addr + [wr(A_EA, W_A, ex=1), wr(A_EA1, W_B),
                              fetch(nxt)]
        if mode == 0:                                # BSR
            return 2, [rd(A_OPC1, ld=L_OFFB), dummy(), push(W_RETL),
                       push(W_RETH), fetch(A_EA)]
        if mode == 1:                                # JSR dir
            return 2, [rd(A_OPC1, ld=L_EADIR), dummy(), push(W_RETL),
                       push(W_RETH), fetch(A_EA)]
        if mode == 2:
            return 2, addr + [push(W_RETL), push(W_RETH), fetch(A_EA)]
        return 3, addr + [dummy(), push(W_RETL), push(W_RETH), fetch(A_EA)]
    # 8-bit operand
    if mode == 0:
        return 2, [rd(A_OPC1, ex=1), fetch(A_OPC2)]
    return n, addr + [rd(A_EA, ex=1), fetch(nxt)]


def trap():
    # Undefined op code: interrupt sequence through $FFEE, stacking the
    # address of the undefined op code (length 0).
    return 0, [rd(A_OPC1), dummy()] + PUSH_ALL + VECTOR


def page1(n):
    if n == P1_INT:
        return 0, [rd(A_OPC), dummy()] + PUSH_ALL + VECTOR
    if n == P1_VECTOR:
        return 0, VECTOR
    if n == P1_SLPINT:
        return 0, [dummy(), rd(A_OPC), dummy()] + PUSH_ALL + VECTOR
    if n == P1_SLPWAKE:
        return 0, [dummy(), fetch(A_OPC)]
    return None


def pack(cy, length):
    w = cy['asel']
    w |= cy['rw'] << 4
    w |= cy['wsel'] << 5
    w |= cy['ld'] << 9
    w |= cy['sp'] << 13
    w |= cy['ex'] << 15
    w |= cy['last'] << 16
    w |= cy['early'] << 17
    w |= cy['spec'] << 18
    w |= length << 20
    w |= 1 << 22                    # valid
    return w


def check(seq, what):
    assert 1 <= len(seq) <= 16, (what, len(seq))
    ends = [i for i, cy in enumerate(seq) if cy['last'] or cy['spec']]
    assert ends == [len(seq) - 1], (what, ends)


def main():
    words = [0] * (2 << 12)
    defined = 0
    for op in range(256):
        r = opcode(op)
        if r is None:
            r = trap()
        else:
            defined += 1
        length, seq = r
        check(seq, hex(op))
        for st, cy in enumerate(seq):
            words[(op << 4) | st] = pack(cy, length)
    for n in range(4):
        length, seq = page1(n)
        check(seq, "page1 %d" % n)
        for st, cy in enumerate(seq):
            words[(1 << 12) | (n << 4) | st] = pack(cy, length)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", newline="\n") as f:
        for w in words:
            f.write("%06X\n" % w)
    print("%s: %d defined op codes, %d words" % (OUT, defined, len(words)))


if __name__ == "__main__":
    main()
