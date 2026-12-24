# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
"""Bit-exact model of rtl/sound/dx7_dac.sv, and the source of its constants.

  dac_model.py             derive the constants, check the response
  dac_model.py stim        print a stimulus file for tb_dac.sv
  dac_model.py ref FILE    print what the RTL must output for that file

Stimulus: one line per sample, "flt vol v0 .. v15" (vol is the $280A latch,
v is a voice as DA + SF, da * 16 + sf, in hex). Output: one line per slot.
See docs/DAC_PLAN.md for the circuit.
"""
import cmath
import math
import random
import sys

FS = 4713250 / 96             # sample rate
FSLOT = FS * 16               # voice slots
FRAC = 12                     # fraction bits of the filter states
CB = 16                       # fraction bits of the coefficients

# RTL constants. derive() recomputes them from the component values.
A1 = 3463
F1, Q1 = 5939, 63066
F2, Q2 = 8360, 15783
VOL = [0, 1368, 2736, 5199, 9714, 19018, 35436, 65536]
GLIDE = 89


def analog(s):
    """IC54: 3.3K x 3 with 8.2n / 15n / 1n, then 1.2K x 2 with 68n / 1n."""
    r, c1, c2, c3 = 3300., 8.2e-9, 15e-9, 1e-9
    h1 = 1 / cubic(r, c1, c2, c3)(s)
    r, c2, c3 = 1200., 68e-9, 1e-9
    return h1 / (1 + 2 * r * c3 * s + r * r * c2 * c3 * s * s)


def cubic_coefs(r, c1, c2, c3):
    # Node equations with c = out, b = out * (1 + s r c3), solved for in.
    k3 = r ** 3 * c1 * c2 * c3
    k2 = 2 * r * r * c3 * (c1 + c2)
    k1 = r * (c1 + 3 * c3)
    return k3, k2, k1, 1.0


def cubic(*a):
    k3, k2, k1, k0 = cubic_coefs(*a)
    return lambda s: ((k3 * s + k2) * s + k1) * s + k0


def derive():
    """Map each analog pole p to exp(p / FSLOT); DC gain is exactly 1."""
    k3, k2, k1, k0 = cubic_coefs(3300., 8.2e-9, 15e-9, 1e-9)
    f = cubic(3300., 8.2e-9, 15e-9, 1e-9)
    lo, hi = -1e7, 0.
    for _ in range(200):
        mid = (lo + hi) / 2
        if f(mid) > 0:
            hi = mid
        else:
            lo = mid
    p = lo
    # Deflate: k3 s^2 + b s + c
    b = k2 + k3 * p
    c = k1 + b * p
    pair1 = (-b + cmath.sqrt(b * b - 4 * k3 * c)) / (2 * k3)
    r, c2, c3 = 1200., 68e-9, 1e-9
    a, b = r * r * c2 * c3, 2 * r * c3
    pair2 = (-b + cmath.sqrt(b * b - 4 * a)) / (2 * a)

    def svf(pole):
        z = cmath.exp(pole / FSLOT)
        t, d = 2 * z.real, abs(z) ** 2
        f = math.sqrt(1 - t + d)
        return round(f * 65536), round((1 - d) / f * 65536)

    out = [round((1 - math.exp(p / FSLOT)) * 65536), *svf(pair1), *svf(pair2)]
    taps, acc = [0], 0
    for r in (100, 100, 180, 330, 680, 1200, 2200):
        acc += r
        taps.append(acc)
    vol = [round(65536 * t / acc) for t in taps]
    glide = round(65536 * (1 - math.exp(-1 / (FS * 150e3 * 0.1e-6))))
    return out, vol, glide


def rmul(a, c):
    return (a * c + (1 << (CB - 1))) >> CB


class Dac:
    def __init__(self):
        self.hold = [0, 0]
        self.y1 = self.b1 = self.l1 = self.b2 = self.l2 = 0
        self.gain = 0         # Q28
        self.sum = 0
        self.dry = 0

    def filt(self, x):
        """x and the result have FRAC fraction bits."""
        self.y1 += rmul(x - self.y1, A1)
        self.l1 += rmul(self.b1, F1)
        hp = self.y1 - self.l1 - rmul(self.b1, Q1)
        self.b1 += rmul(hp, F1)
        self.l2 += rmul(self.b2, F2)
        hp = self.l1 - self.l2 - rmul(self.b2, Q2)
        self.b2 += rmul(hp, F2)
        return self.l2

    def sample(self, flt, vol, voices):
        """voices: 16 (da, sf) pairs. Returns the 16 slot outputs."""
        out = []
        step = (vol & 1) << 2 | (vol & 2) | (vol >> 2 & 1)
        for v, (da, sf) in enumerate(voices):
            if v == 0:
                self.dry = self.sum
                self.sum = 0
                target = VOL[step] << 12
                d = ((target - self.gain) * GLIDE) >> 16
                self.gain = self.gain + d if d else target
            m = da - 4096 if da & 0x800 else da
            r = (m << 3) >> sf.bit_length() - 1
            self.sum += r
            self.hold[v & 1] = r
            wet = self.filt((self.hold[0] + self.hold[1]) << FRAC)
            src = wet if flt else self.dry << (FRAC - 3)
            y = (src * (self.gain >> 12) + (1 << 22)) >> 23
            out.append(max(-2 ** 21, min(2 ** 21 - 1, y)))
        return out


def encode(x):
    """15-bit voice value to (da, sf), as dx7_ops.sv does."""
    top = (x >> 10) & 31
    sh = 3 if top in (0, 31) else 2 if top >> 1 in (0, 15) else \
        1 if top >> 2 in (0, 7) else 0
    return ((x << sh) >> 3) & 0xFFF, 1 << sh


def digital(freq):
    """Response of the rounded coefficients."""
    z1 = cmath.exp(-2j * math.pi * freq / FSLOT)
    h = (A1 / 65536) / (1 - (1 - A1 / 65536) * z1)
    for f, q in ((F1, Q1), (F2, Q2)):
        f, q = f / 65536, q / 65536
        h *= f * f * z1 / (1 - (2 - f * q - f * f) * z1 + (1 - f * q) * z1 * z1)
    return h


def check():
    coefs, vol, glide = derive()
    print("derived", coefs, vol, glide)
    if (coefs, vol, glide) != ([A1, F1, Q1, F2, Q2], VOL, GLIDE):
        sys.exit("constants differ from the component values")
    db = lambda x: 20 * math.log10(abs(x))
    worst = 0
    for f in (100, 1000, 5000, 10000, 14000, 15000, 16000, 17000, 20000,
              24548, 34096, 49096):
        a, d = db(analog(2j * math.pi * f)), db(digital(f))
        if f <= 20000:
            worst = max(worst, abs(a - d))
        print(f"{f:6d} Hz  circuit {a:8.2f} dB  filter {d:8.2f} dB")
    # Largest value any input within +-32768 can put in each state
    dac, peak = Dac(), [0] * 5
    x = 1 << 26
    for _ in range(20000):
        dac.filt(x)
        x = 0
        for i, s in enumerate((dac.y1, dac.b1, dac.l1, dac.b2, dac.l2)):
            peak[i] += abs(s) / (1 << 26)
    print("state gain bounds", [round(p, 2) for p in peak], "(headroom 8)")
    if max(peak) * 1.5 > 8 or worst > 0.05:
        sys.exit(f"filter check failed, worst error {worst:.3f} dB")
    # Same pass-band level through both paths; silence settles to zero
    lev = []
    for flt in (0, 1):
        dac, acc = Dac(), 0
        dac.gain = 65536 << 12
        for n in range(3000):
            x = round(9000 * math.sin(2 * math.pi * 1000 * n / FS))
            o = dac.sample(flt, 7, [encode(x)] * 16)
            if n >= 1000:
                acc += sum(v * v for v in o)
        lev.append(math.sqrt(acc / 32000))
        for n in range(400):
            o = dac.sample(flt, 7, [(0, 8)] * 16)
        if any(o):
            sys.exit(f"path {flt} does not settle to zero: {o}")
    print(f"1 kHz level, filter on against off: {db(lev[1] / lev[0]):+.3f} dB")
    if abs(db(lev[1] / lev[0])) > 0.1:
        sys.exit("path levels differ")
    print("dac_model: response, headroom, levels and silence OK")


def stim():
    rnd = random.Random(7)
    for n in range(3000):
        flt = 0 if 900 <= n < 1100 or 2500 <= n < 2600 else 1
        vol = 7 if n < 1400 else rnd.randrange(8) if n % 100 == 0 else None
        vol = stim.vol = stim.vol if vol is None else vol
        if n < 700:
            v = [round(16383 * math.sin(n * (i + 1) * 0.021))
                 for i in range(16)]
        elif n < 1300:
            v = [rnd.choice((-16384, 16383))] * 16
        elif n < 1400:
            v = [0] * 16
        else:
            m = 1 << rnd.randrange(5, 15)
            v = [rnd.randrange(-m, m) for _ in range(16)]
        print(flt, vol, *("%04x" % (d << 4 | s) for d, s in map(encode, v)))


stim.vol = 7


def ref(fn):
    dac = Dac()
    for line in open(fn):
        w = line.split()
        vs = [(int(x, 16) >> 4, int(x, 16) & 15) for x in w[2:]]
        print(*dac.sample(int(w[0]), int(w[1]), vs), sep="\n")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        check()
    elif sys.argv[1] == "stim":
        stim()
    else:
        ref(sys.argv[2])
