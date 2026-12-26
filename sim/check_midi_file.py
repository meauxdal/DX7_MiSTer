#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Prepare byte and timestamp expectations for the RTL MIDI player regression."""
from pathlib import Path
import sys

from check_tx7_midi import parse


def trace(path, events):
    with path.with_suffix(".trace").open("w", encoding="ascii") as out:
        previous = -1
        for us, message in events:
            for value in message:
                print(value, us, int(us != previous), file=out)
                previous = us


def fixture(path, track, division=3, fmt=0):
    header = b"MThd\0\0\0\6" + bytes((0, fmt, 0, 1))
    path.write_bytes(header + division.to_bytes(2, "big") +
                     b"MTrk" + len(track).to_bytes(4, "big") + track)


def main(out):
    for path in sorted(out.glob("tx7_*.mid")):
        events, end = parse(path)
        trace(path, [(ms * 1000, message) for ms, message in events] +
              [(end * 1000, b"\xb0\x40\0")])

    path = out / "timing.mid"
    fixture(path, b"\1\x90\x45\x64"     # default tempo, 1/3 beat
            b"\1\x46\x64"               # running status
            b"\0\xff\x51\3\x06\x1a\x80"  # 400,000 us per beat
            b"\1\x90\x45\0"
            b"\1\x46\0"
            b"\1\xff\x2f\0")
    trace(path, [(166667, b"\x90\x45\x64"), (333334, b"\x90\x46\x64"),
                 (466667, b"\x90\x45\0"), (600000, b"\x90\x46\0"),
                 (733334, b"\xb0\x40\0")])

    path = out / "smpte.mid"
    fixture(path, b"\x1e\xc0\x06\0\xff\x2f\0", 0xE30A)  # 29.97 fps
    trace(path, [(100100, b"\xc0\x06")])

    path = out / "stop.mid"
    fixture(path, b"\0\xb0\x40\x7f\0\x90\x45\x64\0\x45\x64"
            b"\0\x91\x48\x64\0\xf0\x02\x43\x10"
            b"\x83\x74\xf7\x02\x01\xf7\0\xff\x2f\0", 500)
    trace(path, [(0, b"\xb0\x40\x7f\x90\x45\x64\x90\x45\x64"
                  b"\x91\x48\x64\xf0\x43\x10\xf7"
                  b"\xb0\x40\0\x80\x45\0\x80\x45\0"
                  b"\xb1\x40\0\x81\x48\0")])

    fixture(out / "type1.mid", b"\0\xc0\x06\0\xff\x2f\0", fmt=1)
    fixture(out / "truncated.mid", b"\0\x90\x45")
    # A valid prefix in an oversized download shouldn't play even its first event.
    (out / "oversize.mid").write_bytes(
        (out / "smpte.mid").read_bytes().ljust(32769, b"\0"))


if __name__ == "__main__":
    main(Path(sys.argv[1]))
