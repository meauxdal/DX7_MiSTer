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
    level is Q8 log2 gain, 12 bits. Dexed's target is (L << 6) + outlevel
    - 4256, where output level 99 without velocity is TL 15 here. That
    makes 4080 - 64 * Leg - 16 * TL, which the TX7 confirms: $FF is silence.
    Rate q averages (4 + q % 4) << (q / 4) steps in 16384 samples, or
    0.2819 dB/s at q = 0. The TX7 gives this for 29 rates within 0.2%.
  - The rest is from the TX7 (docs/DAC_PLAN.md). Below q = 48 there is a
    step of 1 on some of the samples, from there on a step of 1 or 2 <<
    (q / 4 - 12) on every sample. Falling levels lose the step; rising ones
    gain (~level * step) / 256 + 1, or ~level / 8 + 1 below 1536.
  - A stage rises if it finds the level below its target and falls
    otherwise. Rising ends at or above the target, falling below it, without
    clamping. So with equal levels each stage steps across the target once.
    After stage 1, a rise that starts within 32 of the target uses a step
    of 8 at most. That limit is not a rule we have seen, only the best fit
    to 138 levels (mean error 0.32 dB, 0.46 without it); the exact order of
    events in the chip is not known.
  - A target of silence counts as 1. A stage that rises from 0 to it ends
    at 512, still inaudible, and the next silent stage has to fall from
    there. The old rate first runs on for RUN_ON samples, which leaves
    464 to 488 units after a fast stage: Dexed's measured hold of 480 and
    the TX7's 1210-1269 ms at q = 20. Only rises to silence do this; after
    audible ones it makes the levels worse. The count is a fit: 2 samples
    match about as well.
  - A release ends below RELEASED, so the voice rests a few units above
    silence: 15 after slow rates, mostly 6 or 14 after fast ones.
  - In the first sample after a key-on the level falls by one step of the
    old rate, whatever the new stage wants. A key-off takes effect one
    sample later than a key-on.
  - A silent first stage at level 0 ends at once if no step is due.
  Together these decide whether a voice reset leaves 0 or 512, and so
  whether a silent first stage is skipped, waits or swallows the note. They
  were found by a search over the TX7 recordings, not seen in the chip.
  - Rate scaling adds RS * (voice pitch - 3968) / 2048 to the rate, rounded
    down. That gives all 20 rates measured on the TX7; Dexed's whole steps
    of 3 keys are one rate too low for some notes. Not checked above note
    108.

Detune ($30-$35, sign-magnitude 0-7, bit 3 = minus, per the firmware's
TABLE_DETUNE_VALUE) shifts F by detune * (12056 - voice pitch) / 4096, rounded
down: 1/16 less per step for every quarter octave. This gives the TX7's
detune at 8 notes and at all 7 steps; 12042 to 12070 fit equally well. The
one fixed frequency measured fits it too, at the pitch of its key.

Amp mod ($F0): the firmware writes TABLE_AMP_MOD[255 - x], which is
exactly -32 * log2(1 - x / 256) for its linear depth x. So the register is
already an attenuation in 32nds of an octave, 8 Q8 units each. AMS ($E0-
$E5 bits 4-3) scales it by 0, 1/4, 1/2 and 1, as measured on the TX7. It
lowers EC only, not the envelope state.
"""
import random
import sys

TOP, QUIET = 4080, 1536
SILENT, RUN_ON = 1, 3    # lowest target; samples after a rise to it
RELEASED = 16            # a release ends below this
TICKS = (0xAA, 0xEA, 0xEE, 0xFE)    # samples with a step, by q % 4
RATIO_BIAS, FIXED_BIAS = 960, 1024  # see the F comment in dx7_egs.sv
AMS_SCALE = (0, 64, 128, 256)
RATE_BASE, DETUNE_TOP = 3968, 12056    # voice pitches


def target(lev, tl):
    return max(SILENT, TOP - lev * 64 - tl * 16)


def inc(q, n):
    """Step of rate q in sample n."""
    r, sh = TICKS[q & 3], q >> 2
    if sh >= 12:
        # 1 1 1 1, 1 1 1 2, 1 2 1 2, 1 2 2 2
        return (1 + (((0, 8, 10, 14)[q & 3]) >> (n & 3) & 1)) << (sh - 12)
    k = 11 - sh
    return 0 if n & ((1 << k) - 1) else r >> (n >> k & 7) & 1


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
        self.run_on = [0] * 96      # samples left at the old rate
        self.off_due = [False] * 96     # release starts next sample
        self.n = 0                  # sample counter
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
            # A second off must not restart release or cancel a pending off.
            if not on and not self.gate[v]:
                return
            self.gate[v] = on
            for k in range(6):
                # A key-on that no sample has seen yet still counts
                self.on_req[k * 16 + v] |= on
                self.off_req[k * 16 + v] = not on
        elif a == 0xF2:
            self.mod_high = d
        elif a == 0xF3:
            pm = (self.mod_high << 8) | d
            self.pitch_mod = (pm - 65536 if pm & 32768 else pm) >> 4

    def freq(self, s):
        v, op = s & 15, s >> 4
        mag = ((self.detune[op] & 7) *
               max(0, DETUNE_TOP - self.voice_pitch[v])) >> 12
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
        start = self.on_req[s]
        stage = old = self.stage[s]
        if start:
            stage = 0
        elif self.off_due[s]:
            stage = 3
        if start or self.off_due[s]:
            self.run_on[s] = 0
        self.off_due[s] = self.off_req[s]
        self.on_req[s] = self.off_req[s] = False
        active = stage < 3 or (stage == 3 and not self.gate[v]
                               and not self.off_due[s])
        i0 = op * 4 + (stage & 3)
        ir = op * 4 + min(old, 3) if start else i0
        kx = max(0, self.voice_pitch[v] - RATE_BASE)
        q = min(63, self.eg_rate[ir] + ((self.rate_scale[op] * kx) >> 11))
        tl = self.total_level[s]
        tcur = target(self.eg_level[i0], tl)
        if stage == 3:
            tcur = max(RELEASED, tcur)
        level = self.level[s]
        i = inc(q, self.n)
        if start:
            level = max(0, level - i)
        elif active and self.run_on[s]:
            level = max(0, level - i)
            self.run_on[s] -= 1
            stage += not self.run_on[s]
        elif active and i:
            if level < tcur:
                if stage and tcur - level < 32:
                    i = min(i, 8)
                level += ((~level & 4095) >> 3 if level < QUIET else
                          (~level & 4095) * i >> 8) + 1
                if level >= tcur and tcur == SILENT:
                    self.run_on[s] = RUN_ON
                else:
                    stage += level >= tcur
            else:
                level = max(0, level - i)
                stage += level < tcur
        elif stage == 0 and level < tcur == SILENT:
            stage = 1
        self.stage[s], self.level[s] = stage, level
        am = (self.amp_mod * AMS_SCALE[self.ams[op]]) >> 5
        self.ec[s] = 0 if tl == 0xFF else max(0, level - am)
        self.f[s] = self.freq(s)

    def sample(self):
        for s in range(96):
            self.slot(s)
        self.n = self.n + 1 & 0x3FFF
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

    # 4. Finished silent release, then the firmware's pre-note key off.
    # With two silent targets, starting at 512 skips the stage 2 delay.
    w(0x80, 15)
    w(0xE0, 0)
    for st, q in enumerate((63, 48, 63, 63)):
        w(0x40 + st, q)
        w(0x60 + st, 0 if st == 2 else 63)
    key(0, True)
    out.append("R 800")
    key(0, False)
    key(0, False)
    out.append("R 400")
    key(0, False)
    out.append("R 64")
    key(0, True)
    out.append("R 800")

    # 5. Rises to silence at several rates, with key events before, during
    # and after the samples that the old rate runs on. Off and on again
    # without a sample in between, both ways round, must not get lost.
    for q in (63, 61, 48, 45):
        for st in range(4):
            w(0x40 + st, q)
            w(0x60 + st, 63)
        for gap in range(1, 8):
            key(0, True)
            out.append("R %d" % gap)
            key(0, False)
            out.append("R %d" % (8 - gap))
            key(0, True)
            out.append("R 700")
            key(0, False)
            out.append("R 700")
        for on in (True, False, True):
            key(0, on)
            key(0, not on)
            out.append("R 700")
        key(0, False)
        out.append("R 700")
    print("\n".join(out))


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "gen":
        gen()
    elif len(sys.argv) >= 3 and sys.argv[1] == "run":
        run(sys.argv[2])
    else:
        sys.exit(__doc__)
