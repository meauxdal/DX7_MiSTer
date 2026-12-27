#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Summarize a tx7_env6 recording at 1 ms resolution.

Usage: python tools/summarize_tx7_env6.py refs/tx7-env6.aif

A single silent stage that sounds and a double that sounds late both mean
that the voice reset left the level at zero. Counts that by release rate,
lists the onsets and compares adjacent repeats. Times are relative to the
median marker. compare_tx7_env3.py --env6 gives the plain 5 ms list.
"""
import collections
import math
import re
import subprocess
import sys

import numpy as np

from make_tx7_test import hz, make_reset_pulses, rate

SR, HOP, WIN = 48000, 48, 144


def envelope(x, note):
    kernel = np.hanning(WIN) * np.exp(-2j * np.pi * hz(note) * np.arange(WIN) / SR)
    frames = np.lib.stride_tricks.sliding_window_view(x, WIN)[::HOP]
    return np.concatenate([np.abs(frames[i:i + 20000] @ kernel)
                           for i in range(0, len(frames), 20000)])


def onset(e, lo, hi, threshold):
    hits = np.flatnonzero(e[lo:hi] > threshold)
    return lo + hits[0] if len(hits) else None


def wilson(k, n, z=1.96):
    """95% interval of a proportion, in percent."""
    mid = (k + z * z / 2) / (n + z * z)
    half = z * math.sqrt(k * (n - k) / n + z * z / 4) / (n + z * z)
    return 100 * (mid - half), 100 * (mid + half)


def main():
    if len(sys.argv) != 2 or sys.argv[1].startswith("-"):
        sys.exit(__doc__)
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", sys.argv[1],
                                   "-ar", str(SR), "-ac", "1", "-f", "f32le", "-"])
    x = np.frombuffer(raw, "<f4")
    steps = make_reset_pulses(high=True).steps
    tone, mark = envelope(x, 84), envelope(x, 72)
    start = np.argmax(tone > tone.max() / 2)
    level = np.median(tone[start + 100:start + 400])
    t0, t1 = steps[0]["t"], steps[-1]["t"]
    a = onset(tone, 0, len(tone), level / 2)
    b = onset(tone, a + t1 - t0 - 200, a + t1 - t0 + 300, level / 2)
    if b is None:
        sys.exit("Missing closing sync tone")
    scale = (b - a) / (t1 - t0)

    def when(s):
        return a + (s["t"] - t0) * scale

    late = []
    for s in steps:
        if s["notes"] == [72]:
            p = round(when(s))
            hit = onset(mark, p - 40, p + 80, np.percentile(mark, 99.5) / 2)
            if hit is None:
                sys.exit("Marker missing or mistimed")
            late.append(hit - when(s))
    base = np.median(late)
    lo, hi = np.percentile(late, [5, 95]) - base
    print(f"{len(late)} markers, jitter {lo:+.1f} to {hi:+.1f} ms (5th to 95th percentile)")

    trials = []
    for s in steps:
        if s["on"] != 1500:
            continue
        p = round(when(s) + base)
        hit = onset(tone, p - 15, p + 1500, level / 10)
        ms = None if hit is None else int(hit - p)
        attack, release = map(int, re.search(r"q(\d+), release (\d+)", s["section"]).groups())
        double = "L2" in s["text"]
        zero = ms is not None and (not double or ms > 600)
        trials.append((attack, release, double, ms, zero, s["text"]))

    q_of = {rate(q): q for q in range(64)}
    print("\nAttack  Release  At zero: single double  both   95% interval")
    for cond in sorted({t[:2] for t in trials}):
        one, two = ([t[4] for t in trials if t[:3] == (*cond, d)] for d in (False, True))
        k, n = sum(one + two), len(one + two)
        low, high = wilson(k, n)
        print(f"q{cond[0]:<6} q{q_of[cond[1]]:<7} {sum(one):8}/{len(one)} {sum(two):3}/{len(two)}"
              f" {k:4}/{n}  {low:3.0f}-{high:.0f}%")
    for d, name in ((False, "Single"), (True, "Double")):
        print(f"\n{name}, onsets in ms (count)")
        count = collections.Counter(t[3] for t in trials if t[2] == d and t[3] is not None)
        print(" ".join(f"{v}({c})" for v, c in sorted(count.items())))

    pairs = [(p, q) for p, q in zip(trials, trials[1:]) if "(A)" in p[5]
             and (p[0] == 63 or q_of[p[1]] >= 57)]
    print(f"\nAdjacent repeats, release q57 and up or attack q63: "
          f"{sum(p[4] == q[4] for p, q in pairs)} of {len(pairs)} agree")


if __name__ == "__main__":
    main()
