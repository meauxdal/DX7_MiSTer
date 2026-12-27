#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Measure silent attacks in recordings of tx7_env3 through tx7_env6.

Usage: python tools/compare_tx7_env3.py [--env4 | --env5 | --env6 | --part N] tx7.wav [core.wav ...]
Keep the opening and closing sync notes. FFmpeg decodes each WAV or AIFF.
"""
import argparse
import subprocess

import numpy as np

from make_tx7_test import hz, make_reset_pulses, make_silent_attacks


def read(path):
    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", path, "-ar", "12000", "-ac", "2",
        "-f", "f32le", "-"])
    audio = np.frombuffer(raw, "<f4").reshape(-1, 2)
    return audio[:, np.argmax(np.sum(audio ** 2, axis=0))]


def envelope(x, note):
    # One bin per 5 ms. Use the octave-down markers for alignment even
    # when the synth misses every silent-stage attack.
    frames = x[:len(x) // 60 * 60].reshape(-1, 60)
    kernel = np.hanning(60) * np.exp(-2j * np.pi * hz(note) * np.arange(60) / 12000)
    return np.abs(frames @ kernel)


def measure(x, steps):
    tone, mark = (envelope(x, n) for n in (84, 72))
    times = np.array([s["t"] / 5 for s in steps])
    markers = [i for i, s in enumerate(steps) if s["notes"] == [72]]
    # Search for the marker train. Allow trimming before the opening tone.
    shifts = np.arange(-int(times[0]), len(tone) - int(times[-1]) - 180)
    if not len(shifts):
        raise ValueError("Recording too short for both sync tones")
    score = np.zeros(len(shifts))
    for i in markers:
        j = shifts + round(times[i])
        score += mark[j + 35] - (mark[j - 20] + mark[j + 100]) / 2
    shift = shifts[score.argmax()]
    if score.max() <= 0:
        raise ValueError("Missing octave-down markers")

    def sync(t):
        j = round(t + shift)
        level = np.median(tone[j + 50:j + 150])
        left = max(0, j - 60)
        rise = np.flatnonzero(tone[left:j + 50] > level / 2)
        if not len(rise) or level < tone.max() / 4:
            raise ValueError("Missing sync tone")
        return left + rise[0], level

    a, level = sync(times[0])
    b, _ = sync(times[-1])
    scale = (b - a) / (times[-1] - times[0])
    bins = np.rint(a + scale * (times - times[0])).astype(int)
    if any(np.median(mark[j + 10:j + 55]) < level / 4 for j in bins[markers]):
        raise ValueError("Marker missing or mistimed. Check SysEx and playback timing.")
    result = []
    for s, j in zip(steps, bins):
        if s["on"] != 1500:
            continue
        loud = tone[j - 5:j + 300] > level / 10
        # 15 ms over threshold rejects brief transients. A release tail
        # already above threshold is ambiguous at the 80 ms spacing.
        hits = np.flatnonzero(loud[:-2] & loud[1:-1] & loud[2:])
        if np.all(loud[:6]):
            result.append("ringing")
        elif np.any(hits >= 5):
            result.append(str(5 * (hits[hits >= 5][0] - 5)))
        else:
            result.append("silent")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recordings", nargs="+")
    songs = parser.add_mutually_exclusive_group()
    songs.add_argument("--env4", action="store_true", help="measure the reset pulse sequence")
    songs.add_argument("--env5", action="store_true", help="measure the release increment sweep")
    songs.add_argument("--env6", action="store_true", help="measure the full high-rate sweep")
    songs.add_argument("--part", type=int, choices=range(1, 9), help="measure one env6 part")
    args = parser.parse_args()
    if args.env6 or args.part:
        song = make_reset_pulses(high=True, part=args.part)
    elif args.env4 or args.env5:
        song = make_reset_pulses(sweep=args.env5)
    else:
        song = make_silent_attacks()
    steps = song.steps
    columns = [measure(read(p), steps) for p in args.recordings]
    print("Onset (ms), -20 dB relative to sync", *args.recordings, sep="\t")
    labels = [s["section"] + " / " + s["text"] for s in steps if s["on"] == 1500]
    for row in zip(labels, *columns):
        print(*row, sep="\t")


if __name__ == "__main__":
    main()
