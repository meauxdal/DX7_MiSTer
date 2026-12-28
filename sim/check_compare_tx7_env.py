#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Test tools/compare_tx7_env.py on a synthetic recording with known faults.

The recording is tx7_env.mid played by an EGS model with stage 2 one rate
too fast, 20 level units too much above total level 60, detune half an
F unit per step too strong and a different AMS 1, plus noise. The tool has to find all of that
and nothing else. This tests the tool, not the synth.

Usage: python sim/check_compare_tx7_env.py   WAV and report: sim/out/tx7cmp
"""
from concurrent.futures import ProcessPoolExecutor
import contextlib
import os
import sys
import types
import wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tools"))
import compare_tx7 as ct                        # noqa: E402
import compare_tx7_env as tool                  # noqa: E402
import make_tx7_test as mt                      # noqa: E402

OUT = os.path.join(HERE, "out", "tx7cmp")
RATE = 48000
START = 1.234
FAULTS = [("return max(SILENT, TOP - lev * 64 - tl * 16)",
           "return max(1, TOP - lev * 64 - tl * 16 + 20 * (tl > 60))"),
          ("        q = min(63, self.eg_rate[ir] +",
           "        q = min(63, self.eg_rate[ir] + (i0 & 3 == 1) +"),
          ("DETUNE_TOP = 3968, 12056", "DETUNE_TOP = 3968, 14104"),
          ("AMS_SCALE = (0, 64, 128, 256)", "AMS_SCALE = (0, 80, 128, 256)")]


def faulty():
    with open(os.path.join(HERE, "egs_model.py")) as f:
        code = f.read().split("if __name__")[0]
    for old, new in FAULTS:
        assert code.count(old) == 1, old
        code = code.replace(old, new)
    module = types.ModuleType("faulty")
    exec(code, module.__dict__)
    return module.Egs


def render(job):
    return tool.play(job, faulty())


def record(steps, played):
    end = steps[-1]["t"] / 1000 + 4 + START
    x = np.random.default_rng(1).standard_normal(int(end * RATE)) * 5e-5
    for s, (y, _) in zip(steps, played):
        t0 = START + s["t"] / 1000 - tool.PRE
        k = np.arange(int(np.ceil(t0 * RATE)),
                      int((t0 + len(y) / tool.FS) * RATE))
        x[k] += 0.27 * np.interp((k / RATE - t0) * tool.FS,
                                 np.arange(len(y)), y)
    path = os.path.join(OUT, "env.wav")
    v = np.round(x * 2 ** 23).astype("<i4")
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(3)
        w.setframerate(RATE)
        w.writeframes(v.view(np.uint8).reshape(-1, 4)[:, :3].tobytes())
    return path


def main():
    os.makedirs(OUT, exist_ok=True)
    steps = mt.make_envelopes().steps
    regs = tool.registers(mt.make_envelopes())
    jobs = [(r, s["on"] + s["off"]) for r, s in zip(regs, steps)]
    with ProcessPoolExecutor(tool.WORKERS) as pool:
        good = pool.map(tool.play, jobs, chunksize=4)
        bad = list(pool.map(render, jobs, chunksize=4))
        good = list(good)
    rec = ct.Recording("dry", record(steps, bad), steps)
    with open(os.path.join(OUT, "env.txt"), "w") as f, \
            contextlib.redirect_stdout(f):
        res = tool.report(steps, regs, [
            tool.Tone(x, tool.FS, hz) for x, hz in good], [
            tool.Tone(rec.cut(s, -tool.PRE, (s["on"] + s["off"]) / 1000),
                      rec.fs, hz) for s, (_, hz) in zip(steps, good)])

    failed = 0

    def check(title, column, want, tol, keep=lambda row: True):
        nonlocal failed
        got = [r for t, lines in res.items() if t.startswith(title)
               for r in lines if keep(r)]
        assert got, title
        worst = max(got, key=lambda r: abs(r[column] - want) if
                    r[column] == r[column] else 1e9)
        ok = abs(worst[column] - want) <= tol
        failed += not ok
        print("%-5s%-34s%3d values, want %7.3f, worst %8.3f (%s)" % (
            "ok" if ok else "FAIL", title[:34], len(got), want,
            worst[column], worst[0].strip()))

    # Where a level ends depends on the steps before it, so the faults move
    # single levels by more than 20. The middle one shows the 20.
    for title in ("LEVELS AFTER A SLOW", "LEVELS AFTER A FAST"):
        check(title, 6, 0, 2, lambda r: r[1] <= 60)
        got = np.median([r[6] for t, v in res.items() if t.startswith(title)
                         for r in v if 60 < r[1] < 155])
        ok = abs(got - 20) < 8
        failed += not ok
        print("%-5s%-34s median %.1f, want 20" % (
            "ok" if ok else "FAIL", title, got))
    check("SUSTAIN", 6, 0, 12, lambda r: r[2] < 40)
    for q in (16, 20, 24, 28):
        check("ATTACK SHAPE, attack q %d, level 99" % q, 3, 1, 0.004,
              lambda r: float(r[0].split()[0]) < 12)
    # One rate faster: 5/4, 6/5, 7/6 or 8/7 of the speed
    for k in range(4):
        check("DECAY RATES", 3, (5 + k) / (4 + k), 0.006,
              lambda r: r[1] > 1 and int(r[0].split()[-1]) % 4 == k)
    check("RATE SCALING", 3, 1.2, 0.07)
    check("DETUNE", 3, 3.5 * 1200 / 1024, 1.3, lambda r: "+7" in r[0])
    check("DETUNE", 3, -3.5 * 1200 / 1024, 1.3, lambda r: "-7" in r[0])
    check("AMP MOD", 4, 1, 0.005, lambda r: "AMS 1" not in r[0])
    check("AMP MOD", 4, 80 / 64, 0.02, lambda r: "AMS 1" in r[0])
    if failed:
        sys.exit("FAIL: %d" % failed)
    print("PASS")


if __name__ == "__main__":
    main()
