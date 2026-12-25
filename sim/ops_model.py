#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Bit-exact reference model of rtl/sound/dx7_ops.sv (YM21280 OPS).

What comes from the die (Shirriff parts I-VI) or the service manual:
  - 96 slots per sample, slot = step * 16 + voice, step 0 = operator 6 ...
    step 5 = operator 1; one voice's operators are 16 slots apart.
  - Log-sine ROM (14-bit Q10 quarter wave, sign and mirror bits), exp ROM
    (2^frac with a 0..15 shift), frequency exponent >> 5 (22 bits), signal
    exponent >> 13 (14 bits).
  - Algorithm ROM: in step k the column of the operator that has just been
    computed (operator 7 - k, wrapping to operator 1 for k = 0) gives SEL,
    A (load the feedback registers), C/D (M register: C keeps M, D adds the
    input, both = sum, neither = 0) and COM for the operator computed now.
    SEL: 0 none, 1 input, 2 adder output, 3 M register, 4 latest feedback
    value, 5 average of the last two scaled by the feedback level.
  - Control registers: address 0 = mute/test (bit 7), clear/set key sync
    (bits 6/5), select (bits 4-0); address 1 = algorithm (7-3) + feedback
    (2-0), into all 16 entries if select = ?1?0?? else into entry 0..15.
  - Output: 15-bit two's complement, 0-3 bit float shift from the leading
    sign bits (5 equal -> 3, 4 -> 2, 3 -> 1), 12-bit DA + one-hot SF.

Our assumptions (no published source; to check against the TX7):
  - Phase accumulator 22 bits (the test mode's low-bit window is 1024 times
    faster, which fits 22 bits); sine index = phase[21:10] + modulation.
  - Modulation is added at the sine index LSB, so a full-scale operator
    (16383) swings 4 cycles. Output level 99 (TL 15, EC 3840) then gives
    the 2-cycle peak that Dexed's measured levels imply. The TX7's feedback
    and its modulation at levels 80-99 fit within 0.2 octaves; lower levels
    have an open EGS level error (docs/DAC_PLAN.md).
  - Feedback = (F0 + F1) >> (9 - FBL), FBL 0 = none (shifter 0-6 on die).
  - EC = level, 4095 loudest, Q8 log2; COM subtracts round(16*log2(n)) << 4
    and clamps at 0; attenuation = logsin + (4095 - EC) * 4, Q10.
  - Negative half = two's complement of the magnitude.
  - M register 17 bits (wraps); key sync resets a slot's phase when the
    slot's KON strobe is set (the real EGS->OPS signalling is unknown).
  - MiSTer sample = sum of the 16 reconstructed voices >> 2, saturated.

Usage as a test: python sim/ops_model.py stim.txt  -> per-sample lines
Stimulus lines: "W ds data", "P slot f ec", "K slot", "R n" (run n samples).
"""
import os
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
COMLOG = [0, 16, 25, 32, 37, 41, 0, 0]


def read_hex(name):
    with open(os.path.join(ROOT, "rtl", "mem", name)) as f:
        return [int(x, 16) for x in f.read().split()]


def wrap(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def sat(v, bits):
    lim = 1 << (bits - 1)
    return max(-lim, min(lim - 1, v))


class Ops:
    def __init__(self):
        self.logsin = read_hex("ops_logsin.hex")
        self.exp = read_hex("ops_exp.hex")
        self.alg = read_hex("ops_alg.hex")
        self.areg = [0] * 16
        self.ctl = 0
        self.mute = 0
        self.keysync = 0
        self.phase = [0] * 96
        self.m = [0] * 16
        self.f0 = [0] * 16
        self.f1 = [0] * 16
        self.prev = [0] * 16
        self.outbuf = [0] * 16
        self.acc = 0
        self.sample = 0

    def write(self, ds, d):
        if ds == 0:
            self.ctl = d & 0x1F
            self.mute = d >> 7 & 1
            if d & 0x40:
                self.keysync = 0
            elif d & 0x20:
                self.keysync = 1
        elif self.ctl & 0x14 == 0x10:
            self.areg = [d] * 16
        elif not self.ctl & 0x10:
            self.areg[self.ctl & 15] = d

    def dac(self, o):
        top = (o >> 10) & 0x1F
        if self.mute:
            sh = 0
        elif top in (0, 0x1F):
            sh = 3
        elif top >> 1 in (0, 0xF):
            sh = 2
        elif top >> 2 in (0, 7):
            sh = 1
        else:
            sh = 0
        d12 = ((o << sh) & 0x7FFF) >> 3
        return d12, sh, (wrap(d12, 12) << 3) >> sh

    def slot(self, k, v, f, ec, kon):
        s = k * 16 + v
        e = self.alg[(self.areg[v] >> 3) * 6 + (5 if k == 0 else k - 1)]
        sel, a, c, d, com = e >> 6, e >> 5 & 1, e >> 4 & 1, e >> 3 & 1, e & 7
        fbl = self.areg[v] & 7
        inp = self.prev[v]
        sm = wrap((self.m[v] if c else 0) + (inp if d else 0), 17)
        fb = (self.f0[v] + self.f1[v]) >> (9 - fbl) if fbl else 0
        mod = {0: 0, 1: inp, 2: sm, 3: self.m[v], 4: self.f0[v], 5: fb}.get(sel, 0)
        if a:
            self.f1[v] = self.f0[v]
            self.f0[v] = inp
        self.m[v] = sm
        if k == 0:
            o = sat(sm, 15)
            self.outbuf[v] = o
            r = self.dac(o)[2]
            self.acc = r if v == 0 else self.acc + r
            if v == 15:
                self.sample = sat(self.acc >> 2, 16)
        p0 = 0 if self.mute or (kon and self.keysync) else self.phase[s]
        inc = ((2048 + self.exp[f & 1023]) << (f >> 10)) >> 5
        self.phase[s] = 0 if self.mute else (p0 + inc) & 0x3FFFFF
        idx = ((p0 >> 10) + mod) & 0xFFF
        adr = idx & 1023
        if idx & 0x400:
            adr ^= 1023
        lev = max(ec - (COMLOG[com] << 4), 0)
        att = self.logsin[adr] + ((4095 - lev) << 2)
        x = 0 if att > 16383 else 16383 - att
        mag = ((2048 + self.exp[x & 1023]) << (x >> 10)) >> 13
        self.prev[v] = -mag if idx & 0x800 else mag

    def run_sample(self, f, ec, kon):
        for k in range(6):
            for v in range(16):
                s = k * 16 + v
                self.slot(k, v, f[s], ec[s], kon[s])


def run(stim, out):
    ops = Ops()
    f, ec = [0] * 96, [0] * 96
    kon = [0] * 96
    n = 0
    for line in stim:
        w = line.split()
        if not w or w[0].startswith("#"):
            continue
        if w[0] == "W":
            ops.write(int(w[1]), int(w[2], 16))
        elif w[0] == "P":
            s = int(w[1])
            f[s], ec[s] = int(w[2], 16), int(w[3], 16)
        elif w[0] == "K":
            kon[int(w[1])] = 1
        elif w[0] == "R":
            for _ in range(int(w[1])):
                ops.run_sample(f, ec, kon)
                kon = [0] * 96
                out.write("%d %d %s\n" % (n, ops.sample, " ".join(
                    "%d" % o for o in ops.outbuf)))
                n += 1


if __name__ == "__main__":
    with open(sys.argv[1]) as fh:
        run(fh, sys.stdout)
