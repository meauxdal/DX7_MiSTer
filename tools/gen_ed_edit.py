#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Generate the on-screen editor's Edit page tables (docs/UI_EDITOR_PLAN.md,
phase 2) as an asl include file for sw/editor.asm.

The page is described once, here: labels, the values drawn from the DX7's
edit buffer ($2000, unpacked, operator 6 first), and the cursor fields.
Each cursor field names the DX7 edit button that selects it, the operator
(if it belongs to one) and, for buttons that cycle through several
parameters, the firmware's on-chip RAM byte that says which one is
selected. The up/down/left/right neighbours of every field are worked out
from where the fields are on the screen.

Usage: python -I tools/gen_ed_edit.py <out.inc>
"""

import sys

# Firmware on-chip RAM bytes behind multi-parameter buttons (v1.8)
KBD_TOGGLE = 0x94     # E24/E25: 0 = left, $FF = right
EG_SUB = 0x95         # E21/E22 (E29/E30): rate/level 1-4 = 0-3
OSC_FLAG = 0x96       # E17: 0 = oscillator mode, 1 = oscillator sync

# value formats (must match fmt_tab in sw/editor.asm)
F_D2, F_D1, F_DET, F_NOTE, F_ONOFF, F_WAVE, F_FREQ, F_NAME, F_OPON, \
    F_ALG, F_MODE = range(11)
WIDTH = {F_D2: 2, F_D1: 1, F_DET: 2, F_NOTE: 3, F_ONOFF: 3, F_WAVE: 6,
         F_FREQ: 5, F_NAME: 10, F_OPON: 3, F_ALG: 2, F_MODE: 3}

# operator parameter offsets (21 bytes per operator)
OP_RATE, OP_LEVEL, OP_RS, OP_AMS, OP_KVS, OP_OL, OP_MODE, OP_COARSE, \
    OP_DETUNE = 0, 4, 13, 14, 15, 16, 17, 18, 20

labels = []           # (row, col, text)
values = []           # (row, col, fmt, arg)
fields = []           # (row, col, width, button, op, subvar, subval)


def label(r, c, t):
    labels.append((r, c, t))


def value(r, c, fmt, arg, button=None, op=None, sub=(0, 0), width=None):
    values.append((r, c, fmt, arg))
    if button is not None:
        fields.append((r, c, width or WIDTH[fmt], button, op, sub[0], sub[1]))


def field(r, c, width, button, op=None, sub=(0, 0)):
    fields.append((r, c, width, button, op, sub[0], sub[1]))


# ---------------------------------------------------------------- block A
label(3, 0, "Voice")
value(3, 6, F_NAME, 145)
label(4, 0, "Alg")
value(4, 4, F_ALG, 134, button=6)
label(4, 8, "Fb")
value(4, 11, F_D1, 135, button=7)
label(5, 0, "Trans")
value(5, 6, F_NOTE, 144, button=30)
label(6, 0, "OscSync")
value(6, 8, F_ONOFF, 136, button=16, sub=(OSC_FLAG, 1))

# -------------------------------------------------------------- operators
# OP1-OP6 in a 2 x 3 grid; buffer index i = 6 - OP number
for n in range(1, 7):
    i = 6 - n
    base = i * 21
    r = 9 + (n - 1) // 2 * 5
    c = 0 if n % 2 else 20
    value(r, c, F_OPON, i)
    label(r, c + 4, "OL")
    value(r, c + 7, F_D2, base + OP_OL, button=26, op=i)
    label(r, c + 10, "Kv")
    value(r, c + 13, F_D1, base + OP_KVS, button=27, op=i)
    label(r, c + 15, "Am")
    value(r, c + 18, F_D1, base + OP_AMS, button=15, op=i)
    label(r + 1, c, "R")
    label(r + 2, c, "L")
    for k in range(4):
        value(r + 1, c + 2 + 3 * k, F_D2, base + OP_RATE + k, button=20,
              op=i, sub=(EG_SUB, k))
        value(r + 2, c + 2 + 3 * k, F_D2, base + OP_LEVEL + k, button=21,
              op=i, sub=(EG_SUB, k))
    label(r + 1, c + 15, "Rs")
    value(r + 1, c + 18, F_D1, base + OP_RS, button=25, op=i)
    label(r + 2, c + 14, "Dt")
    value(r + 2, c + 17, F_DET, base + OP_DETUNE, button=19, op=i)
    label(r + 3, c, "F")
    value(r + 3, c + 2, F_FREQ, base + OP_MODE)
    field(r + 3, c + 2, 2, 17, op=i)              # coarse: integer part
    field(r + 3, c + 5, 2, 18, op=i)              # fine: fraction
    value(r + 3, c + 8, F_MODE, base + OP_MODE, button=16, op=i,
          sub=(OSC_FLAG, 0))

# ---------------------------------------------------------------- block B
common = (labels, values, fields)
labels, values, fields = [], [], []
label(3, 20, "LFO")
label(3, 25, "Wave")
value(3, 30, F_WAVE, 142, button=8)
label(4, 20, "Speed")
value(4, 26, F_D2, 137, button=9)
label(4, 30, "Delay")
value(4, 36, F_D2, 138, button=10)
label(5, 20, "PMD")
value(5, 26, F_D2, 139, button=11)
label(5, 30, "AMD")
value(5, 36, F_D2, 140, button=12)
label(6, 20, "Sync")
value(6, 26, F_ONOFF, 141, button=13)
label(6, 30, "PMS")
value(6, 36, F_D1, 143, button=14)
lfo = (labels, values, fields)

labels, values, fields = [], [], []
label(3, 20, "Pitch EG")
label(4, 20, "Rate")
label(5, 20, "Level")
for stage in range(4):
    col = 26 + stage * 3
    label(6, col, str(stage + 1))
    value(4, col, F_D2, 126 + stage, button=28, sub=(EG_SUB, stage))
    value(5, col, F_D2, 130 + stage, button=29, sub=(EG_SUB, stage))
pitch = (labels, values, fields)

# ------------------------------------------------------------ neighbours


def neighbours(fields, k):
    r, c, w = fields[k][:3]
    mid = c + w / 2
    out = []
    for d in ("up", "down", "left", "right"):
        best, cost = k, None
        for j, (r2, c2, w2) in enumerate(f[:3] for f in fields):
            if j == k:
                continue
            m2 = c2 + w2 / 2
            if d in ("up", "down"):
                dr = r - r2 if d == "up" else r2 - r
                if dr <= 0:
                    continue
                # stay in the same half of the screen if possible
                q = ((c < 20) != (c2 < 20), dr, abs(m2 - mid))
            else:
                if r2 != r:
                    continue
                dc = mid - m2 if d == "left" else m2 - mid
                if dc <= 0:
                    continue
                q = (dc,)
            if cost is None or q < cost:
                best, cost = j, q
        out.append(best)
    return out


# ------------------------------------------------------- names, freq table
# help line names of the DX7 edit buttons E1-E32, 12 characters; entry 32
# is E17 while it edits oscillator sync
NAMES = ["OP1 on/off", "OP2 on/off", "OP3 on/off", "OP4 on/off",
         "OP5 on/off", "OP6 on/off", "Algorithm", "Feedback", "LFO Wave",
         "LFO Speed", "LFO Delay", "LFO PM Depth", "LFO AM Depth",
         "LFO Key Sync", "PM Sens", "AM Sens", "Osc Mode", "Freq Coarse",
         "Freq Fine", "Detune", "EG Rate", "EG Level", "Break Point",
         "Curve", "Depth", "Rate Scaling", "Output Level", "Key Vel Sens",
         "Pitch EG Rt", "Pitch EG Lvl", "Transpose", "Voice Name",
         "Osc Sync"]
# per button: bit 0 belongs to an operator, bit 1 numbered 1-4 (EG_SUB),
# bit 2 left/right (KBD_TOGGLE)
FLAGS = [0] * 32
for b in (15, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27):
    FLAGS[b] |= 1
for b in (20, 21, 28, 29):
    FLAGS[b] |= 2
for b in (23, 24):
    FLAGS[b] |= 4
FLAGS[16] = 8                  # oscillator mode (operator) / sync (voice)

# fixed frequency mantissa: 10 ** (fine / 100) in thousandths
FIXED = [round(1000 * 10 ** (f / 100)) for f in range(100)]


def asm_str(t):
    return '"' + t.replace('"', '') + '"'


def write_draw_tables(w, name, labels, values):
    w(f"t_{name}:")
    for r, c, t in labels:
        w("\tfdb\tpos(%d,%d)" % (r, c))
        w("\tfcb\tA_LBL")
        w("\tfcc\t%s" % asm_str(t))
        w("\tfcb\t0")
    w("\tfdb\t0")
    w("")
    w("; values: cell, format, argument (edit buffer offset / operator)")
    w(f"ev_{name}:")
    for r, c, fmt, arg in values:
        w("\tfdb\tpos(%d,%d)" % (r, c))
        w("\tfcb\t%d,%d" % (fmt, arg))
    w("\tfdb\t0")
    w("")
def write_fields(w, name, fields, first=0):
    w("; cursor fields: cell, width, button, operator ($FF none), on-chip")
    w("; RAM byte (0 none) and its value, pad, up, down, left, right")
    w(f"{name}:")
    for k, (r, c, wd, b, op, sv, sval) in enumerate(fields[first:], first):
        if sv == KBD_TOGGLE and sval:
            sval = 0xFF
        n = neighbours(fields, k)
        w("\tfdb\tpos(%d,%d)" % (r, c))
        w("\tfcb\t%d,%d,$%02X,$%02X,%d,0,%d,%d,%d,%d" % (
            wd, b, 0xFF if op is None else op, sv, sval, *n))
    w("")
def main():
    out = []
    w = out.append
    w("; generated by tools/gen_ed_edit.py - do not edit")
    for name, (labels, values, _) in (("edit", common), ("lfo", lfo), ("pitch", pitch)):
        write_draw_tables(w, name, labels, values)

    common_fields = common[2]
    lfo_fields = common_fields + lfo[2]
    pitch_fields = common_fields + pitch[2]
    w(f"BLOCKB\tequ\t{len(common_fields)}")
    w(f"NFIELD\tequ\t{len(lfo_fields)}")
    w(f"NPITCH\tequ\t{len(pitch_fields)}")
    write_fields(w, "fld_tab", lfo_fields)
    write_fields(w, "pitchfields", pitch_fields, first=len(common_fields))
    w("; alternate neighbours for shared fields when block B shows Pitch EG")
    w("pitchnav:")
    for k in range(len(common_fields)):
        w("\tfcb\t" + ",".join(str(n) for n in neighbours(pitch_fields, k)))
    w("")

    w("; button names (12 characters) and flags")
    w("names:")
    for t in NAMES:
        assert len(t) <= 12, t
        w("\tfcc\t%s" % asm_str(t.ljust(12)))
    w("bflags:")
    for i in range(0, 32, 8):
        w("\tfcb\t" + ",".join(str(f) for f in FLAGS[i:i + 8]))
    w("")
    w("; 10 ** (fine / 100) * 1000, fixed frequency mode")
    w("fixtab:")
    for i in range(0, 100, 10):
        w("\tfdb\t" + ",".join(str(v) for v in FIXED[i:i + 10]))
    open(sys.argv[1], "w", newline="\n").write("\n".join(out) + "\n")
    print(f"gen_ed_edit: {len(lfo_fields)} LFO fields, {len(pitch_fields)} Pitch EG fields")


if __name__ == "__main__":
    main()
