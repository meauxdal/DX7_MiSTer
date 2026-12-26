#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Test tools/compare_tx7.py on synthetic recordings with known faults.

Renders tx7_test.mid's steps with the OPS arithmetic of ops_model.py, the
DAC's float format and the IC54 circuit, images included:

  tx7   96 kHz, 24 bit, stereo: the TX7's extra poles, a detuned crystal, a
        recorder clock error, filter corners off by 3%, noise and hum, one
        bit more modulation, feedback without the COM attenuation, and MIDI
        latency
  core  48 kHz, 16 bit, mono: our models as they are, filter on
  dry   48 kHz, 16 bit: the same without the filter

and requires the tool to find each of them. Note levels and pitches come
from formulas (checked against the v1.8 firmware on the Python board), the
envelopes are ideal and the factory voices are only stand-ins, so this
tests the tool and not the synth.

Usage: python sim/check_compare_tx7.py      WAVs and report: sim/out/tx7cmp
"""
from concurrent.futures import ProcessPoolExecutor
import contextlib
import math
import os
import random
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tools"))
import compare_tx7 as ct                        # noqa: E402
from compare_tx7 import COMLOG, OPS_RATE, dac_out as encode     # noqa: E402
from compare_tx7 import operator_out as op      # noqa: E402
from make_tx7_test import make_test             # noqa: E402
from ops_model import Ops                       # noqa: E402

OUT = os.path.join(HERE, "out", "tx7cmp")
COUNT = {16: 1, 5: 3, 22: 4, 31: 5, 32: 6}

TX7 = dict(kind="tx7", fs=96000, bits=24, start=4.321, clock=-40e-6,
           crystal=300e-6, corner=1.03, gain=0.35, noise=-88, hum=-80,
           mod_bits=1, fb_octaves=COMLOG[5] / 16, jitter=2)
CORE = dict(kind="core", fs=48000, bits=16, start=1.5, clock=5e-6,
            crystal=0, corner=1, gain=0.5, noise=-94, hum=None,
            mod_bits=0, fb_octaves=0, jitter=1)
DRY = dict(CORE, kind="dry", start=0.7)


def check_ops():
    """The tool's array version of the OPS against ops_model.py."""
    ops = Ops()
    f, ec, kon = [0] * 96, [0] * 96, [0] * 96
    # Carrier (operator 1) and modulator (operator 2) in algorithm 16
    ops.areg = [15 << 3] * 16
    f[64], f[80] = 9800, 9300
    ec[64], ec[80] = 3100, 3500
    n = 3000
    want = []
    for _ in range(n):
        ops.run_sample(f, ec, kon)
        want.append((ops.outbuf[0], ops.dac(ops.outbuf[0])[2]))
    k = np.arange(n)
    phase = [(k * int(((2048 + ct.EXP[v & 1023]) << (v >> 10)) >> 5)
              & 0x3FFFFF) >> 10 for v in (f[64], f[80])]
    y = op(phase[1] + op(phase[0], ec[64]), ec[80])
    # An operator 1 output leaves at the start of the next sample
    return want[1:] == list(zip(y[:-1].tolist(), encode(y)[:-1].tolist()))


def voice(s, note, n, cfg, rnd):
    v = s["voice"]
    alone = v[134] == 31 and v[16]
    o = 0 if alone else 105
    ratio = v[o + 18] * (1 + v[o + 19] / 100)
    if s["section"][0] == "6":
        ratio = 1
    f = round(9419 + (note - 69) * 1024 / 12 + 1024 * math.log2(ratio))
    inc = int(((2048 + ct.EXP[f & 1023]) << (f >> 10)) >> 5)
    start = rnd.randrange(1 << 22) if len(set(s["notes"])) < len(
        s["notes"]) else 0
    k = np.arange(n)
    phase = (start + inc * k & 0x3FFFFF) >> 10

    def ec(level):
        return 4095 - 16 * (2 * (99 - level) + 15)

    if s["section"][0] == "6":                  # stand-in: decaying sine
        return op(phase, np.maximum(ec(95) - k * 600 // n, 0))
    if s["section"].startswith("3"):
        # Rate 16 after the attack's hold (22 units at rate 99's step)
        step = 384 / 2 ** 18
        return op(phase, np.maximum(ec(99) - (k * step).astype(int), 16))
    com = COMLOG[COUNT[v[134] + 1] - 1] << 4
    if alone:
        if not v[135]:
            return op(phase, ec(99) - com)
        # Float feedback; the phase it adds is what is under test
        a = 2 ** ((ec(99) - com - 4095) / 256) * 16383
        c = a * 2 ** cfg["fb_octaves"] / 2 ** (9 - v[135]) / 4096
        y1, y2, out = 0.0, 0.0, []
        w = 2 * math.pi
        for p in phase.tolist():
            y1, y2 = math.sin(w * (p / 4096 + c * (y1 + y2))), y1
            out.append(y1)
        return np.round(a * np.array(out)).astype(int)
    mod = 0
    if v[100]:                                   # operator 2
        mod = op(phase, ec(v[100])) << cfg["mod_bits"]
    return op(phase + mod, ec(v[121]) - com)


def respond(cfg, f):
    h = np.ones(len(f), complex)
    if cfg["kind"] != "dry":
        h *= np.array([ct.analog(2j * math.pi * v / cfg["corner"])
                       for v in f])
    if cfg["kind"] == "tx7":
        for t in ct.TX7_POLES:
            h /= 1 + 2j * math.pi * f * t
    return h


def render(cfg):
    """Write the recording; each step is filtered and resampled exactly."""
    rnd = random.Random(5)
    gen = np.random.default_rng(5)
    steps = make_test(open(os.path.join(HERE, "..", "rom", "DX7-ROM1A.syx"),
                           "rb").read()).steps
    rate = OPS_RATE * (1 + cfg["crystal"])
    fs = cfg["fs"]
    end = steps[-1]["t"] + 2000
    x = np.zeros(round((cfg["start"] + end / 1000 + 1) * fs))
    # The response on a grid; the phase is smooth enough to interpolate
    grid = np.arange(0, fs / 2 + 30, 20.0)
    resp = respond(cfg, grid)
    for s in steps:
        n = round(s["on"] / 1000 * rate)
        y = sum(encode(voice(s, note, n, cfg, rnd)) for note in s["notes"])
        # Pad to a length that is a whole number of recorder samples. The
        # spectrum of the samples repeats; those copies are the images.
        # (Recorder and sequencer are taken to disagree by "clock".)
        pad = np.arange(n + 2000, n + 6000)
        m = pad * fs / rate
        i = int(np.argmin(abs(m - np.round(m))))
        n, m = int(pad[i]), int(round(m[i]))
        full = np.fft.fft(y, n)
        k = np.arange(m // 2 + 1)
        f = k * fs / m
        h = np.interp(f, grid, resp.real) + 1j * np.interp(
            f, grid, resp.imag)
        z = np.fft.irfft(full[k % n] * h, m) * m / n
        late = 0.003 + rnd.random() * cfg["jitter"] / 1000
        at = round((cfg["start"] + (s["t"] / 1000 + late) *
                    (1 + cfg["clock"])) * fs)
        x[at:at + m] += z
    x *= cfg["gain"] / 16384
    # 16 voices share the headroom in the hardware
    x *= 0.5
    x += gen.standard_normal(len(x)) * 10 ** (cfg["noise"] / 20)
    if cfg["hum"]:
        x += 10 ** (cfg["hum"] / 20) * np.sin(
            2 * np.pi * 60 * np.arange(len(x)) / fs)
    top = 2 ** (cfg["bits"] - 1)
    v = np.clip(np.round(x * top), -top, top - 1).astype("<i4")
    if cfg["kind"] == "tx7":                    # noise on the other side
        v = np.stack([gen.integers(-50, 50, len(v)).astype("<i4"), v], 1)
    chans = 1 if v.ndim == 1 else 2
    size = cfg["bits"] // 8
    b = v.reshape(-1).view(np.uint8).reshape(-1, 4)[:, :size].tobytes()
    path = os.path.join(OUT, cfg["kind"] + ".wav")
    with open(path, "wb") as out:
        out.write(b"RIFF" + (36 + len(b)).to_bytes(4, "little") +
                  b"WAVEfmt " + (16).to_bytes(4, "little") + b"".join(
            q.to_bytes(w, "little") for q, w in (
                (1, 2), (chans, 2), (fs, 4), (fs * chans * size, 4),
                (chans * size, 2), (cfg["bits"], 2))) +
            b"data" + len(b).to_bytes(4, "little") + b)
    return path


def analyse(cfg):
    path = render(cfg)
    steps = make_test(open(os.path.join(HERE, "..", "rom", "DX7-ROM1A.syx"),
                           "rb").read()).steps
    text = os.path.join(OUT, cfg["kind"] + ".txt")
    with open(text, "w") as f, contextlib.redirect_stdout(f):
        rec = ct.Recording(cfg["kind"], path, steps)
        rep = ct.Report([rec], steps)
        rep.run()
    return cfg["kind"], dict(start=rec.start, scale=rec.scale, tune=rec.tune,
                             channel=rec.channel), rep.results


def main():
    os.makedirs(OUT, exist_ok=True)
    bad = []

    def check(kind, what, got, want, tol):
        ok = got is not None and abs(got - want) <= tol
        print("%-5s%-5s%-46s%10s  want %9.3f +- %g" % (
            "ok" if ok else "FAIL", kind, what,
            "-" if got is None else "%.3f" % got, want, tol))
        if not ok:
            bad.append(what)

    check("ops", "array OPS equals ops_model.py", int(check_ops()), 1, 0)
    with ProcessPoolExecutor(3) as pool:
        done = list(pool.map(analyse, (TX7, CORE, DRY)))
    for (kind, rec, res), cfg in zip(done, (TX7, CORE, DRY)):
        def each(title, tol, want=None, lines=slice(None)):
            for label, model, (v,) in res[title][lines]:
                check(kind, "%s: %s" % (title.lower()[:24], label), v,
                      model if want is None else want, tol)

        check(kind, "start, s", rec["start"], cfg["start"] + 0.004, 0.003)
        check(kind, "clock, ppm", (rec["scale"] - 1) * 1e6,
              cfg["clock"] * 1e6, 8)
        check(kind, "pitch, ppm", (rec["tune"] - 1) * 1e6,
              cfg["crystal"] * 1e6, 3)
        if kind == "tx7":
            check(kind, "channel", rec["channel"], 2, 0)
        rows = res["RESPONSE"]
        for label, model, (v,) in rows:
            f = float(label.split()[0])
            if f > cfg["fs"] * 0.49:
                check(kind, "out of range: " + label, int(v is None), 1, 0)
                continue
            if kind == "dry":
                want = 0.0
            else:
                h = [ct.db(ct.analog(2j * math.pi * q / cfg["corner"]))
                     for q in (f, 1046.5)]
                want = h[0] - h[1]
            check(kind, "response: " + label, v, want, 0.05)
        noise = res["NOISE FLOOR"][1][2][0]
        # A sine with the noise's power reads 3 dB more
        want = 3.01 + 10 * math.log10(
            (10 ** (cfg["noise"] / 10) + 4 ** (1 - cfg["bits"]) / 12) *
            19700 / (cfg["fs"] / 2))
        if kind == "tx7":                       # the poles lift it
            f = np.linspace(300, 20000, 2000)
            want += 10 * math.log10(np.mean(ct.tx7_poles(f) ** 2))
        check(kind, "noise floor, dBFS", noise, want, 0.5)
        if kind == "tx7":
            for label, _, (v,) in res["IMAGES"]:
                f = float(label.split()[0])
                if f < 32000:
                    check(kind, "images: " + label, v, ct.db(ct.analog(
                        2j * math.pi * f / cfg["corner"])), 0.4)
        elif "IMAGES" in res:
            check(kind, "no images at 48 kHz", 1, 0, 0)
        each("SLOW DECAY", 0.02, lines=slice(0, 1))
        each("distance from the straight line", 0.3, lines=slice(0, 9))
        each("DIFFERENT NOTES", 0.05)
        each("furthest note", 0.1)
        each("OPERATOR LEVEL", 0.05)
        each("ONE CARRIER", 0.05)
        for title, want, few in (
                ("modulation depth against the model", cfg["mod_bits"], 5),
                ("feedback against the model", cfg["fb_octaves"], 3)):
            rows = [r for r in res[title] if r[2][0] is not None]
            check(kind, title[:20] + ", steps fitted", len(rows), 7, 7 - few)
            for label, _, (v,) in rows:
                # Feedback 7 with 2.56 octaves on top is mostly noise
                if want < 2 or label != "feedback 7":
                    check(kind, title[:10] + ": " + label, v, want, 0.1)
    if bad:
        sys.exit("FAIL: %d checks" % len(bad))
    print("PASS")


if __name__ == "__main__":
    main()
