#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
"""Replay the silent stages of tx7_env2.mid through the DX7 and EGS models.

Run with python sim/check_silent_stages.py (about 20 seconds). The CPU
gets shortened note and release waits. Restore the full waits for the EGS,
including the firmware's intervening voice resets and pre-note key-offs.
Use --full to run both models for the full duration of the excerpt.
This checks release history, not cycle-accurate alignment with a recording.
"""
import argparse

from check_tx7_firmware import Dx7, dump
from check_tx7_midi import E_HZ, FS
from egs_model import Egs
from make_tx7_test import make_stages


def replay(full):
    dx, e = Dx7(), Egs()
    dx.send(bytes([0xB0, 126, 1]), 0.2)
    steps = make_stages().steps
    first = next(i for i, s in enumerate(steps) if s["section"] == "4 Silent stages")
    # Include the preceding note to establish the level at release.
    for st in steps[first - 1:first + 12]:
        start = dx.b.cpu.cycles
        pos = len(dx.b.egs_log)
        data = dump(st["voice"])
        dx.send(data, 0.250 - len(data) / 3125)
        assert bytes(dx.edit()) == bytes(st["voice"])
        note = st["notes"][0]
        dx.send(bytes([0x90, note, st["velocity"]]),
                st["on"] / 1000 - 3 / 3125 if full else 0.04)
        off = dx.b.cpu.cycles
        dx.send(bytes([0x80, note, 64]),
                st["off"] / 1000 - 3 / 3125 if full else 0.04)
        actions = []
        for cycle, addr, value in dx.b.egs_log[pos:]:
            t = ((cycle - start) / E_HZ if full or cycle < off else
                 0.250 + st["on"] / 1000 + (cycle - off) / E_HZ)
            if addr == 0xF1 and value & 1 and t >= 0.25:
                assert value == 1, "expected mono voice 1"
            actions.append((round(t * FS), addr, value))
        end = round((250 + st["on"] + st["off"]) * FS / 1000)
        k, key, heard = 0, None, None
        # A write in the last half sample can round to the next boundary.
        # Latch it before the next dump without advancing the EGS twice.
        for n in range(end + 1):
            while k < len(actions) and actions[k][0] <= n:
                _, addr, value = actions[k]
                if addr == 0xF1 and value == 1 and n >= FS / 4:
                    key = n
                e.write(addr, value)
                k += 1
            if n == end:
                break
            e.slot(80)  # operator 1, voice 1
            if key is not None and heard is None and e.gate[0] and e.ec[80] > 3200:
                heard = round((n - key) * 1000 / FS)
            e.n = (e.n + 1) & 0x3FFF
        assert key is not None, ("missing key-on", st["text"])
        assert not e.gate[0], ("missing key-off", st["text"])
        assert k == len(actions), (st["text"], end, actions[k:])
        if st["section"] == "4 Silent stages":
            yield st["text"], heard


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true")
    # At 5 ms resolution, first sustained tone above -20 dB relative to sync.
    tx7 = [0, None, 0, 0, 0, 1220, 225, None, None, None, 0, 1265]
    rows = list(replay(parser.parse_args().full))
    assert len(rows) == len(tx7)
    print("Onset in ms, None means silent during the note")
    for (text, onset), ref in zip(rows, tx7):
        print(f"{text:39} model {str(onset):>4}  TX7 {str(ref):>4}")
    for base in (0, 6):
        onset = [o for _, o in rows[base:base + 6]]
        assert onset[0] is not None and onset[0] < 300
        assert onset[1] is None
        assert onset[4] is not None and onset[4] < 20
        assert onset[5] is not None and 1200 <= onset[5] <= 1350
    print("PASS: pre-note key-offs preserve the slow second-stage delays")


if __name__ == "__main__":
    main()
