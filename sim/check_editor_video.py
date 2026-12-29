#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
"""Run from the project root with a compiled Verilator Vtb_video executable."""

from pathlib import Path
import subprocess
import sys

OUT = Path("sim/out")
STRIDE = 640 * 3


def capture(name, args, low):
    file = OUT / f"{name}{'15' if low else ''}.ppm"
    subprocess.run([sys.argv[1], *args, f"+tv15k={int(low)}", f"+out={file}"],
                   check=True, timeout=12, stdout=subprocess.DEVNULL)
    image = file.read_bytes().split(b"\n", 3)[3]
    assert len(image) == STRIDE * (240 if low else 480)
    return [image[i:i + STRIDE] for i in range(0, len(image), STRIDE)]


def main():
    keys = None
    for name, args in [
        ("idle", []), ("active", ["+active"]), ("empty", ["+empty"]),
        ("voices-card", ["+key=76", "+active"]),
        ("edit-card", ["+key=76", "+active", "+edit"]),
        ("function-card", ["+key=76", "+active", "+func"]),
        ("panel-card", ["+key=76", "+panel"]),
    ]:
        high = capture(name, args, False)
        assert high[::2] == capture(name, args, True), name
        assert not any(b"".join(high[448:])), name
        if name.endswith("-card") and name != "panel-card":
            piano = high[346:448]
            assert bytes.fromhex("F6B938") in b"".join(piano)
            if keys is None:
                keys = piano
            assert piano == keys, name
        print("PASS", name)


if __name__ == "__main__":
    main()
