#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Measure a TX7 recording of tx7_env.mid against the EGS model.

The TX7 v1.4 firmware (sim/check_tx7_firmware.py) plays the file first, and
its register writes drive sim/egs_model.py. Recording and model then go
through the same measuring code, so what the measurement itself does to a
value cancels out. The register log is kept beside the MIDI file.

Usage: python tools/compare_tx7_env.py recording.wav [--channel N]
"""
import argparse
from concurrent.futures import ProcessPoolExecutor
import math
import os
import pickle
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "sim")]
import compare_tx7 as ct                        # noqa: E402
import make_tx7_test as mt                      # noqa: E402
from check_tx7_firmware import TX7_E_HZ, Tx7    # noqa: E402
from egs_model import Egs                       # noqa: E402

LOGS = os.path.join(HERE, "..", "sim", "out", "tx7")
FS = ct.OPS_RATE
UNIT = ct.OCT / 256                             # one level unit, dB
OP = 5                                          # operator 1 in the EGS
PRE = 0.05                                      # s kept before the note
WORKERS = max(1, min(14, (os.cpu_count() or 2) - 2))


# The firmware's register writes ----------------------------------------
def firmware(events):
    """EGS writes as (ms, register, value) for part of the song."""
    synth = Tx7()
    cpu, log, write = synth.cpu, [], synth.write
    first = events[0][0]
    start = cpu.cycles

    def spy(a, v):
        if 0x5000 <= a < 0x5800:
            log.append((first + (cpu.cycles - start) / TX7_E_HZ * 1000,
                        a & 0xFF, v))
        write(a, v)

    cpu.bus_write = spy
    for ms, message in events + [(events[-1][0] + 200, b"")]:
        end = start + (ms - first) * TX7_E_HZ / 1000
        while cpu.cycles < end:
            cpu.step()
            cpu.trace.clear()
        assert not (message[:1] == b"\x90" and cpu.rx), "MIDI falls behind"
        cpu.rx += message
        cpu.rx_at = max(cpu.rx_at, cpu.cycles)
    return log


def registers(song, name="env"):
    """Per step: registers at key on, then the timed writes after it."""
    path = os.path.join(LOGS, "tx7_%s_regs.pkl" % name)
    if os.path.exists(path):
        with open(path, "rb") as f:
            events, steps = pickle.load(f)
        if events == song.events:
            return steps
    parts, part = [], []
    for e in song.events:
        if (e[1][0] == 0xF0 and part
                and e[0] - part[0][0] >= song.t / WORKERS):
            parts.append(part)
            part = []
        part.append(e)
    parts.append(part)
    # Every part starts with the messages before the first voice, so that
    # mono mode is on
    setup = [(parts[0][0][0] - 300, m) for t, m in parts[0]
             if t < song.steps[0]["t"] and m[0] != 0xF0]
    parts = [parts[0]] + [[(p[0][0] - 300, m) for _, m in setup] + p
                          for p in parts[1:]]
    print("running the TX7 firmware (about two minutes, once)",
          file=sys.stderr)
    with ProcessPoolExecutor(WORKERS) as pool:
        logs = list(pool.map(firmware, parts))
    steps = []
    for s in song.steps:
        i = max(k for k, p in enumerate(parts) if p[0][0] <= s["t"])
        on = next(k for k, w in enumerate(logs[i]) if w[0] >= s["t"]
                  and w[1] == 0xF1 and w[2] & 1)
        reg = {a: v for _, a, v in logs[i][:on]}
        end = s["t"] + s["on"] + s["off"]
        steps.append((reg, logs[i][on][2] >> 2 & 15,
                      [(ms - s["t"], a, v) for ms, a, v in logs[i][on:]
                       if ms < end]))
    with open(path, "wb") as f:
        pickle.dump((song.events, steps), f)
    return steps


# The model -------------------------------------------------------------
def play(job, egs=Egs):
    """Operator 1's output for one step at the OPS rate."""
    (reg, voice, writes), ms = job
    e, s = egs(), OP * 16 + voice
    for a, v in reg.items():
        if a != 0xF1:
            e.write(a, v)
    e.level[s] = 16 << 18                       # released long ago
    n = int(ms * FS / 1000)
    ec, i = np.empty(n, np.int64), 0
    for k in range(n):
        while i < len(writes) and writes[i][0] * FS / 1000 <= k:
            e.write(*writes[i][1:])
            i += 1
        e.slot(s)
        ec[k] = e.ec[s]
    f = e.f[s]
    inc = int(((2048 + ct.EXP[f & 1023]) << (f >> 10)) >> 5)
    phase = (np.arange(n) * inc & 0x3FFFFF) >> 10
    y = ct.dac_out(ct.operator_out(phase, ec)) / 16384.0
    return (np.concatenate([np.zeros(round(PRE * FS)), y]),
            inc * FS / 2 ** 22)


# Measuring, the same for both ------------------------------------------
class Tone:
    """One step: x starts PRE seconds before the note's MIDI message."""

    def __init__(self, x, fs, f):
        self.x, self.fs, self.f = np.asarray(x, float), fs, f

    def demod(self, win):
        """Complex envelope over a win-second window, every 0.5 ms."""
        n = max(8, int(win * self.fs))
        w = np.blackman(n + 2)[1:-1]
        mix = self.x * np.exp(-2j * np.pi * self.f / self.fs
                              * np.arange(len(self.x)))
        size = 1 << (len(mix) + n).bit_length()
        y = np.fft.ifft(np.fft.fft(mix, size) * np.fft.fft(w, size))
        y = 2 * y[n - 1:len(mix)] / w.sum()
        at = np.arange(0, len(y) - 1, self.fs / 2000)
        return (at + n / 2) / self.fs - PRE, y[at.astype(int)]

    def curve(self, win=0.008):
        t, y = self.demod(win)
        return t, 20 * np.log10(np.abs(y) + 1e-9)

    def level(self, a, b):
        x = self.x[int((a + PRE) * self.fs):int((b + PRE) * self.fs)]
        w = np.blackman(len(x))
        e = np.exp(-2j * np.pi * self.f / self.fs * np.arange(len(x)))
        return ct.db(2 * abs((x * w) @ e) / w.sum())

    def slope(self, end, top=2, bottom=40):
        """dB/s of the first decay after the peak."""
        for win in (0.040, 0.008, 0.004):
            t, y = self.curve(win)
            keep = (t > -win) & (t < end - win)
            t, y = t[keep], y[keep]
            i = int(np.argmax(y))
            use = (np.arange(len(y)) >= i) & (y < y[i] - top) & (
                y > y[i] - bottom)
            if y[-1] > y[i] - top - 1:          # hardly moves
                use = t > 0.2
            if np.count_nonzero(use) * 0.0005 > 3 * win:
                break
        if np.count_nonzero(use) < 4:
            return float("nan")
        return -float(np.polyfit(t[use], y[use], 1)[0])

    def when(self, down, rising, end, win=0.004):
        """Seconds until the level crosses `down` dB under its top."""
        t, y = self.curve(win)
        keep = t < end
        t, y = t[keep], y[keep]
        over = y > np.max(y) - down
        k = np.flatnonzero(over)
        k = k[0] if rising else k[-1] + 1
        if not 0 < k < len(t):
            return float("nan")
        want = np.max(y) - down
        return float(t[k - 1] + (want - y[k - 1]) / (y[k] - y[k - 1])
                     * (t[k] - t[k - 1]))

    def pitch(self, a, b):
        """Hz, from the phase between a and b seconds."""
        t, y = self.demod(0.03)
        use = (t > a) & (t < b)
        ph = np.unwrap(np.angle(y[use]))
        return self.f + float(np.polyfit(t[use], ph, 1)[0]) / 2 / np.pi


# Report ----------------------------------------------------------------
def report(steps, regs, model, rec):
    """model and rec: a Tone per step. Prints and returns the rows."""
    out = {}

    def rows(title, head, lines):
        out[title] = lines
        print("\n%s\n%-32s%s" % (title, "", "".join("%10s" % h
                                                     for h in head)))
        for name, *v in lines:
            print("%-32s%s" % ("  " + name, "".join(
                "%10s" % x if isinstance(x, (int, str)) else "%10.3f" % x
                for x in v)))

    def pick(section):
        return [i for i, s in enumerate(steps)
                if s["section"].split()[0] == section]

    def tl(i):
        return regs[i][0][0x80 + OP * 16 + regs[i][1]]

    ref = [x[pick("0")[0]].level(0.2, 0.9) for x in (model, rec)]
    print("sync tone %.2f dBFS, at the end %+.3f dB" % (
        ref[1], rec[pick("10")[0]].level(0.2, 0.9) - ref[1]))

    # The model's levels are exact but for the chip's rounding when quiet
    for sec, title in (("1", "LEVELS AFTER A SLOW ATTACK"),
                       ("2", "LEVELS AFTER A FAST ATTACK"),
                       ("7", "SUSTAIN LEVELS")):
        lines = []
        for i in pick(sec):
            end = steps[i]["on"] / 1000 - 0.03
            v = [x[i].level(max(0.15, end - 0.4), end) - r
                 for x, r in zip((model, rec), ref)]
            lines.append((steps[i]["text"], tl(i),
                          regs[i][0][0x60 + OP * 4 + 2], v[0], v[1],
                          v[1] - v[0], (v[1] - v[0]) / UNIT))
        rows(title, ("TL", "L", "model dB", "tx7 dB", "diff dB",
                     "units"), lines)

    downs = (50, 40, 30, 24, 18, 12, 9, 6, 4, 3, 2, 1, 0.5)
    for i in pick("3"):
        end = steps[i]["on"] / 1000
        t = [[x[i].when(d, True, end) for d in downs] for x in (model, rec)]
        rows("ATTACK SHAPE, %s: ms from 30 dB below the top" %
             steps[i]["text"], ("model", "tx7", "ratio"), [
                 ("%5.1f dB below" % d, 1000 * (a - t[0][2]),
                  1000 * (b - t[1][2]),
                  (b - t[1][2]) / (a - t[0][2]) if d != 30 else 1.0)
                 for d, a, b in zip(downs, *t)])

    for sec, title in (("4", "DECAY RATES, dB/s"),
                       ("5", "RATE SCALING, decay in dB/s")):
        lines = []
        for i in pick(sec):
            a, b = [x[i].slope(steps[i]["on"] / 1000) for x in (model, rec)]
            lines.append((steps[i]["text"], a, b, b / a))
        rows(title, ("model", "tx7", "ratio"), lines)

    lines = []
    for i in pick("6"):
        rising = "silent" in steps[i]["text"]
        a, b = [1000 * x[i].when(6, rising, steps[i]["on"] / 1000)
                for x in (model, rec)]
        lines.append((steps[i]["text"], a, b, b - a))
    rows("HOLD, ms until the level drops, or rises after a silent attack",
         ("model", "tx7", "tx7-model"), lines)

    hz = {}
    for i in pick("8"):
        name, where = steps[i]["text"].split(" ", 1)[1].split(", ")
        hz.setdefault(where, {})[name] = [
            x[i].pitch(0.15, 0.85) for x in (model, rec)]
    rows("DETUNE, cents from detune 0", ("model", "tx7", "tx7-model"), [
        ("%s, %s" % (where, d), *c, c[1] - c[0])
        for where, v in hz.items() for d, p in sorted(v.items(), key=lambda
                                                      e: int(e[0]))
        if d != "+0" for c in [[1200 * math.log2(a / b)
                                for a, b in zip(p, v["+0"])]]])

    lines = []
    for i in pick("9"):
        v = []
        for x in (model, rec):
            t, y = x[i].curve(0.012)
            y = y[(t > 0.2) & (t < 1.9)]
            v.append(float(np.percentile(y, 95) - np.percentile(y, 5)))
        f0 = max([w[2] for w in regs[i][2] if w[1] == 0xF0] or [0])
        lines.append((steps[i]["text"], f0, *v, v[1] / v[0]))
    rows("AMP MOD, dB between the square LFO's halves",
         ("reg F0", "model", "tx7", "ratio"), lines)
    return out


def main():
    ap = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("recording")
    ap.add_argument("--channel", type=int)
    args = ap.parse_args()
    song = mt.make_envelopes()
    steps = song.steps
    regs = registers(song)
    r = ct.Recording("tx7", args.recording, steps, args.channel)
    with ProcessPoolExecutor(WORKERS) as pool:
        played = list(pool.map(play, [
            (g, s["on"] + s["off"]) for g, s in zip(regs, steps)],
            chunksize=4))
    tune = r.spectrum(steps[0]).peak(ct.SYNC_HZ, 60)[0] / ct.SYNC_HZ
    print("%s: %d Hz, starts at %.3f s, %+.1f ppm long, pitch %+.2f cents, "
          "peak %.1f dBFS" % (args.recording, r.fs, r.start,
                              (r.scale - 1) * 1e6, 1200 * math.log2(tune),
                              ct.db(np.max(np.abs(r.x)))))
    report(steps, regs, [Tone(x, FS, f) for x, f in played], [
        Tone(r.cut(s, -PRE, (s["on"] + s["off"]) / 1000), r.fs, f * tune)
        for s, (_, f) in zip(steps, played)])


if __name__ == "__main__":
    main()
