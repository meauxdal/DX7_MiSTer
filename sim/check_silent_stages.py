#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
"""Replay silent stages from tx7_env2.mid through tx7_env4.mid on the DX7.

The CPU gets shortened note and release waits unless --full is set.
The EGS always gets the original spacing, including intervening voice
resets and pre-note key-offs. Phase is relative to the first dump.
"""
import argparse

from check_tx7_firmware import Dx7
from check_tx7_midi import E_HZ, FS
from egs_model import Egs, inc
from make_tx7_test import make_reset_pulses, make_silent_attacks, make_stages


def trace(sequence, full):
    song = {2: make_stages, 3: make_silent_attacks, 4: make_reset_pulses}[sequence]()
    steps = song.steps
    if sequence == 2:
        first = next(i for i, s in enumerate(steps) if s["section"] == "4 Silent stages")
        steps = steps[first - 1:first + 12]  # establish the preceding release
    dx = Dx7()
    dx.send(bytes([0xB0, 126, 1]), 0.2)
    # Use the MIDI events: consecutive identical voices can include a dump.
    dumps = [(t, data) for t, data in song.events if data[0] == 0xF0]
    origin = max(t for t, _ in dumps if t < steps[0]["t"])
    start = origin
    for st in steps:
        pos = len(dx.b.egs_log)
        begin = dx.b.cpu.cycles
        loads = [(t, data) for t, data in dumps if start <= t < st["t"]]
        assert (loads[0][0] if loads else st["t"]) == start
        for i, (t, data) in enumerate(loads):
            until = loads[i + 1][0] if i + 1 < len(loads) else st["t"]
            dx.send(data, (until - t) / 1000 - len(data) / 3125)
            assert bytes(dx.edit()) == data[6:-2]
        assert bytes(dx.edit()) == bytes(st["voice"])
        note, = st["notes"]
        dx.send(bytes([0x90, note, st["velocity"]]),
                st["on"] / 1000 - 3 / 3125 if full else 0.04)
        off = dx.b.cpu.cycles
        dx.send(bytes([0x80, note, 64]),
                st["off"] / 1000 - 3 / 3125 if full else 0.04)
        actions = []
        for cycle, addr, value in dx.b.egs_log[pos:]:
            t = ((start - origin) / 1000 + (cycle - begin) / E_HZ
                 if full or cycle < off else
                 (st["t"] + st["on"] - origin) / 1000 + (cycle - off) / E_HZ)
            if addr == 0xF1 and value & 1 and t >= (st["t"] - origin) / 1000:
                assert value == 1, "expected mono voice 1"
            actions.append((round(t * FS), addr, value))
        start = st["t"] + st["on"] + st["off"]
        key_time = round((st["t"] - origin) * FS / 1000)
        yield st, key_time, round((start - origin) * FS / 1000), actions


def pulse_phases(rows):
    """Counter offsets that put a slow L1 tick inside a fast-release reload."""
    e = Egs()
    for st, start, _, actions in rows:
        pulse = None
        for t, addr, value in actions:
            if t < start and addr == 0xF1 and value == 1:
                pulse = t
            if addr == 0xF1 and value == 2 and pulse is not None:
                if st["text"].startswith("second") and e.eg_rate[23] == 63:
                    q = e.eg_rate[20]
                    assert q in (12, 16) and not e.rate_scale[5]
                    period = 1 << (12 - q // 4)
                    offsets = [p for p in range(period)
                               if any(inc(q, p + n) for n in range(pulse, t))]
                    print(f"q{q} {st['text']}: {offsets} modulo {period}")
                    yield from offsets
                pulse = None
            e.write(addr, value)


# Sync plateau ~3840. 20 dB is about 850 Q8 units.
THRESHOLD = 2990


def replay(rows, phase, model=Egs):
    e = model()
    n = 0
    for st, start, end, actions in rows:
        key = heard = level = None
        for stop, addr, value in [*actions, (end, None, None)]:
            while n < stop:
                e.n = (phase + n) & 0x3FFF
                e.slot(80)  # operator 1, mono voice 1
                if key is not None and heard is None and e.gate[0] and e.ec[80] > THRESHOLD:
                    heard = round((n - key) * 1000 / FS)
                n += 1
                stage = e.stage[80]
                if stage == 4 or (stage == 3 and e.gate[0]):
                    n = stop  # finished or sustaining until the next write
                elif not e.rate_scale[5] and not e.run_on[80]:
                    # Below q48, inc() is zero off this sample grid.
                    q = e.eg_rate[20 + stage]
                    mask = (1 << max(0, 11 - q // 4)) - 1
                    n = min(stop, n + ((-phase - n) & mask))
            if addr is None:
                break
            if addr == 0xF1 and value == 1 and stop >= start:
                assert key is None, ("extra key-on", st["text"])
                key, level = stop, e.level[80]
                if level > THRESHOLD:
                    heard = "tail"
            e.write(addr, value)
        assert key is not None and not e.gate[0], st["text"]
        assert n == end, ("write after step", st["text"], n, end)
        yield level, heard


# Physical TX7 onsets in 5 ms bins. None = no sustained tone during the
# gate. "tail" = already above -20 dB at the retrigger, onset ambiguous.
ENV2 = [0, None, 0, 0, 0, 1220, 225, None, None, None, 0, 1265]
ENV3 = [
    0, 0, 0, 250, None, 0, 0, 0, 0, 0, 50, 0, 0, 0, None,
    0, 0, 0, 15, 0, 0, 0, 0, 0, 0,
    # First/second at 80, 850, 850 reload, 2000, 2000 reload.
    0, 60, 0, 0, 0, 0, 0, 0, 0, 0,                  # q12 R99
    0, 0, 0, 0, 0, 0, 35, 0, 0, 0,                  # q16 R99
    145, "tail", 145, 165, 160, None, 160, 155, 165, None,
    None, 75, 80, 75, 75, None, 80, 80, None, None,
]


class ReleaseFloor(Egs):
    def stage_target(self, stage, lev, tl):
        value = super().stage_target(stage, lev, tl)
        return max(16, value) if stage == 3 else value


class CommonFloor(Egs):
    def stage_target(self, stage, lev, tl):
        return max(16, super().stage_target(stage, lev, tl))


class CancelPending(Egs):
    """Try returning to idle if key-off precedes the first attack tick."""
    def __init__(self):
        super().__init__()
        self.pending = [False] * 96

    def cancel(self, op):
        return True

    def slot(self, s):
        op = s >> 4
        assert not self.rate_scale[op]  # these probes use unscaled rates
        if self.on_req[s]:
            self.pending[s] = self.stage[s] == 4
        if self.off_req[s]:
            if self.pending[s] and self.cancel(op):
                self.off_req[s] = False
                self.stage[s] = 4
            self.pending[s] = False
        if self.pending[s] and inc(self.eg_rate[4 * op], self.n):
            self.pending[s] = False
        super().slot(s)


class CancelOnTick(CancelPending):
    """Only cancel when the release clock ticks on the key-off sample."""
    def cancel(self, op):
        return inc(self.eg_rate[4 * op + 3], self.n) != 0


def summary(values):
    times = [v for v in values if isinstance(v, int)]
    parts = []
    if times:
        lo, hi = min(times), max(times)
        parts.append(str(lo) if lo == hi else f"{lo}-{hi}")
    if None in values:
        parts.append(f"{values.count(None)} silent")
    if "tail" in values:
        parts.append(f"{values.count('tail')} tail")
    return ", ".join(parts)


def report(rows, sequence, phases, model):
    probes = ([i for i, (st, *_) in enumerate(rows) if st["on"] == 1500]
              if sequence != 2 else list(range(1, len(rows))))
    refs = {2: ENV2, 3: ENV3, 4: ["?"] * 24}[sequence]
    assert len(probes) == len(refs)
    runs = [list(replay(rows, phase, model)) for phase in phases]
    print(f"\n{model.__name__}, {len(phases)} phases. Onset in ms")
    print(f"{'Probe':46} {'Level at key':>14}  {'Model':22} TX7")
    for i, ref in zip(probes, refs):
        st = rows[i][0]
        label = st["text"]
        if sequence == 4:
            label = st["section"] + " / " + label
        elif st["section"].startswith("2 "):
            label = st["section"][2:] + " / " + label
        levels, onsets = zip(*(r[i] for r in runs))
        print(f"{label:46} {summary(levels):>14}  {summary(onsets):22} "
              f"{'silent' if ref is None else ref}")
    if sequence == 2 and model is Egs:
        # The original regression uses phase zero. Other offsets can put
        # an extra L1 tick inside the voice reset.
        for base in (0, 6):
            onset = [runs[0][i][1] for i in probes[base:base + 6]]
            assert onset[0] is not None and onset[0] < 300
            assert onset[1] is None
            assert onset[4] is not None and onset[4] < 20
            assert onset[5] is not None and 1200 <= onset[5] <= 1350
        print("PASS: phase zero preserves the slow second-stage delays")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="also run full waits on the CPU")
    songs = parser.add_mutually_exclusive_group()
    songs.add_argument("--env3", dest="sequence", action="store_const", const=3, default=2,
                       help="use the sweep and pairs instead of env2")
    songs.add_argument("--env4", dest="sequence", action="store_const", const=4,
                       help="predict the reset pulse trials")
    parser.add_argument("--cancel", action="store_true",
                        help="compare two ways to cancel attacks before the first tick")
    parser.add_argument("--compare", action="store_true", help="also try experimental target floors")
    parser.add_argument("--phases", type=int, default=1, help="number of EGS counter offsets")
    parser.add_argument("--pulse-phases", action="store_true",
                        help="include offsets that tick during env3 fast-release reloads")
    args = parser.parse_args()
    if args.pulse_phases and args.sequence != 3:
        parser.error("--pulse-phases needs --env3")
    if not 1 <= args.phases <= 16384:
        parser.error("phases must be in 1..16384")
    # Odd stride samples the low bits too, including all four fast-rate phases.
    phases = [(i * 6331) & 0x3FFF for i in range(args.phases)]
    rows = list(trace(args.sequence, args.full))
    if args.pulse_phases:
        phases = list(dict.fromkeys([*phases, *pulse_phases(rows)]))
    report(rows, args.sequence, phases, Egs)
    if args.cancel:
        for model in (CancelPending, CancelOnTick):
            report(rows, args.sequence, phases, model)
    if args.compare:
        for model in (ReleaseFloor, CommonFloor):
            report(rows, args.sequence, phases, model)


if __name__ == "__main__":
    main()
