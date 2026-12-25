#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Bit-exact reference for the envelope part of rtl/sound/dx7_egs.sv.

Usage:
  python sim/egs_model.py gen > stim.txt   deterministic test stimulus
  python sim/egs_model.py run stim.txt     one line per sample:
                                           n ec0..ec95 f0..f95

Stimulus lines: "W aa dd" (EGS register write, hex), "R n" (run n
samples). Writes land between samples, as in sim/tb_egs.sv.

Sources for the envelope (no datasheet exists):
  - Register formats from the v1.8 firmware: rates are 0-99 * 164 >> 8
    (0-63); EG levels are TABLE_LOG[L] >> 1, attenuation 0-63; total
    level per slot is 2 * (TABLE_LOG[OL] +- keyboard scaling) + velocity,
    attenuation in 16ths of a Q8 octave, clamped >= 4, $FF = operator off.
  - Envelope shape from Raph Levien's measurements (Dexed msfa env.cc, and
    Dx7Envelope.wiki in Google's music-synthesizer-for-android):
    level is Q8 log2 gain; target = (L << 6) + outlevel - 4256 there,
    which in firmware units is 4080 - 64 * Leg - 16 * TL, floor 16: output
    level 99 without velocity is 3840 there and TL 15 here. 4080 - 16 * TL
    is the inverted register, so $FF comes out as silence. The TX7's slow
    decay, modulation and feedback agree (docs/DAC_PLAN.md);
    rate q steps by (4 + q % 4) << (q / 4 + 2) in Q24 per sample. Dexed
    applies that at 44.1 kHz, but his measured 0.2819 dB/s at q = 0 needs
    our 49096 Hz, and the TX7 agrees (1.695 dB/s at q = 10, here 1.691).
    Rising stages first jump to 1716 and move by (16 - level / 256) steps:
    the wiki's 2 + (3840 - level) / 256, where Dexed has 17. With 16 the
    TX7's STRINGS 1 attacks fit within 1% on average, with 17 they are 19%
    too short. Stages whose target equals the current level hold.
  - Dexed's hold times (statics[], measured on two TF1s) equal the time
    to travel 480 Q8 units at the stage rate for all 77 measured rates
    (mean 479.4, spread 451-527), so the hold is a 480-unit count.
    An attack to L1 = 0 always holds, for 1/20 of that (Dexed's rule).
  - Rate scaling: Dexed adds (RS * x) >> 3, x = clamp(note / 3 - 7, 0,
    31). The firmware's voice pitch gives x = pitch[13:8] - 15 exactly
    for the notes checked (57, 60, 69, 81, 96), so the EGS can use it.
  - Ours: 18 fraction bits, so every step is exact.

Detune ($30-$35, sign-magnitude 0-7, bit 3 = minus, per the firmware's
TABLE_DETUNE_VALUE): Dexed's curve "from my DX7" adds 0.0209 / 7 *
exp(-0.396 * L) * L octaves per step in ratio mode, L = log2 of the key's
frequency, and 13457 / 2^24 octaves per step in fixed mode. Here it is a
64-entry table by key group (voice pitch [13:8], centre of the group,
A4 = pitch 8128), in 16ths of an F unit, rounded once per slot. Dexed
ignores negative fixed-mode detune; we apply both signs.

Amp mod ($F0): the firmware writes TABLE_AMP_MOD[255 - x], which is
exactly -32 * log2(1 - x / 256) for its linear depth x. So the register is
already an attenuation in 32nds of an octave, 8 Q8 units each. AMS ($E0-
$E5 bits 4-3) scales it by Dexed's 0, 66, 109, 256 / 256 (our guess at
how). It lowers EC only, not the envelope state.
"""
import random
import sys

TOP, FLOOR, JUMP = 4080, 16, 1716
HOLD, HOLD_ATK = 480 << 18, 24 << 18
M27 = (1 << 27) - 1
RATIO_BIAS, FIXED_BIAS = 960, 1024  # see the F comment in dx7_egs.sv
AMS_SCALE = (0, 66, 109, 256)
DETUNE_FIXED = 13


def _detune_table():
    import math
    t = []
    for kg in range(64):
        lf = math.log2(440) + (kg * 256 + 128 - 8128) / 1024
        d = 0.0209 / 7 * math.exp(-0.396 * lf) * lf if lf > 0 else 0
        t.append(max(0, round(d * 1024 * 16)))
    return t


DETUNE = _detune_table()


def target(lev, tl):
    t = TOP - lev * 64 - tl * 16
    return FLOOR if t < FLOOR else t


def inc(q):
    return (4 + (q & 3)) << ((q >> 2) + 4)


class Egs:
    def __init__(self):
        self.voice_pitch = [0] * 16
        self.voice_high = [0] * 16
        self.eg_rate = [0] * 24
        self.eg_level = [63] * 24
        self.total_level = [0xFF] * 96
        self.rate_scale = [0] * 6
        self.ams = [0] * 6
        self.detune = [0] * 6
        self.amp_mod = 0
        self.op_pitch = [0] * 6
        self.op_high = [0] * 6
        self.fixed = [False] * 6
        self.mod_high = 0
        self.pitch_mod = 0
        self.f = [0] * 96
        self.gate = [False] * 16
        self.on_req = [False] * 96
        self.off_req = [False] * 96
        self.level = [0] * 96
        self.stage = [4] * 96
        self.hold = [False] * 96
        self.cnt = [0] * 96
        self.ec = [0] * 96

    def write(self, a, d):
        if a < 0x20:
            if a & 1 == 0:
                self.voice_high[a >> 1] = d
            else:
                self.voice_pitch[a >> 1] = (self.voice_high[a >> 1] << 6) | (d >> 2)
        elif a < 0x2C:
            k = (a >> 1) & 7
            if a & 1 == 0:
                self.op_high[k] = d
            else:
                self.op_pitch[k] = (self.op_high[k] << 6) | (d >> 2)
                self.fixed[k] = bool(d & 1)
        elif 0x30 <= a < 0x36:
            self.detune[a & 7] = d & 15
        elif 0x40 <= a < 0x58:
            self.eg_rate[a & 0x1F] = d & 63
        elif 0x60 <= a < 0x78:
            self.eg_level[a & 0x1F] = d & 63
        elif 0x80 <= a < 0xE0:
            self.total_level[a & 0x7F] = d
        elif 0xE0 <= a < 0xE6:
            self.rate_scale[a & 7] = d & 7
            self.ams[a & 7] = (d >> 3) & 3
        elif a == 0xF0:
            self.amp_mod = d
        elif a == 0xF1 and d & 3:
            v = (d >> 2) & 15
            on = bool(d & 1) and not d & 2
            self.gate[v] = on
            for k in range(6):
                self.on_req[k * 16 + v] = on
                self.off_req[k * 16 + v] = bool(d & 2)
        elif a == 0xF2:
            self.mod_high = d
        elif a == 0xF3:
            pm = (self.mod_high << 8) | d
            self.pitch_mod = (pm - 65536 if pm & 32768 else pm) >> 4

    def freq(self, s):
        v, op = s & 15, s >> 4
        step = DETUNE_FIXED if self.fixed[op] else DETUNE[self.voice_pitch[v] >> 8]
        mag = ((self.detune[op] & 7) * step + 8) >> 4
        det = -mag if self.detune[op] & 8 else mag
        if self.fixed[op]:
            lp = self.op_pitch[op] - FIXED_BIAS
        else:
            lp = (self.voice_pitch[v] + self.op_pitch[op] + self.pitch_mod
                  - RATIO_BIAS)
        lp += det
        return 0 if lp < 0 else min(lp, 15359)

    def slot(self, s):
        v, op = s & 15, s >> 4
        stage, entry = self.stage[s], False
        if self.on_req[s]:
            stage, entry = 0, True
        elif self.off_req[s]:
            stage, entry = 3, True
        self.on_req[s] = self.off_req[s] = False
        active = (stage < 3 or (stage == 3 and not self.gate[v]))
        i0 = op * 4 + (stage & 3)
        lcur = self.eg_level[i0]
        lnext = self.eg_level[i0 if stage & 3 == 3 else i0 + 1]
        kx = min(31, max(0, (self.voice_pitch[v] >> 8) - 15))
        q = min(63, self.eg_rate[i0] + ((self.rate_scale[op] * kx) >> 3))
        tl = self.total_level[s]
        tcur, tnext = target(lcur, tl) << 18, target(lnext, tl) << 18
        atk0 = stage == 0 and lcur == 63
        hold_len = HOLD_ATK if atk0 else HOLD
        level = self.level[s]
        if entry:
            hold, cnt = atk0 or tcur == level, 0
        else:
            hold, cnt = self.hold[s], self.cnt[s]
        active = active and stage != 4
        i = inc(q)
        nlevel, adv = level, False
        if active:
            if hold:
                adv = cnt + i >= hold_len
            elif level < tcur:
                lj = max(level, JUMP << 18)
                up = lj + (16 - (lj >> 26)) * i
                if up >= tcur:
                    nlevel, adv = tcur, True
                else:
                    nlevel = up
            else:
                dn = level - i
                if dn <= tcur:
                    nlevel, adv = tcur, True
                else:
                    nlevel = dn
        if adv:
            self.stage[s] = stage + 1
            self.hold[s] = stage != 3 and tnext == nlevel
            self.cnt[s] = 0
        else:
            self.stage[s] = stage
            self.hold[s] = hold
            self.cnt[s] = ((cnt + i) & M27) if active and hold else cnt
        self.level[s] = nlevel
        am = (self.amp_mod * AMS_SCALE[self.ams[op]]) >> 5
        self.ec[s] = 0 if tl == 0xFF else max(0, (nlevel >> 18) - am)
        self.f[s] = self.freq(s)

    def sample(self):
        for s in range(96):
            self.slot(s)
        return self.ec + self.f


def run(path):
    e, n, out = Egs(), 0, []
    for line in open(path):
        w = line.split()
        if not w or w[0].startswith("#"):
            continue
        if w[0] == "W":
            e.write(int(w[1], 16), int(w[2], 16))
        elif w[0] == "R":
            for _ in range(int(w[1])):
                out.append("%d %s" % (n, " ".join(map(str, e.sample()))))
                n += 1
    sys.stdout.write("\n".join(out) + "\n")


def gen():
    rnd = random.Random(21)
    out = []

    def w(a, d):
        out.append("W %02x %02x" % (a, d))

    def key(v, on):
        w(0xF1, v << 2 | (1 if on else 2))

    # voice pitches spread over the keyboard and past both scaling ends
    for v in range(16):
        p = ((8 + v * 26 // 10) << 8) + rnd.randint(0, 255)
        w(v * 2, p >> 6)
        w(v * 2 + 1, (p & 63) << 2)

    def patch(fast):
        for op in range(6):
            lo = 36 if fast else 20
            for st in range(4):
                w(0x40 + op * 4 + st, rnd.randint(lo, 63))
            lv = [rnd.randint(0, 63) for _ in range(4)]
            if op == 1:
                lv[1] = lv[0]          # hold between L1 and L2
            if op == 2:
                lv[0] = 63             # attack to L1 = 0
            if op == 3:
                lv = [0, 0, 0, 63]     # organ: full while held
            for st in range(4):
                w(0x60 + op * 4 + st, lv[st])
            w(0xE0 + op, rnd.randint(0, 7) | rnd.randint(0, 3) << 3)
            w(0x30 + op, rnd.randint(0, 15))
            p = rnd.randint(0, 0x3FFF)
            w(0x20 + op * 2, p >> 6)
            w(0x21 + op * 2, (p & 63) << 2 | (1 if op == 4 else 0))
        for s in range(96):
            tl = rnd.choice([4, 4, 20, rnd.randint(4, 120), rnd.randint(4, 255)])
            if s == 40:
                tl = 0xFF
            w(0x80 + s, tl)

    def tremolo(n, depth):
        # amp mod and pitch mod as the firmware's LFO would move them
        for i in range(n // 50):
            w(0xF0, rnd.randint(0, depth))
            pm = rnd.randint(-4800, 4800) & 0xFFFF
            w(0xF2, pm >> 8)
            w(0xF3, pm & 255)
            out.append("R 50")

    # 1. a fast patch: all voices on, staggered, then off
    patch(True)
    for v in range(16):
        key(v, True)
        out.append("R 40")
    tremolo(2500, 255)
    for v in range(0, 16, 2):
        key(v, False)
    out.append("R 2000")
    for v in range(1, 16, 2):
        key(v, False)
    out.append("R 3000")

    # 2. retrigger while sounding, off and on between two samples, the
    #    firmware's reset sequence (off, on, off) and key on during release
    for v in range(8):
        key(v, True)
    out.append("R 600")
    for v in range(4):
        key(v, False)
        key(v, True)
    key(5, False)
    out.append("R 10")
    key(5, True)
    key(6, False)
    key(6, True)
    key(6, False)
    out.append("R 1500")

    # 3. a slower patch and level changes while notes sound
    patch(False)
    for v in range(8, 16):
        key(v, True)
    tremolo(3000, 80)
    w(0xF0, 0)
    for s in range(0, 96, 5):
        w(0x80 + s, rnd.randint(4, 200))
    for i in range(0, 24, 3):
        w(0x60 + i, rnd.randint(0, 63))
    out.append("R 2000")
    for v in range(16):
        key(v, False)
    out.append("R 4000")
    print("\n".join(out))


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "gen":
        gen()
    elif len(sys.argv) >= 3 and sys.argv[1] == "run":
        run(sys.argv[2])
    else:
        sys.exit(__doc__)
