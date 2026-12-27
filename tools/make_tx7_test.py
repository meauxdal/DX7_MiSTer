#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Make the MIDI files for comparing a TX7 with the core (docs/DAC_PLAN.md).

  tx7_test.mid       the whole test, one take
  tx7_env.mid        envelopes, detune and amp mod in detail, one take, one
                     voice at a time
  tx7_env2.mid       what happens between envelope stages, in mono mode
  tx7_env3.mid       silent attacks, release history and repeated voice dumps
  tx7_env4.mid       key-off before the first attack step during voice dumps
  tx7_env5.mid       repeated release increment sweep with a slow prior attack
  tx7_env6.mid       long high-rate sweep for external MIDI playback
  tx7_env6_1.mid through tx7_env6_8.mid   same trials in 32 KiB parts
  tx7_level.mid      16 voices at full level, to set the recording gain
  tx7_*_cues.txt     start time, section and contents of every step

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
             levels=(99, 99, 99, 0), scaling=0, ams=0, velocity=0,
             fixed=0, detune=7):
    """21 bytes in single-voice (VCED) order. No keyboard level scaling."""
    return [*rates, *levels, 39, 0, 0, 0, 0, scaling, ams, velocity, level,
            fixed, coarse, fine, detune]


def voice(name, ops, algorithm=16, feedback=0, lfo=(0, 0, 0, 0, 1, 0)):
    """155-byte voice; ops maps operator number to operator() bytes.

    lfo is speed, delay, pitch depth, amp depth, sync, wave."""
    v = []
    for n in range(6, 0, -1):
        v += ops.get(n, operator())
    v += [99] * 4 + [50] * 4                    # flat pitch EG
    v += [algorithm - 1, feedback, 1]           # oscillator key sync on
    v += [*lfo, 0]                              # no pitch mod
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

    def load(self, v, settle=SETTLE):
        self.voice = v
        self.events.append((self.t, dump(v)))
        self.wait(settle)

    def play(self, notes, on, off, text, velocity=100):
        self.cue(text)
        self.steps.append({"t": self.t, "on": on, "off": off,
                           "notes": list(notes), "voice": self.voice,
                           "velocity": velocity,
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


def sync(s, name):
    s.section = name
    s.load(sine("SYNC"))
    s.play([84], 1000, 1000, "note  84  %8.1f Hz" % hz(84))


def make_test(bank):
    s = Song()
    sync(s, "0 Sync tone")

    s.section = "1 Silence"
    s.cue("10 s, no notes")
    s.wait(10000)

    s.section = "2 Stepped sine"
    sweep(s, [*range(12, 85, 6), *range(85, 115)], 0)
    s.section = "2 Stepped sine, quarter tones"
    sweep(s, range(100, 115), 3)

    s.section = "3 Slow decay"
    s.load(sine("DECAY", rates=(99, 16, 99, 99), levels=(99, 0, 0, 0)))
    s.play([69], 65000, 3000, "note  69     440.0 Hz, about 53 s to zero")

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

    sync(s, "7 Closing sync tone")
    return s


def rate(q):
    """Lowest patch rate that the firmware turns into EGS rate q."""
    return next(r for r in range(100) if r * 164 >> 8 == q)


def make_envelopes():
    """What the EGS constants rest on (sim/egs_model.py). One voice."""
    s = Song()

    def one(op, on, off, text, note=84, velocity=100, **kw):
        """Operator 1 alone with a new voice"""
        s.load(voice(text, {1: op}, **kw), 300)
        s.play([note], on, off, text, velocity)

    sync(s, "0 Sync tone")

    # Tiny attack steps: these levels should be exact
    s.section = "1 Levels, slow attack"
    for lv in (99, 90, 80, 70, 60, 50, 40, 30, 20, 10, 5):
        one(operator(lv, rates=(60, 99, 99, 99)), 800, 200, "level %d" % lv)
    # Velocity sets the total level without a new voice
    s.section = "2 Levels, fast attack"
    for q, vels in ((63, range(2, 128, 3)), (60, range(20, 128, 21)),
                    (56, range(20, 128, 21)), (52, range(20, 128, 21)),
                    (48, range(20, 128, 21))):
        s.load(voice("ATTACK Q%d" % q, {1: operator(
            80, rates=(rate(q), 99, 99, 99), velocity=7)}), 300)
        for v in vels:
            s.play([84], 450, 200, "attack q %d, velocity %d" % (q, v), v)

    s.section = "3 Attack shape"
    for q, lv, on in ((16, 99, 3200), (20, 99, 1800), (24, 99, 1200),
                      (28, 99, 900), (20, 80, 1600), (20, 60, 1400)):
        one(operator(lv, rates=(rate(q), 99, 99, 99)), on, 200,
            "attack q %d, level %d" % (q, lv))

    s.section = "4 Decay rates"
    for q in (*range(0, 16, 4), *range(16, 36), *range(40, 60, 4)):
        on = (4000 if q < 16 else 3000 if q < 24 else 1800 if q < 28 else
              1200 if q < 36 else 600)
        one(operator(99, rates=(99, rate(q), 99, 99), levels=(99, 0, 0, 0)),
            on, 200, "decay q %d" % q)

    s.section = "5 Rate scaling"
    for rs, notes in ((7, range(24, 109, 12)), *((n, (60, 96))
                                                for n in range(1, 7))):
        s.load(voice("RS %d" % rs, {1: operator(
            99, rates=(99, rate(20), 99, 99), levels=(99, 0, 0, 0),
            scaling=rs)}), 300)
        for n in notes:
            s.play([n], 1000, 200, "scaling %d, note %d" % (rs, n))

    s.section = "6 Hold at equal levels"
    for q in (20, 22, 24, 26, 28, 32):
        one(operator(99, rates=(99, rate(q), 99, 99), levels=(99, 99, 0, 0)),
            2200 if q < 24 else 1200, 200, "hold q %d" % q)
    for q in (4, 8, 12, 16):
        one(operator(99, rates=(rate(q), 99, 99, 99), levels=(0, 99, 99, 0)),
            1800, 200, "silent attack q %d" % q)

    s.section = "7 Sustain level"
    for lv in (90, 80, 70, 60, 50, 40, 30, 20, 10):
        one(operator(99, rates=(99, 80, 80, 99), levels=(99, lv, lv, 0)),
            1200, 200, "sustain %d" % lv)
    for lv in (90, 70, 50):
        one(operator(99, rates=(99, 99, 99, 99), levels=(99, lv, lv, 0)),
            800, 200, "sustain %d, fast decay" % lv)

    s.section = "8 Detune"
    for det in (14, 0, 7):
        s.load(voice("DETUNE %+d" % (det - 7), {1: operator(
            99, detune=det)}), 300)
        for n in range(24, 109, 12):
            s.play([n], 900, 150, "detune %+d, note %d" % (det - 7, n))
    for det in (8, 9, 10, 11, 12, 13):
        one(operator(99, detune=det), 900, 150,
            "detune %+d, note 48" % (det - 7), 48)
    for det in (14, 7, 0):                      # 1000 Hz
        one(operator(99, 3, 0, fixed=1, detune=det), 900, 150,
            "detune %+d, fixed" % (det - 7))

    s.section = "9 Amp mod"
    for ams, depth in ((3, 99), (3, 80), (3, 60), (3, 40), (3, 20), (2, 99),
                       (2, 60), (1, 99), (1, 60)):
        one(operator(99, ams=ams), 2000, 200, "AMS %d, depth %d" % (
            ams, depth), lfo=(10, 0, 0, depth, 1, 3))   # square

    sync(s, "10 Closing sync tone")
    return s


def make_stages():
    """How the EGS passes from one envelope stage to the next.

    In mono mode every note uses voice 1, so its whole history is known."""
    s = Song()
    s.send(0xB0, 126, 1)
    s.wait(200)

    def one(text, on, note=84, off=250, level=99, coarse=1, **kw):
        s.load(voice(text, {1: operator(level, coarse, **kw)}), 250)
        s.play([note], on, off, text)

    sync(s, "0 Sync tone")

    # Slow (q 38 up, q 20 down) or fast (q 63), each stage on its own
    s.section = "1 Stage rates"
    for q1, q2, q3 in ((38, 20, 20), (38, 63, 20), (38, 20, 63),
                       (63, 20, 20), (63, 63, 20), (63, 20, 63),
                       (63, 63, 63)):
        for lv in (99, 94, 88, 83, 77, 72, 66, 61, 55):
            one("stages q %d %d %d, level %d" % (q1, q2, q3, lv), 900,
                level=lv, rates=(rate(q1), rate(q2), rate(q3), 99))

    s.section = "2 Quiet targets"
    for q1 in (38, 63):
        for lv in (40, 34, 30, 26, 22, 18):
            one("quiet q %d, level %d" % (q1, lv), 900, level=lv,
                rates=(rate(q1), rate(20), rate(20), 99))

    # Equal levels, then a fast drop
    s.section = "3 Equal levels"
    for r1, l12, lv, q in ((99, 99, 99, 20), (70, 99, 99, 20),
                           (50, 99, 99, 20), (50, 99, 99, 26),
                           (99, 80, 99, 20), (50, 80, 99, 20),
                           (99, 60, 99, 20), (50, 60, 99, 20),
                           (99, 99, 80, 20), (50, 99, 80, 20),
                           (50, 99, 60, 20)):
        one("equal %d, level %d, rate %d, q %d" % (l12, lv, r1, q), 2300,
            level=lv, rates=(r1, rate(q), 99, 99), levels=(l12, l12, 0, 0))

    # Stages that should be silent, after a fast and a slow release
    s.section = "4 Silent stages"
    for r4 in (99, 60):
        for q in (4, 8, 12, 16):
            one("silent L1, q %d, release %d" % (q, r4), 1500, off=600,
                rates=(rate(q), 99, 99, r4), levels=(0, 99, 99, 0))
        for q in (12, 20):
            one("silent L1 and L2, q %d, release %d" % (q, r4), 1500,
                off=600, rates=(99, rate(q), 99, r4), levels=(0, 0, 99, 0))
    for q in (12, 20):
        one("gap at L2 and L3, q %d" % q, 1500, off=1200,
            rates=(99, 99, rate(q), 99), levels=(99, 0, 0, 99))

    # A release that ends above silence, then a new attack from there
    s.section = "5 Attack from L4"
    for l4 in (40, 60, 80):
        one("L4 %d" % l4, 600, off=600, rates=(rate(20), 99, 99, 60),
            levels=(99, 99, 99, l4))
        s.play([84], 1200, 600, "attack from L4 %d" % l4)

    s.section = "6 Detune"
    for det in (7, 14):
        s.load(voice("DETUNE", {1: operator(99, detune=det)}), 250)
        for n in range(48, 61):
            s.play([n], 600, 100, "detune %+d, note %d" % (det - 7, n))
    for text, note, coarse, fixed in (
            ("ratio 4, note 48", 48, 4, 0), ("ratio 8, note 36", 36, 8, 0),
            ("fixed 1000 Hz, note 36", 36, 3, 1),
            ("fixed 1000 Hz, note 96", 96, 3, 1)):
        for det in (7, 14, 0):
            one("detune %+d, %s" % (det - 7, text), 600, note, 100,
                coarse=coarse, fixed=fixed, detune=det)

    sync(s, "10 Closing sync tone")
    s.send(0xB0, 127, 0)
    s.wait(200)
    return s


def make_silent_attacks():
    """Isolate silent L1 attacks with the same key and velocity as env2."""
    s = Song()
    s.send(0xB0, 126, 1)
    s.wait(200)
    sync(s, "0 Sync tone")

    def patch(q, release):
        return sine("Q%02d R%02d" % (q, release), rates=(rate(q), 99, 99, release),
                    levels=(0, 99, 99, 0))

    s.section = "1 Silent L1, fast release, new dump per note"
    for q in range(25):
        s.load(patch(q, 99), 250)
        s.play([84], 1500, 600, "q %02d" % q)

    # Before each pair use an audible octave-down marker and the same
    # release. Give the two probes identical spacing with and without a
    # second dump. Longer gaps let the slow release finish.
    for release in (99, 60):
        for q in (12, 16):
            s.section = "2 q %d, release %d" % (q, release)
            v = patch(q, release)
            for gap, reload in ((80, False), (850, False), (850, True),
                                (2000, False), (2000, True)):
                label = "%d ms, %s" % (gap, "reload" if reload else "repeat")
                s.load(sine("MARK", rates=(99, 99, 99, release)), 250)
                s.play([72], 350, 600, "marker " + label)
                s.load(v, 250)
                s.play([84], 1500, gap - 250 if reload else gap, "first " + label)
                if reload:
                    s.load(v, 250)
                s.play([84], 1500, 600, "second " + label)

    sync(s, "3 Closing sync tone")
    s.send(0xB0, 127, 0)
    s.wait(200)
    return s


def make_reset_pulses(*, sweep=False, high=False, part=None):
    """Vary the rates active during a voice reset without playing that voice."""
    s = Song()
    s.send(0xB0, 126, 1)
    s.wait(200)
    sync(s, "0 Sync tone")
    probes = [
        ("L1 q12", sine("ONE", rates=(rate(12), 99, 99, 99), levels=(0, 99, 99, 0))),
        ("L1 + L2 q20", sine("TWO", rates=(99, rate(20), 99, 99), levels=(0, 0, 99, 0))),
    ]
    releases = (60, 75, 77, 79, 80, 82, 99) if sweep else (60, 75, 99)
    attacks = (12,) if sweep else (12, 63)
    trials = [(q, r4, label, probe) for r4 in releases
              for q in attacks for label, probe in probes]
    orders = [trials, trials[::-1]]
    if sweep:
        # Interleave the rates on the second pair of passes, keeping
        # both probes together. Vary idle time before PRIME to reduce
        # phase locking without changing either dump's settling time.
        interleaved = [trial for r in releases[::2] + releases[1::2]
                       for trial in trials if trial[1] == r]
        orders.extend([interleaved, interleaved[::-1]])
    if high:
        # One representative per internal rate, plus two low controls
        # and a fast attack control that should always start near zero.
        conditions = [(12, r) for r in (60, 75, *map(rate, range(52, 64)))]
        conditions.append((63, 60))
        orders = []
        # Each stride is coprime to 15. Reverse the whole list on the
        # return pass so each probe runs first equally often.
        for pair, stride in enumerate((1, 4, 7, 2, 11, 8)):
            order = []
            for i in range(len(conditions)):
                q, r4 = conditions[(pair * 4 + stride * i) % len(conditions)]
                order.extend((q, r4, label, probe) for label, probe in probes)
            orders.extend([order, order[::-1]])
        # Two more passes with adjacent duplicates of every probe. Keep
        # MARK and PRIME in both trials, just as in the spaced repeats.
        for order in (orders[0], orders[1]):
            orders.append([(q, r4, f"{label} ({copy})", probe)
                           for q, r4, label, probe in order for copy in "AB"])
    first = 1
    if part is not None:
        if not high or not 1 <= part <= 8:
            raise ValueError("Only env6 has parts 1 through 8")
        # Each file holds two ordinary passes or one paired pass.
        first = 2 * part - 1 if part <= 6 else part + 6
        count = 2 if part <= 6 else 1
        orders = orders[first - 1:first - 1 + count]
    for number, order in enumerate(orders, first):
        for q, r4, label, probe in order:
            s.section = f"{number} Reset q{q}, release {r4}"
            s.load(sine("MARK"), 250)
            gap = 300 + (number - 1) * 5 if sweep or high else 300
            s.play([72], 350, gap, "marker for " + label)
            # The next dump pulses the gate *before* it writes new rates.
            # No MIDI key is played between these two dumps.
            s.load(sine("PRIME", rates=(rate(q), 99, 99, r4),
                        levels=(0, 99, 99, 0)), 250)
            s.load(probe, 250)
            s.play([84], 1500, 300, label)
    sync(s, f"{first + len(orders)} Closing sync tone")
    s.send(0xB0, 127, 0)
    s.wait(200)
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
    make_level().write(os.path.join(out, "tx7_level.mid"))
    for name, song in (("test", make_test(bank)), ("env", make_envelopes()),
                       ("env2", make_stages()), ("env3", make_silent_attacks()),
                       ("env4", make_reset_pulses()),
                       ("env5", make_reset_pulses(sweep=True)),
                       ("env6", make_reset_pulses(high=True)),
                       *((f"env6_{i}", make_reset_pulses(high=True, part=i))
                         for i in range(1, 9))):
        song.write(os.path.join(out, "tx7_%s.mid" % name))
        with open(os.path.join(out, "tx7_%s_cues.txt" % name), "w") as f:
            last = None
            for t, sec, text in song.cues:
                if sec != last:
                    f.write("\n%s\n" % sec if last else "%s\n" % sec)
                    last = sec
                f.write("  %02d:%06.3f  %s\n" % (
                    t // 60000, t % 60000 / 1000, text))
            f.write("\nEnd %02d:%06.3f\n" % (song.t // 60000,
                                              song.t % 60000 / 1000))
        print("tx7_%s.mid %d:%02d" % (name, *divmod(song.t // 1000, 60)))
    print("in", os.path.normpath(out))


if __name__ == "__main__":
    main()
