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

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_ed_alg  # noqa: E402

# Firmware on-chip RAM bytes behind multi-parameter buttons (v1.8)
KBD_TOGGLE = 0x94     # E24/E25: 0 = left, $FF = right
EG_SUB = 0x95         # E21/E22 (E29/E30): rate/level 1-4 = 0-3
OSC_FLAG = 0x96       # E17: 0 = oscillator mode, 1 = oscillator sync

# value formats (must match fmt_tab in sw/editor.asm)
F_D2, F_D1, F_DET, F_NOTE, F_ONOFF, F_WAVE, F_FREQ, F_NAME, F_OPON, \
    F_ALG, F_MODE, F_BP, F_CURVE = range(13)
WIDTH = {F_D2: 2, F_D1: 1, F_DET: 2, F_NOTE: 3, F_ONOFF: 3, F_WAVE: 6,
         F_FREQ: 5, F_NAME: 10, F_OPON: 3, F_ALG: 2, F_MODE: 3,
         F_BP: 4, F_CURVE: 4}

# operator parameter offsets (21 bytes per operator)
OP_RATE, OP_LEVEL, OP_BP, OP_LDEPTH, OP_RDEPTH, OP_LCURVE, OP_RCURVE, \
    OP_RS, OP_AMS, OP_KVS, OP_OL, OP_MODE, OP_COARSE, \
    OP_DETUNE = 0, 4, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 20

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
# Cells 11-19 of rows 2-7 hold the algorithm diagram (gen_ed_alg.py).
value(3, 0, F_NAME, 145)
label(4, 0, "Alg")
value(4, 4, F_ALG, 134, button=6)
label(4, 7, "Fb")
value(4, 10, F_D1, 135, button=7)
label(5, 0, "Trans")
value(5, 6, F_NOTE, 144, button=30)
label(6, 0, "OscSync")
value(6, 8, F_ONOFF, 136, button=16, sub=(OSC_FLAG, 1))

# -------------------------------------------------------------- operators
# OP1-OP6 in a 2 x 3 grid; buffer index i = 6 - OP number
#
# In the graph view (F4) a 14 x 4 cell graph takes the place of the EG or
# scaling numbers and the frequency. Every cursor field stays, in the same
# order and with the same neighbours, but these are shown elsewhere: the
# frequency in the third row, and the rest one at a time in the fourth
# (the "readout": two letters and the value).
BLOCK_ROW = 8
PITCH_ROW = 2                  # the pitch EG's graph is placed like theirs
GRAPH_COL = 14                 # first cell right of the graph
shown_at = {}                  # field record -> (cell, label, format, arg)


def readout(r, c, text, fmt, arg):
    """The latest field's place in the graph view."""
    at = GRAPH_COL + 6 - WIDTH[fmt]
    shown_at[fields[-1]] = ((r + 4, c + at), text, fmt, arg)


num_labels, num_values, graph_values = [], [], []
for n in range(1, 7):
    i = 6 - n
    base = i * 21
    r = BLOCK_ROW + (n - 1) // 2 * 5
    c = 0 if n % 2 else 20
    value(r, c, F_OPON, i)
    label(r, c + 4, "OL")
    value(r, c + 7, F_D2, base + OP_OL, button=26, op=i)
    label(r, c + 10, "Kv")
    value(r, c + 13, F_D1, base + OP_KVS, button=27, op=i)
    label(r, c + 15, "Am")
    value(r, c + 18, F_D1, base + OP_AMS, button=15, op=i)
    label(r + 1, c + 15, "Rs")
    value(r + 1, c + 18, F_D1, base + OP_RS, button=25, op=i)
    label(r + 2, c + 14, "Dt")
    value(r + 2, c + 17, F_DET, base + OP_DETUNE, button=19, op=i)
    num_labels.append((r + 3, c, "F"))
    num_values.append((r + 3, c + 2, F_FREQ, base + OP_MODE))
    graph_values.append((r + 3, c + 15, F_FREQ, base + OP_MODE))
    field(r + 3, c + 2, 2, 17, op=i)              # coarse: integer part
    shown_at[fields[-1]] = ((r + 3, c + 15), "", None, 0)
    field(r + 3, c + 5, 2, 18, op=i)              # fine: fraction
    shown_at[fields[-1]] = ((r + 3, c + 18), "", None, 0)
    num_values.append((r + 3, c + 8, F_MODE, base + OP_MODE))
    field(r + 3, c + 8, 3, 16, op=i, sub=(OSC_FLAG, 0))
    readout(r, c, "Md", F_MODE, base + OP_MODE)

common = (labels, values, fields)

# --------------------------- rest of the operator blocks: EG or scaling
# Both list the operators in the same order with a fixed number of fields
# each (EGSTEP, KSSTEP), so that F3 can find the selected operator's first.


def op_view(draw):
    global labels, values, fields
    labels, values, fields = [], [], []
    for n in range(1, 7):
        i = 6 - n
        draw(BLOCK_ROW + (n - 1) // 2 * 5, 0 if n % 2 else 20, i, i * 21)
    assert len(fields) % 6 == 0
    return labels, values, fields


def draw_eg(r, c, i, base):
    label(r + 1, c, "R")
    label(r + 2, c, "L")
    for k in range(4):
        value(r + 1, c + 2 + 3 * k, F_D2, base + OP_RATE + k, button=20,
              op=i, sub=(EG_SUB, k))
        readout(r, c, "R%d" % (k + 1), F_D2, base + OP_RATE + k)
        value(r + 2, c + 2 + 3 * k, F_D2, base + OP_LEVEL + k, button=21,
              op=i, sub=(EG_SUB, k))
        readout(r, c, "L%d" % (k + 1), F_D2, base + OP_LEVEL + k)


def draw_ks(r, c, i, base):
    label(r + 3, c + 12, "BP")
    value(r + 3, c + 15, F_BP, base + OP_BP, button=22, op=i)
    readout(r, c, "BP", F_BP, base + OP_BP)
    for k, name, curve, depth in ((0, "Lft", OP_LCURVE, OP_LDEPTH),
                                  (1, "Rgt", OP_RCURVE, OP_RDEPTH)):
        label(r + 1 + k, c, name)
        value(r + 1 + k, c + 4, F_CURVE, base + curve, button=23, op=i,
              sub=(KBD_TOGGLE, k))
        readout(r, c, name[0] + "c", F_CURVE, base + curve)
        value(r + 1 + k, c + 9, F_D2, base + depth, button=24, op=i,
              sub=(KBD_TOGGLE, k))
        readout(r, c, name[0] + "d", F_D2, base + depth)


op_eg = op_view(draw_eg)
op_ks = op_view(draw_ks)

# ---------------------------------------------------------------- block B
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
    readout(PITCH_ROW, 20, "R%d" % (stage + 1), F_D2, 126 + stage)
    value(5, col, F_D2, 130 + stage, button=29, sub=(EG_SUB, stage))
    readout(PITCH_ROW, 20, "L%d" % (stage + 1), F_D2, 130 + stage)
pitch = (labels, values, fields)

# The graph's rows follow the levels as they are edited, 0-99, with 50 (no
# change of pitch) in the middle. The firmware turns them into 0-255 with
# steps of one from 17 to 85 and larger ones outside.
PEG_LEVELS = [0, 12, 24, 33, 43, 52, 60, 67, 72, 76, 79, 82, 85, 87, 89, 91,
              93, *range(95, 164), 166, 168, 171, 174, 177, 181, 186, 193,
              201, 210, 220, 231, 243, 255]
PEG_TOP, PEG_MID, PEG_BOTTOM = 1, 15, 30
assert len(PEG_LEVELS) == 100 and PEG_LEVELS[50] == 128


def peg_row(b):
    """Pixel row of the firmware's level b (0-255)"""
    k = max(i for i, v in enumerate(PEG_LEVELS) if v <= b)
    level = k
    if k < 99:
        level += (b - PEG_LEVELS[k]) / (PEG_LEVELS[k + 1] - PEG_LEVELS[k])
    if level < 50:
        return round(PEG_BOTTOM - (PEG_BOTTOM - PEG_MID) * level / 50)
    return round(PEG_MID - (PEG_MID - PEG_TOP) * (level - 50) / 49)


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


def write_fields(w, name, fields):
    w("; cursor fields: cell, width, button, operator ($FF none), on-chip")
    w("; RAM byte (0 none) and its value, pad, up, down, left, right")
    w(f"{name}:")
    for k, (r, c, wd, b, op, sv, sval) in enumerate(fields):
        if sv == KBD_TOGGLE and sval:
            sval = 0xFF
        n = neighbours(fields, k)
        w("\tfdb\tpos(%d,%d)" % (r, c))
        w("\tfcb\t%d,%d,$%02X,$%02X,$%02X,0,%d,%d,%d,%d" % (
            wd, b, 0xFF if op is None else op, sv, sval, *n))
    w("")


def write_graph_fields(w, name, fields):
    """Graph view: cell, label, format ($FF none), argument per field."""
    w(f"{name}:")
    for f in fields:
        (r, c), text, fmt, arg = shown_at.get(f, (f[:2], "", None, 0))
        w("\tfdb\tpos(%d,%d)" % (r, c))
        text = [ord(v) for v in text] or [0, 0]
        w("\tfcb\t%d,%d,$%02X,%d" % (*text, 0xFF if fmt is None else fmt,
                                     arg))
    w("")


def main():
    out = []
    w = out.append
    w("; generated by tools/gen_ed_edit.py - do not edit")
    for name, (labels, values, _) in (("edit", common), ("num", (num_labels,
                                                                num_values,
                                                                None)),
                                      ("graph", ([], graph_values, None)),
                                      ("eg", op_eg),
                                      ("ks", op_ks), ("lfo", lfo),
                                      ("pitch", pitch)):
        write_draw_tables(w, name, labels, values)

    # One complete field table per view: shared fields, then the operator
    # view's (from OPFIELDS), then block B's (from BLOCKB_EG / BLOCKB_KS).
    alg, = (k for k, f in enumerate(common[2]) if f[3] == 6)
    w(f"ALGFIELD\tequ\t{alg}")
    w(f"OPFIELDS\tequ\t{len(common[2])}")
    w(f"EGSTEP\tequ\t{len(op_eg[2]) // 6}")
    w(f"KSSTEP\tequ\t{len(op_ks[2]) // 6}")
    assert len(shown_at) == 6 * 3 + sum(len(v[2])
                                        for v in (op_eg, op_ks, pitch))
    write_graph_fields(w, "gfl_EG", common[2] + op_eg[2] + pitch[2])
    write_graph_fields(w, "gfl_KS", common[2] + op_ks[2] + pitch[2])
    w("; pitch EG graph: pixel row by the top byte of the level")
    w(f"PEGMID\tequ\t{PEG_MID}")
    w("pegrows:")
    for i in range(0, 128, 16):
        w("\tfcb\t" + ",".join(str(peg_row(2 * v))
                              for v in range(i, i + 16)))
    w("; algorithm diagrams (gen_ed_alg.py)")
    gen_ed_alg.asm(w)
    counts = []
    for on, op in (("EG", op_eg), ("KS", op_ks)):
        w(f"BLOCKB_{on}\tequ\t{len(common[2]) + len(op[2])}")
        for bn, bb in (("LFO", lfo), ("PEG", pitch)):
            table = common[2] + op[2] + bb[2]
            counts.append(len(table))
            write_fields(w, f"fld_{on}_{bn}", table)
    w("; by opview * 2 + pitchview")
    w("fldtabs:\tfdb\tfld_EG_LFO,fld_EG_PEG,fld_KS_LFO,fld_KS_PEG")
    w("nfields:\tfcb\t" + ",".join(str(n) for n in counts))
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
    print(f"gen_ed_edit: fields per view {counts}")


if __name__ == "__main__":
    main()
