#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Make the MIDI files for comparing a TX7 with the core (docs/DAC_PLAN.md).

  tx7_test.mid       the whole test, one take
  tx7_level.mid      16 voices at full level, to set the recording gain
  tx7_test_cues.txt  start time, section and contents of every step

All voices go to the edit buffer as single-voice dumps, so nothing stored
in the synth is overwritten. Everything is on MIDI channel 1. The factory
voices are read from your own ROM1A bank and end up in tx7_test.mid, so
keep that file out of Git.

Usage: python tools/make_tx7_test.py [32-voice bank .syx] [output folder]
"""
import os
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SETTLE = 500                    # ms from a voice dump to the next note
FACTORY = [(1, "BRASS   1"), (4, "STRINGS 1"), (11, "E.PIANO 1"),
           (15, "BASS    1"), (26, "TUB BELLS")]


# Voices ---------------------------------------------------------------
def operator(level=0, coarse=1, fine=0, rates=(99, 99, 99, 99),
             levels=(99, 99, 99, 0)):
    """21 bytes in single-voice (VCED) order. No scaling, no velocity."""
    return [*rates, *levels, 39, 0, 0, 0, 0, 0, 0, 0, level, 0,
            coarse, fine, 7]


def voice(name, ops, algorithm=16, feedback=0):
    """155-byte voice; ops maps operator number to operator() bytes."""
    v = []
    for n in range(6, 0, -1):
        v += ops.get(n, operator())
    v += [99] * 4 + [50] * 4                    # flat pitch EG
    v += [algorithm - 1, feedback, 1]           # oscillator key sync on
    v += [0, 0, 0, 0, 1, 0, 0]                  # LFO off
    v += [24]                                   # no transpose
    v += list(name.ljust(10)[:10].encode("ascii"))
    assert len(v) == 155 and max(v) < 128
    return v


def sine(name, coarse=1, fine=0, **eg):
    """Operator 1 alone: algorithm 16 has one carrier, so it is loudest."""
    return voice(name, {1: operator(99, coarse, fine, **eg)})


def unpack(bank, number):
    """Voice 1-32 of a 32-voice bulk dump as 155 bytes."""
    p = bank[6 + (number - 1) * 128:][:128]
    v = []
    for n in range(6):
        o = p[n * 17:][:17]
        v += [*o[:11], o[11] & 3, o[11] >> 2 & 3, o[12] & 7, o[13] & 3,
              o[13] >> 2 & 7, o[14], o[15] & 1, o[15] >> 1 & 31, o[16],
              o[12] >> 3 & 15]
    v += [*p[102:110], p[110] & 31, p[111] & 7, p[111] >> 3 & 1]
    v += [*p[112:116], p[116] & 1, p[116] >> 1 & 7, p[116] >> 4 & 7]
    v += [p[117], *p[118:128]]
    assert len(v) == 155
    return v


def dump(v):
    return bytes([0xF0, 0x43, 0, 0, 1, 27, *v, -sum(v) & 127, 0xF7])


# Sequence -------------------------------------------------------------
class Song:
    """Events in milliseconds; one MIDI tick is 1 ms."""

    def __init__(self):
        self.t = 0
        self.events = []        # (ms, MIDI bytes)
        self.cues = []          # (ms, section, text)
        self.steps = []         # what each play() did, for compare_tx7.py
        self.voice = None
        self.section = ""
        self.send(0xB0, 127, 0)                 # poly
        self.send(0xB0, 65, 0)                  # portamento off
        self.send(0xB0, 64, 0)                  # sustain off
        self.send(0xB0, 1, 0)                   # mod wheel down
        self.send(0xE0, 0, 64)                  # pitch bend centred
        self.send(0xB0, 7, 127)                 # full volume
        self.wait(500)

    def send(self, *msg):
        self.events.append((self.t, bytes(msg)))

    def wait(self, ms):
        self.t += ms

    def cue(self, text):
        self.cues.append((self.t, self.section, text))

    def load(self, v):
        self.voice = v
        self.events.append((self.t, dump(v)))
        self.wait(SETTLE)

    def play(self, notes, on, off, text, velocity=100):
        self.cue(text)
        self.steps.append({"t": self.t, "on": on, "off": off,
                           "notes": list(notes), "voice": self.voice,
                           "section": self.section, "text": text})
        for n in notes:
            self.send(0x90, n, velocity)
        self.wait(on)
        for n in notes:
            self.send(0x80, n, 64)
        self.wait(off)

    def write(self, path):
        def vlq(n):
            out = [n & 127]
            while n := n >> 7:
                out.insert(0, n & 127 | 128)
            return bytes(out)

        # The section names also go in as markers
        items = []
        last = None
        for t, sec, _ in self.cues:
            if sec != last:
                b = sec.encode("ascii")
                items.append((t, 0, b"\xFF\x06" + vlq(len(b)) + b))
                last = sec
        for t, m in self.events:
            if m[0] == 0xF0:
                m = b"\xF0" + vlq(len(m) - 1) + m[1:]
            items.append((t, 1, m))
        items.sort(key=lambda e: e[:2])         # stable
        trk = b"\xFF\x51\x03" + (500000).to_bytes(3, "big")
        trk = b"\0" + trk
        now = 0
        for t, _, m in items:
            trk += vlq(t - now) + m
            now = t
        trk += vlq(self.t - now) + b"\xFF\x2F\x00"
        with open(path, "wb") as f:
            f.write(b"MThd" + (6).to_bytes(4, "big") + bytes(
                [0, 0, 0, 1]) + (500).to_bytes(2, "big"))
            f.write(b"MTrk" + len(trk).to_bytes(4, "big") + trk)


def hz(note, ratio=1.0):
    return 440 * 2 ** ((note - 69) / 12) * ratio


def sweep(s, notes, fine):
    ratio = 4 * (1 + fine / 100)
    s.load(sine("SINE X4", 4, fine))
    for n in notes:
        s.play([n], 2000, 500, "note %3d  %8.1f Hz" % (n, hz(n, ratio)))


SPREAD = [36, 64, 48, 80, 40, 56, 72, 88, 44, 52, 60, 68, 76, 84, 92, 96]


def make_test(bank):
    s = Song()

    def sync(name):
        s.section = name
        s.load(sine("SYNC"))
        s.play([84], 1000, 1000, "note  84  %8.1f Hz" % hz(84))

    sync("0 Sync tone")

    s.section = "1 Silence"
    s.cue("10 s, no notes")
    s.wait(10000)

    s.section = "2 Stepped sine"
    sweep(s, [*range(12, 85, 6), *range(85, 115)], 0)
    s.section = "2 Stepped sine, quarter tones"
    sweep(s, range(100, 115), 3)

    s.section = "3 Slow decay"
    s.load(sine("DECAY", rates=(99, 16, 99, 99), levels=(99, 0, 0, 0)))
    s.play([69], 65000, 3000, "note  69     440.0 Hz, about 59 s to zero")

    s.section = "4 Voices, same note"
    s.load(sine("SINE X1"))
    for n in (1, 2, 4, 8, 16):
        s.play([57] * n, 3000, 1000, "%2d x note 57" % n)
    s.section = "4 Voices, different notes"
    for n in (1, 2, 4, 8, 16):
        s.play(SPREAD[:n], 3000, 1000,
               "%2d: " % n + " ".join(map(str, SPREAD[:n])))

    s.section = "5 Operator level"
    for lv in (99, 90, 80, 70, 60, 50, 40):
        s.load(voice("LEVEL %d" % lv, {1: operator(lv)}))
        s.play([69], 1500, 500, "output level %d" % lv)
    s.section = "5 Carriers sharing the output"
    for alg, ops in ((16, 1), (5, 3), (22, 4), (31, 5), (32, 6)):
        s.load(voice("ALG %d" % alg, {1: operator(99)}, alg))
        s.play([69], 1500, 500,
               "algorithm %d, %d carriers, operator 1 alone" % (alg, ops))
    s.section = "5 Modulation depth"
    for lv in (50, 60, 70, 80, 90, 99):
        s.load(voice("MOD %d" % lv, {1: operator(99), 2: operator(lv)}))
        s.play([57], 1500, 500, "operator 2 to 1, level %d" % lv)
    s.section = "5 Feedback"
    for fb in range(8):
        s.load(voice("FEEDBACK %d" % fb, {6: operator(99)}, 32, fb))
        s.play([57], 1500, 500, "operator 6 alone, feedback %d" % fb)

    for number, name in FACTORY:
        v = unpack(bank, number)
        found = bytes(v[145:]).decode("ascii", "replace").strip()
        if found != name:
            sys.exit("voice %d is %r, not %r: use the ROM1A bank" %
                     (number, found, name))
        s.section = "6 " + " ".join(name.split())
        s.load(v)
        for vel in (40, 80, 120):
            s.play([60], 1500, 1000, "note 60, velocity %d" % vel, vel)
        for n in (36, 48, 72, 84):
            s.play([n], 1500, 1000, "note %d" % n)
        s.play([48, 55, 60, 64], 3000, 3000, "chord 48 55 60 64")

    sync("7 Closing sync tone")
    return s


def make_level():
    s = Song()
    s.section = "Gain setting"
    s.load(sine("SINE X1"))
    for _ in range(3):
        s.play(SPREAD, 8000, 1000, "16 different notes")
        s.play([57] * 16, 3000, 1000, "16 x note 57")
    return s


def main():
    if any(a.startswith("-") for a in sys.argv[1:]) or len(sys.argv) > 3:
        sys.exit(__doc__)
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        ROOT, "rom", "DX7-ROM1A.syx")
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        ROOT, "sim", "out", "tx7")
    with open(path, "rb") as f:
        bank = f.read()
    if len(bank) != 4104 or bank[:6] != b"\xF0\x43\x00\x09\x20\x00" or (
            sum(bank[6:4103]) & 127):
        sys.exit("%s is not a valid 32-voice DX7 bank" % path)
    os.makedirs(out, exist_ok=True)
    test, level = make_test(bank), make_level()
    test.write(os.path.join(out, "tx7_test.mid"))
    level.write(os.path.join(out, "tx7_level.mid"))
    with open(os.path.join(out, "tx7_test_cues.txt"), "w") as f:
        last = None
        for t, sec, text in test.cues:
            if sec != last:
                f.write("\n%s\n" % sec if last else "%s\n" % sec)
                last = sec
            f.write("  %02d:%06.3f  %s\n" % (t // 60000, t % 60000 / 1000,
                                             text))
        f.write("\nEnd %02d:%06.3f\n" % (test.t // 60000,
                                          test.t % 60000 / 1000))
    print("tx7_test.mid %d:%02d, tx7_level.mid %d:%02d, in %s" % (
        *divmod(test.t // 1000, 60), *divmod(level.t // 1000, 60),
        os.path.normpath(out)))


if __name__ == "__main__":
    main()
