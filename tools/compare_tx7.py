#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Measure recordings of tx7_test.mid and compare them with our models.

  --tx7 FILE    TX7 line out; the two output poles that the DX7 does not
                have are removed from every reading
  --core FILE   the core with Output Filter on
  --dry FILE    the core with Output Filter off
  --bank FILE   32-voice bank given to make_tx7_test.py (default ROM1A)
  --channel N   use this channel, from 1 (default: the louder one)

Give one or more recordings, as PCM or float WAV files. The recording may
start any time before the first sync tone. The report goes to stdout, one
column per recording, with the value our models predict where there is one.
Levels are dB; "dBFS" is the peak of a sine against full scale. Needs
numpy. sim/check_compare_tx7.py tests this tool on synthetic recordings.
"""
import argparse
import math
import os
import sys

import numpy as np

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.join(ROOT, "sim"))
from dac_model import FS as OPS_RATE, analog    # noqa: E402
from make_tx7_test import hz, make_test         # noqa: E402
from ops_model import COMLOG, read_hex          # noqa: E402

OCT = 20 * math.log10(2)
SYNC_HZ = 1046.564              # note 84 after the EGS's rounding
DECAY = 345 / 2 ** 18 * OPS_RATE / 256 * OCT    # dB/s, rate 16 (egs_model)
TX7_POLES = (22e3 * 330e-12, 27e3 * 330e-12)    # mixer, output amplifier
BANDS = [125 * 2 ** i for i in range(8)]
LOGSIN = np.array(read_hex("ops_logsin.hex"))
EXP = np.array(read_hex("ops_exp.hex"))
FULL = 3600                     # EC of an operator at output level 99


def db(x):
    return 20 * math.log10(max(abs(x), 1e-12))


# Recordings -----------------------------------------------------------
def read_wav(path):
    """Sample rate and a (frames, channels) array scaled to +-1."""
    raw = np.memmap(path, np.uint8, "r")
    if bytes(raw[:4]) != b"RIFF" or bytes(raw[8:12]) != b"WAVE":
        sys.exit("%s is not a WAV file" % path)
    p, fmt = 12, None
    while p + 8 <= len(raw):
        kind = bytes(raw[p:p + 4])
        size = int.from_bytes(raw[p + 4:p + 8].tobytes(), "little")
        p += 8
        if kind == b"fmt ":
            f = raw[p:p + size].tobytes()
            tag, chans = f[0] | f[1] << 8, f[2] | f[3] << 8
            rate = int.from_bytes(f[4:8], "little")
            bits = f[14] | f[15] << 8
            if tag == 0xFFFE:
                tag = f[24] | f[25] << 8
            fmt = tag, bits
        if kind == b"data":
            break
        p += size + (size & 1)
    else:
        sys.exit("%s has no audio data" % path)
    if fmt not in ((1, 16), (1, 24), (1, 32), (3, 32), (3, 64)):
        sys.exit("%s: unsupported WAV format %s" % (path, fmt))
    tag, bits = fmt
    # Some recorders leave the size at 0 or at its limit
    left = len(raw) - p
    size = left if size == 0 or size > left else size
    frame = chans * bits // 8
    d = raw[p:p + size // frame * frame]
    if bits == 24:
        d = d.reshape(-1, 3)
        x = np.empty(len(d), np.float32)
        for i in range(0, len(d), 1 << 22):
            b = d[i:i + (1 << 22)].astype(np.int32)
            v = b[:, 0] | b[:, 1] << 8 | b[:, 2] << 16
            x[i:i + len(b)] = (v - ((v & 0x800000) << 1)) / 2 ** 23
    elif tag == 1:
        x = np.frombuffer(d, "<i%d" % (bits // 8)).astype(
            np.float32) / np.float32(2 ** (bits - 1))
    else:
        x = np.frombuffer(d, "<f%d" % (bits // 8)).astype(np.float32)
    return rate, x.reshape(-1, chans)


class Spectrum:
    """Windowed spectrum of one stretch of audio."""

    def __init__(self, x, fs, corr):
        n = len(x)
        a = 2 * np.pi * np.arange(n) / n
        w = (0.35875 - 0.48829 * np.cos(a) + 0.14128 * np.cos(2 * a)
             - 0.01168 * np.cos(3 * a))         # Blackman-Harris
        self.x = (x - np.mean(x)) * w
        self.fs, self.corr, self.wsum = fs, corr, w.sum()
        self.nfft = 2 << (n - 1).bit_length()
        self.bin = fs / self.nfft
        self.width = 5 * fs / n                 # main lobe and margin, Hz
        self.mag = np.abs(np.fft.rfft(self.x, self.nfft))
        self.norm = 2 / (self.nfft * (w * w).sum())

    def amp(self, f):
        """Corrected amplitude of the sine at f."""
        e = np.exp(-2j * np.pi * f / self.fs * np.arange(len(self.x)))
        return 2 * abs(self.x @ e) / self.wsum * self.corr(f)

    def peak(self, f, tol):
        """Frequency and amplitude of the strongest line within f +- tol."""
        lo = max(1, int((f - tol) / self.bin))
        hi = min(len(self.mag) - 1, int((f + tol) / self.bin) + 2)
        k = lo + int(np.argmax(self.mag[lo:hi]))
        a, b, c = np.log(self.mag[k - 1:k + 2] + 1e-30)
        d = (a - c) / 2 / (a - 2 * b + c) if a - 2 * b + c else 0
        f = (k + max(-1, min(1, d))) * self.bin
        return f, self.amp(f)

    def power(self, lo, hi, lines=()):
        """Mean square between lo and hi Hz, leaving out some lines."""
        k = np.arange(int(lo / self.bin), min(len(self.mag),
                                              int(hi / self.bin)))
        keep = np.ones(len(k), bool)
        for f in lines:
            keep &= abs(k * self.bin - f) > self.width
        k = k[keep]
        return float(np.sum((self.mag[k] * self.corr(k * self.bin)) ** 2)
                     * self.norm)

    def residual(self, *lines):
        """Everything from 20 Hz to 20 kHz but the lines, dBFS."""
        return db(math.sqrt(2 * self.power(20, min(20000, self.fs * 0.48),
                                           lines)))


def tx7_poles(f):
    """Gain that undoes the TX7's two extra output poles."""
    s = 2 * np.pi * np.asarray(f)
    return np.sqrt((1 + (s * TX7_POLES[0]) ** 2) *
                   (1 + (s * TX7_POLES[1]) ** 2))


class Recording:
    def __init__(self, kind, path, steps, channel=None):
        self.kind, self.path = kind, path
        self.fs, x = read_wav(path)
        if channel is None:
            channel = 1 + int(np.argmax([np.square(x[::7, c]).sum()
                                         for c in range(x.shape[1])]))
        if not 1 <= channel <= x.shape[1]:
            sys.exit("%s has %d channels" % (path, x.shape[1]))
        self.channel, self.x = channel, np.ascontiguousarray(
            x[:, channel - 1])
        self.corr = tx7_poles if kind == "tx7" else (
            lambda f: np.ones_like(f, float))
        self.start, self.scale = 0.0, 1.0
        self.align(steps)

    def model(self, f):
        """Predicted response at f, dB."""
        return 0.0 if self.kind == "dry" else db(analog(2j * math.pi * f))

    def align(self, steps):
        """Find file time = start + scale * test time, in seconds."""
        hop = self.fs // 200
        n = len(self.x) // hop
        env = np.sqrt(np.mean(np.square(
            self.x[:n * hop].reshape(n, hop)), axis=1))
        if not env.max():
            sys.exit("%s is silent" % self.path)
        env = np.maximum(20 * np.log10(env / env.max() + 1e-9), -60)
        env -= env.mean()
        end = steps[-1]["t"] + steps[-1]["on"]
        mask = np.zeros(end * self.fs // hop // 1000 + 1)
        for s in steps:
            i = s["t"] * self.fs // hop // 1000
            mask[i:i + s["on"] * self.fs // hop // 1000] = 1
        mask -= mask.mean()
        m = 1 << (n + len(mask)).bit_length()
        c = np.fft.irfft(np.fft.rfft(env, m) *
                         np.conj(np.fft.rfft(mask, m)), m)[:n]
        i = int(np.argmax(c))
        part = env[i:i + len(mask)]
        fit = c[i] / math.sqrt(float(np.square(part).sum())
                               * float(np.square(mask).sum()))
        self.start = i * hop / self.fs
        if fit < 0.5 or len(part) < len(mask) - 200:
            sys.exit("%s: cannot find the whole test (match %.2f)" % (
                self.path, fit))
        a, b = [self.onset(s, SYNC_HZ) for s in (steps[0], steps[-1])]
        if a is None or b is None:
            sys.exit("%s: sync tone missing" % self.path)
        ta, tb = steps[0]["t"] / 1000, steps[-1]["t"] / 1000
        self.scale = (b - a) / (tb - ta)
        self.start = a - ta * self.scale

    def cut(self, step, a, b):
        """Samples a to b seconds after the step's note on."""
        t = step["t"] / 1000
        i, j = [round((self.start + self.scale * (t + v)) * self.fs)
                for v in (a, b)]
        return self.x[max(i, 0):j]

    def spectrum(self, step, a=0.15, b=None):
        b = step["on"] / 1000 - 0.05 if b is None else b
        return Spectrum(self.cut(step, a, b), self.fs, self.corr)

    def onset(self, step, f):
        """File time when the tone at f reaches half its level."""
        t0 = self.start + self.scale * step["t"] / 1000 - 0.3
        i = max(0, round(t0 * self.fs))
        x = self.x[i:i + round(1.1 * self.fs)]
        w = 2 * round(self.fs * 0.0025)
        mix = np.cumsum(x * np.exp(-2j * np.pi * f / self.fs
                                   * np.arange(len(x))))
        if len(mix) < w * 2:
            return None
        env = abs(mix[w:] - mix[:-w]) / w
        half = np.median(env[round(0.6 * self.fs):]) / 2
        over = env > half
        # The last rise before the steady part
        lows = np.flatnonzero(~over[:round(0.6 * self.fs)])
        if not half or not len(lows):
            return None
        k = lows[-1]
        if k + 1 >= len(env):
            return None
        frac = (half - env[k]) / (env[k + 1] - env[k])
        return (i + k + 1 + frac + (w - 1) / 2) / self.fs


# The OPS on whole arrays, bit for bit as in ops_model.py ---------------
def operator_out(phase, ec):
    """phase is the sine index with any modulation added."""
    idx = phase & 0xFFF
    adr = np.where(idx & 0x400, (idx & 1023) ^ 1023, idx & 1023)
    x = np.maximum(16383 - LOGSIN[adr] - ((4095 - ec) << 2), 0)
    mag = ((2048 + EXP[x & 1023]) << (x >> 10)) >> 13
    return np.where(idx & 0x800, -mag, mag)


def dac_out(o):
    """What the 12-bit DAC and the scaler keep of a 15-bit output."""
    a = np.where(o < 0, ~o, o)
    sh = (a < 1024).astype(int) + (a < 2048) + (a < 4096)
    return (((o << sh) >> 3) << 3) >> sh


def rounded_level(ec):
    """dB of a sine at this EC against FULL, with the chip's rounding."""
    p = np.arange(4096)
    s = np.sin(2 * np.pi * (p + 0.5) / 4096)
    return db(dac_out(operator_out(p, ec)) @ s /
              (dac_out(operator_out(p, FULL)) @ s))


# Model fits -----------------------------------------------------------
def harmonics(periods, y):
    """Relative sizes of harmonics 1-24; axis 0 holds whole periods."""
    m = np.abs(np.fft.rfft(y, axis=0))[periods:25 * periods:periods]
    return m / np.sqrt(np.sum(m * m, axis=0))


OCTAVES = np.arange(-4, 6.01, 1 / 32)           # depths tried by fit()


def amplitude(level, com=0):
    """Operator output for an output level, in sine cycles of phase."""
    ec = FULL - 32 * (99 - level) - 16 * COMLOG[com]
    return 2 ** ((ec - 4095) / 256) * 16383 / 4096


def modulated(level):
    a = 2 * np.pi * np.arange(256) / 256
    depth = 2 * np.pi * amplitude(level) * 2 ** OCTAVES
    s = np.sin(a)[:, None]
    return harmonics(1, np.sin(a[:, None] + depth * s))


def feedback(level):
    """Algorithm 32: the fed back signal has the COM attenuation."""
    k = 2 * np.pi * amplitude(99, 5) / 2 ** (9 - level) * 2 ** OCTAVES
    y1 = y2 = np.zeros(len(OCTAVES))
    n, out = 223, []                            # samples in a period
    for i in range(12 * n):
        y1, y2 = np.sin(2 * np.pi * i / n + k * (y1 + y2)), y1
        out.append(y1)
    return harmonics(8, np.array(out[4 * n:]))


def fit(measured, table):
    """Octaves from the model's depth, and the misfit in dB."""
    m = np.array(measured)
    m = m / math.sqrt(m @ m)
    err = np.sqrt(np.sum((table - m[:, None]) ** 2, axis=0))
    i = int(np.argmin(err))
    return OCTAVES[i], db(err[i])


# Report ---------------------------------------------------------------
class Report:
    def __init__(self, recs, steps):
        self.recs, self.steps = recs, steps
        self.results = {}       # rows by title, for the test

    def pick(self, section):
        return [s for s in self.steps if s["section"] == section]

    def table(self, title, rows, fmt="%9.2f"):
        """rows: (label, model value or None, [value per recording])"""
        self.results[title.strip().split(",")[0]] = rows
        print("\n%s" % title)
        print("%-34s%9s" % ("", "model") + "".join(
            "%9s" % r.kind for r in self.recs))
        for label, model, values in rows:
            print("%-34s" % ("  " + label) + "".join(
                "%9s" % "-" if v is None else fmt % v
                for v in [model, *values]))

    def clocks(self):
        first, last = self.steps[0], self.steps[-1]
        for r in self.recs:
            a, b = [r.spectrum(s).peak(SYNC_HZ, 60) for s in (first, last)]
            r.tune = a[0] / SYNC_HZ
            print("\n%s: %s" % (r.kind, r.path))
            print("  %d Hz, channel %d, test starts at %.3f s" % (
                r.fs, r.channel, r.start))
            print("  test runs %+.1f ppm long; pitch %+.2f cents" % (
                (r.scale - 1) * 1e6, 1200 * math.log2(r.tune)))
            print("  sync tone %.2f dBFS, end %+.2f dB, %+.2f cents" % (
                db(a[1]), db(b[1] / a[1]), 1200 * math.log2(b[0] / a[0])))
            peak = float(np.max(np.abs(r.x)))
            n = int(np.count_nonzero(np.abs(r.x) >= 0.9999))
            print("  highest peak %.1f dBFS%s" % (
                db(peak), ", CLIPPED (%d samples)" % n if n else ""))
            late = []
            for s in self.steps:
                f = self.nominal(s)
                if s["section"][0] in "25" and 300 < f < r.fs * 0.49:
                    t = r.onset(s, f * r.tune)
                    want = r.start + r.scale * s["t"] / 1000
                    late.append((1e9 if t is None else 1000 * (t - want),
                                 s))
            worst = max(late, key=lambda v: abs(v[0]))
            print("  note timing within %.1f ms" % abs(worst[0]))
            if abs(worst[0]) > 20:
                print("  WARNING: worst at %.1f s (%s): dropout or missed "
                      "note?" % (worst[1]["t"] / 1000, worst[1]["text"]))

    @staticmethod
    def nominal(s):
        v = s["voice"]
        # Operator 1's ratio, or operator 6's when it plays alone
        o = 0 if v[134] == 31 and v[16] else 105
        return hz(s["notes"][0], v[o + 18] * (1 + v[o + 19] / 100))

    def line(self, r, s, **kw):
        """Spectrum, frequency and amplitude; None if out of range."""
        f = self.nominal(s) * r.tune
        if f > r.fs * 0.49:
            return None
        sp = r.spectrum(s, **kw)
        return sp, *sp.peak(f, max(2.5, f * 0.002))

    def silence(self):
        rows = [("20 Hz to 20 kHz, dBFS", []), ("300 Hz to 20 kHz, dBFS", [])]
        t = {"t": 3000, "on": 10000}
        spurs = []
        for r in self.recs:
            sp = r.spectrum(t, 0.5, 9.5)
            for row, lo in zip(rows, (20, 300)):
                row[1].append(db(math.sqrt(2 * sp.power(lo, 20000))))
            found, k0 = [], int(20 / sp.bin)
            m = sp.mag[k0:int(min(40000, r.fs * 0.49) / sp.bin)].copy()
            for _ in range(5):
                f = (int(np.argmax(m)) + k0) * sp.bin
                found.append("%.1f Hz %.0f" % (f, db(sp.amp(f))))
                w = int(sp.width / sp.bin)
                c = int(f / sp.bin) - k0
                m[max(0, c - w):c + w] = 0
            spurs.append("  %s strongest lines: %s" % (
                r.kind, ", ".join(found)))
        self.table("NOISE FLOOR", [(a, None, b) for a, b in rows])
        print("\n".join(spurs))

    def response(self):
        steps = self.pick("2 Stepped sine")
        steps += self.pick("2 Stepped sine, quarter tones")
        data = [[self.line(r, s) for s in steps] for r in self.recs]
        i0 = [s["notes"][0] for s in steps].index(60)
        order = sorted(range(len(steps)), key=lambda i: self.nominal(
            steps[i]))
        rows, dist = [], []
        for i in order:
            f = self.nominal(steps[i])
            rel = [d[i] and db(d[i][2] / d[i0][2]) for d in data]
            rows.append(("%8.1f Hz" % f, db(analog(2j * math.pi * f)), rel))
            dist.append(("%8.1f Hz" % f, None,
                         [d[i] and d[i][0].residual(d[i][1]) -
                          db(d[i][2]) for d in data]))
        self.table("RESPONSE, against 1046.5 Hz. The model is the filter; "
                   "dry should be flat", rows)
        for r, d in zip(self.recs, data):
            if r.kind == "dry":
                continue
            f = np.array([v[1] for v in d if v])
            m = np.array([db(v[2] / d[i0][2]) for v in d if v])
            use = (f > 200) & (f < 20500)
            best = min((float(np.sqrt(np.mean(np.square(
                m[use] - [r.model(v * k) for v in f[use]])))), k)
                for k in np.arange(0.85, 1.1501, 0.0025))
            as_is = np.sqrt(np.mean(np.square(
                m[use] - [r.model(v) for v in f[use]])))
            print("  %s: %.2f dB rms from the model up to 20 kHz; %.2f dB "
                  "with its corners at x%.3f" % (r.kind, as_is, best[0],
                                                 1 / best[1]))
        self.table("DISTORTION AND NOISE 20 Hz to 20 kHz, against the tone",
                   dist)
        self.images(steps, data, order, i0)

    def images(self, steps, data, order, i0):
        rows, rates = [], [[] for _ in self.recs]
        for i in order:
            f = self.nominal(steps[i])
            if f < 10000:
                continue
            vals = []
            for r, d, rate in zip(self.recs, data, rates):
                if not d[i] or OPS_RATE * r.tune - f + 60 > r.fs * 0.49:
                    vals.append(None)
                    continue
                sp, f1, _ = d[i]
                fi = OPS_RATE * r.tune - f1
                g, a = sp.peak(fi, 50)
                # Compare with the noise beside the line
                near = math.sqrt(2 * sp.power(g - 120, g + 120, [g]) *
                                 self.enbw(sp) / 240)
                if a < 4 * near:
                    vals.append(None)
                    continue
                vals.append(db(a / d[i0][2]))
                if a > 20 * near:
                    rate.append(g + f1)
            if any(v is not None for v in vals):
                fi = OPS_RATE - f
                rows.append(("%8.1f Hz from %.1f" % (fi, f),
                             db(analog(2j * math.pi * fi)), vals))
        if not rows:
            print("\nIMAGES: none measurable (they need a recording above "
                  "50 kHz)")
            return
        self.table("IMAGES, against 1046.5 Hz; - is below the noise or the "
                   "recording's range", rows)
        for r, rate in zip(self.recs, rates):
            if rate:
                m = float(np.median(rate))
                print("  %s: OPS sample rate %.2f Hz by the recorder's "
                      "clock (%+.0f ppm from %.2f)" % (
                          r.kind, m, (m / OPS_RATE - 1) * 1e6, OPS_RATE))

    @staticmethod
    def enbw(sp):
        return 2.0 * sp.fs / len(sp.x)          # Blackman-Harris, Hz

    def decay(self):
        s = self.pick("3 Slow decay")[0]
        rows, slopes = {}, []
        for c, r in enumerate(self.recs):
            t = np.arange(0.2, 62, 0.25)
            lev, res = [], []
            f = self.line(r, s, b=2.2)[1]
            for a in t:
                sp = r.spectrum(s, a, a + 0.5)
                lev.append(db(sp.amp(f)))
                res.append(sp.residual(f))
            lev, res = np.array(lev), np.array(res)
            top = lev[0]
            # Fit where the tone is 10 to 40 dB down
            use = (lev < top - 10) & (lev > top - 40) & (t < 40)
            if np.count_nonzero(use) < 10:
                slopes.append((None, None))
                continue
            k, c0 = np.polyfit(t[use], lev[use], 1)
            slopes.append((-k, float(np.std(lev[use] - k * t[use] - c0))))
            for d in range(0, 84, 6):
                at = int(np.argmin(abs(k * t + c0 - (top - d))))
                row = rows.setdefault(d, [[None] * len(self.recs),
                                          [None] * len(self.recs)])
                row[0][c] = float(lev[at] - (k * t[at] + c0))
                row[1][c] = float(res[at])
        self.table("SLOW DECAY", [
            ("slope, dB/s", DECAY, [v[0] for v in slopes]),
            ("ripple from 10 to 40 dB down, dB", None,
             [v[1] for v in slopes])], "%9.3f")
        self.table("  distance from the straight line, dB", [
            ("%2d dB down" % d, None if d > 72 else rounded_level(
                round(FULL - d / OCT * 256)) + d, v[0])
            for d, v in rows.items()])
        self.table("  everything but the tone, dBFS", [
            ("%2d dB down" % d, None, v[1]) for d, v in rows.items()])

    def voices(self):
        rows = []
        for s in self.pick("4 Voices, same note"):
            rows.append(("%2d x note 57" % len(s["notes"]), None, [
                db(self.line(r, s)[2]) for r in self.recs]))
        self.table("SAME NOTE, dBFS (adds with random phase)", rows)
        steps = self.pick("4 Voices, different notes")
        mean, worst, rest, peak = [], [], [], []
        one = None
        for s in steps:
            v = [[], [], [], []]
            solo = []
            for i, r in enumerate(self.recs):
                sp = r.spectrum(s)
                lines = [sp.peak(hz(n) * r.tune, max(1.5, hz(n) * 0.001))
                         for n in s["notes"]]
                lev = [db(a) - r.model(f) for f, a in lines]
                solo.append(lev[0])
                base = one[i] if one else lev[0]
                d = [x - base for x in lev]
                v[0].append(sum(d) / len(d))
                v[1].append(max(d, key=abs))
                v[2].append(sp.residual(*[f for f, _ in lines]))
                v[3].append(db(np.max(np.abs(r.cut(s, 0.1, 2.9)))))
            one = one or solo
            label = "%2d voices" % len(s["notes"])
            for out, model, x in zip((mean, worst, rest, peak),
                                     (0.0, 0.0, None, None), v):
                out.append((label, model, x))
        self.table("DIFFERENT NOTES, mean level per note against one voice",
                   mean)
        self.table("  furthest note", worst)
        self.table("  everything but the notes, dBFS", rest)
        self.table("  peak, dBFS", peak)

    def levels(self):
        def rel(steps, model):
            base, rows = None, []
            for s in steps:
                a = [db(self.line(r, s)[2]) for r in self.recs]
                base = base or a
                rows.append((s["text"].split(",")[0], model(s), [
                    x - y for x, y in zip(a, base)]))
            return rows

        steps = self.pick("5 Operator level")
        self.table("OPERATOR LEVEL, against 99", rel(
            steps, lambda s: rounded_level(
                FULL - 32 * (99 - s["voice"][121]))))
        count = {16: 1, 5: 3, 22: 4, 31: 5, 32: 6}
        self.table("ONE CARRIER, against algorithm 16", rel(
            self.pick("5 Carriers sharing the output"),
            lambda s: rounded_level(
                FULL - 16 * COMLOG[count[s["voice"][134] + 1] - 1])))

        for section, model, floor, tag in (
                ("5 Modulation depth", modulated, steps[0], 100),
                ("5 Feedback", feedback, None, 135)):
            # Harmonics close to those of a plain sine say nothing
            rows, second = [], []
            plain = floor or self.pick(section)[0]
            limit = [3 * v[1] / v[0] for v in [
                self.series(r, plain) for r in self.recs]]
            for s in self.pick(section):
                level = s["voice"][tag]
                h = [self.series(r, s) for r in self.recs]
                name = "%s %d" % ("level" if floor else "feedback", level)
                tab = model(level) if level else None
                i0 = int(np.argmin(abs(OCTAVES)))
                second.append((name, None if tab is None else db(
                    tab[1, i0] / tab[0, i0]), [db(v[1] / v[0]) for v in h]))
                if tab is None:
                    continue
                fits = [fit(v, tab) if v[1] / v[0] > q else (None, None)
                        for v, q in zip(h, limit)]
                rows.append((name, 0.0, [v[0] for v in fits], [
                    v[1] for v in fits]))
            self.table(section[2:].upper() + ", 2nd harmonic against the 1st",
                       second)
            self.table("  %s against the model, octaves (+1 is one bit "
                       "more)" % section[2:].lower(), [r[:3] for r in rows])
            if not floor:
                print("  about +%.2f would mean that algorithm 32's level "
                      "cut does not reach the fed back signal" % (
                          COMLOG[5] / 16))
            self.table("  misfit of harmonics 1-24", [
                (r[0], None, r[3]) for r in rows])

    def series(self, r, s):
        """Harmonics 1-24 with the filter's response taken out."""
        sp, f, _ = self.line(r, s)
        return [sp.amp(f * n) / 10 ** (r.model(f * n) / 20)
                for n in range(1, 25)]

    def factory(self):
        steps = [s for s in self.steps if s["section"][0] == "6"]
        ref = self.pick("5 Operator level")[0]
        base = [db(self.line(r, ref)[2]) for r in self.recs]
        rows, bands = [], {}
        envs = {}
        for s in steps:
            vals = []
            for i, r in enumerate(self.recs):
                x = r.cut(s, 0, (s["on"] + 500) / 1000)
                hop = r.fs // 50
                e = np.sqrt(2 * np.mean(np.square(
                    x[:len(x) // hop * hop].reshape(-1, hop)), axis=1))
                e = 20 * np.log10(e + 1e-9) - base[i]
                vals.append(float(e.max()))
                envs.setdefault(id(s), []).append(e)
                sp = r.spectrum(s, 0)
                bands.setdefault(s["section"], []).append((i, [
                    db(math.sqrt(2 * sp.power(b / 2 ** 0.5, min(
                        b * 2 ** 0.5, 20000)))) - base[i] for b in BANDS]))
            rows.append(("%s, %s" % (s["section"][2:], s["text"]), None,
                         vals))
        self.table("FACTORY VOICES, loudest 20 ms against operator level 99",
                   rows)
        if len(self.recs) < 2:
            return
        print("\n  octave bands, mean difference from %s, dB" %
              self.recs[0].kind)
        print("%-28s" % "" + "".join("%7d" % b for b in BANDS))
        for section, v in bands.items():
            for i in range(1, len(self.recs)):
                a, b = [np.array([x for j, x in v if j == k])
                        for k in (0, i)]
                d = [float(np.mean(q[p > -60])) if np.any(p > -60)
                     else None for p, q in zip(a.T, (b - a).T)]
                print("%-28s" % ("  %s, %s" % (section[2:], self.recs[
                    i].kind)) + "".join("%7s" % "-" if x is None else
                                        "%7.1f" % x for x in d))
        rows = []
        for s in steps:
            a, *rest = envs[id(s)]
            vals = [None]
            for b in rest:
                n = min(len(a), len(b))
                on = a[:n] > -50
                vals.append(float(np.sqrt(np.mean(np.square(
                    (b[:n] - a[:n])[on])))) if np.any(on) else None)
            rows.append(("%s, %s" % (s["section"][2:], s["text"]), None,
                         vals))
        self.table("  envelope, rms difference from %s, dB" %
                   self.recs[0].kind, rows)

    def run(self):
        self.clocks()
        self.silence()
        self.response()
        self.decay()
        self.voices()
        self.levels()
        self.factory()


def main():
    ap = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    for kind in ("tx7", "core", "dry"):
        ap.add_argument("--" + kind, metavar="FILE")
    ap.add_argument("--bank", default=os.path.join(
        ROOT, "rom", "DX7-ROM1A.syx"))
    ap.add_argument("--channel", type=int)
    args = ap.parse_args()
    files = [(k, getattr(args, k)) for k in ("tx7", "core", "dry")
             if getattr(args, k)]
    if not files:
        ap.error("give at least one recording")
    with open(args.bank, "rb") as f:
        steps = make_test(f.read()).steps
    Report([Recording(k, p, steps, args.channel) for k, p in files],
           steps).run()


if __name__ == "__main__":
    main()
