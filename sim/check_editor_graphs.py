#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Check the Edit page's graphics.

  diagram  all 32 algorithms and operators switched off, pixel by pixel
           against tools/gen_ed_alg.py; centred, and red while Alg is edited
  eg       envelope graphs against egs_model.py, every time scale
  scaling  scaling graphs against the curves Yamaha v1.8 computes, and
           those against the published formula
  keys     F4, T, Y, the readout and editing with graphs, against v1.8

diagram and eg need no firmware: the editor runs on a made-up RAM.

Usage: python sim/check_editor_graphs.py [diagram|eg|scaling|keys ...]
The sections are independent, so they can run side by side; default all.
"""

import random
import sys
from pathlib import Path
from types import SimpleNamespace

from check_editor_directory import Bench
from editor_board import E_HZ, KEYS, Editor, run
from egs_model import Egs

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import gen_ed_alg  # noqa: E402

EDIT = 0x1000                   # edit buffer, offset in RAM
FS = 9.4265e6 / 2 / 96
COLS, ROWS = 84, 32             # graph size in pixels
DIGITS = {1: "..#.. .##.. ..#.. ..#.. .###.",
          2: "####. ....# .###. #.... #####",
          3: "####. ....# .###. ....# ####.",
          4: "#..#. #..#. ##### ...#. ...#.",
          5: "##### #.... ####. ....# ####.",
          6: ".###. #.... ####. #...# .###."}
LOW = (127, 122, 118, 114, 110, 107, 104, 102, 100, 98,
       96, 94, 92, 90, 88, 86, 85, 84, 82, 81)


class Still:
    """A DX7 whose RAM only changes when the test changes it."""

    def __init__(self):
        self.ram = bytearray(0x1800)
        self.leds = [0xFF, 0xFF]
        self.sub = SimpleNamespace(panel=bytearray(6))
        self.cpu = SimpleNamespace(cycles=0, ram=bytearray(128))
        self.ram[0x10A1] = 1                    # edit mode
        self.ram[0x109B] = 0x3F                 # operators on

    def run(self, n):
        self.cpu.cycles += 16


def still():
    b = Still()
    ed = Editor(b, (ROOT / "sim/out/editor.bin").read_bytes())
    return b, ed


def tap(b, ed, name):
    code, extended = KEYS[name]
    run(b, ed, .1, [(0, code, extended)])


def graph(ed, op):
    """Rows of pixels of operator op's (1-6) graph"""
    return ed.pixels(9 + (op - 1) // 2 * 5, 0 if op % 2 else 20, 4, 14)


def spans(px):
    """First and last row set in every column"""
    out = []
    for x in range(COLS):
        rows = [y for y in range(ROWS) if px[y][x] == "#"]
        out.append((rows[0], rows[-1]) if rows else None)
    return out


def diagram(number, on):
    box, across, down = gen_ed_alg.layout(number)
    px = [["."] * gen_ed_alg.WIDTH for _ in range(gen_ed_alg.HEIGHT)]
    for x, y, n in across:
        for i in range(n):
            px[y][x + i] = "#"
    for x, y, n in down:
        for i in range(n):
            px[y + i][x] = "#"
    for op, (x, y) in box.items():
        digit = DIGITS[op].split()
        lit = on >> (6 - op) & 1
        for i in range(7):
            for j in range(7):
                ink = (0 < i < 6 and 0 < j < 6
                       and digit[i - 1][j - 1] == "#")
                px[y + i][x + j] = "#" if ink != lit else "."
    return ["".join(r) for r in px]


def check_diagram():
    b, ed = still()
    run(b, ed, .2)
    rnd = random.Random(1)
    for number in range(1, 33):
        on = 0x3F if number < 24 else rnd.randrange(64)
        b.ram[EDIT + 134] = number - 1
        b.ram[0x109B] = on
        run(b, ed, .12)
        got = ed.pixels(gen_ed_alg.ROW, gen_ed_alg.COL,
                        gen_ed_alg.ROWS, gen_ed_alg.COLS)
        assert got == diagram(number, on), (
            number, on, "\n".join(got))
        if on == 0x3F:
            above = next(y for y, r in enumerate(got) if "#" in r)
            below = next(y for y, r in enumerate(got[::-1]) if "#" in r)
            assert abs(above - below) <= 1, (number, above, below)
            # algorithm 1 is one of the tallest: it must clear both edges
            assert above >= 4 and below >= 4, (number, above, below)
    print("PASS: 32 algorithm diagrams, operators on and off, centred")

    def colours():
        return {ed.attr_at(gen_ed_alg.ROW + r, gen_ed_alg.COL + c)
                for r in range(gen_ed_alg.ROWS)
                for c in range(gen_ed_alg.COLS)}

    def around():
        return [ed.attr_at(r, c) for r in range(2, 9) for c in range(40)
                if not (r < 8 and 11 <= c < 20)]

    for parameter, want in ((7, 0xA4), (6, 0x84), (30, 0xA4), (6, 0x84)):
        b.ram[0x10A3] = parameter
        run(b, ed, .1)
        assert colours() == {want}, (parameter, colours())
        if parameter == 6:                  # as is the number, once drawn
            for _ in range(50):
                if ed.attr_at(4, 4) == 0xF8:
                    break
                run(b, ed, .001)
            assert ed.attr_at(4, 4) == 0xF8, "no cursor on Alg"
        assert not {0xA4, 0x84} & set(around()), "colour outside the diagram"
    b.ram[0x10A1] = 0                       # not editing at all
    run(b, ed, .1)
    b.ram[0x10A1] = 1
    b.ram[0x10A3] = 7
    run(b, ed, .1)
    tap(b, ed, "F4")                        # a new layout keeps the colour
    run(b, ed, .2)
    assert colours() == {0xA4}, colours()
    print("PASS: the diagram is yellow, and red while Alg is edited")


def envelope(params, seconds):
    """Rows covered in every column, from the EGS model at C3."""
    e = Egs()
    e.voice_pitch[0] = 7360         # C3
    e.total_level[0] = 15           # output level 99, no velocity
    e.rate_scale[0] = params[8]
    for i in range(4):
        e.eg_rate[i] = params[i] * 164 >> 8
        lv = params[4 + i]
        e.eg_level[i] = (99 - lv if lv > 19 else LOW[lv]) >> 1
    e.write(0xF1, 1)
    out, n = [], 0
    last = 0
    for x in range(COLS):
        if x == COLS // 2:
            e.write(0xF1, 2)
        lo = hi = last
        while n < (x + 1) * seconds * FS / COLS:
            e.n = n & 0x3FFF
            e.slot(0)
            n += 1
            last = e.level[0]
            lo, hi = min(lo, last), max(hi, last)
        out.append(tuple(30 - (v // 16 * 31 >> 8) for v in (hi, lo)))
    return out


def slack(params, seconds):
    """Columns that the EGS's coarse steps can shift a slow curve: up to 5
    steps of the slowest rate, which the editor draws as a smooth line."""
    q = min(r * 164 >> 8 for r in params[:4]) + (params[8] * 13 >> 3)
    tick = 2 ** max(0, 12 - (q >> 2)) / FS
    return 1 + int(5 * tick * COLS / seconds)


def near(a, b, x, w):
    """Column a[x] lies within b, give or take w columns and a row"""
    around = [b[i] for i in range(x - w, x + w + 1) if 0 <= i < COLS]
    top = min(v[0] for v in around) - 1
    bottom = max(v[1] for v in around) + 1
    return top <= a[x][0] and a[x][1] <= bottom


def check_eg():
    b, ed = still()
    run(b, ed, .1)
    tap(b, ed, "F4")
    rnd = random.Random(2)
    fixed = [[95, 29, 20, 50, 99, 95, 0, 0, 3],
             [99, 99, 99, 99, 99, 99, 99, 0, 0],
             [50, 40, 30, 30, 99, 80, 60, 0, 0],
             [99, 99, 99, 99, 0, 99, 50, 0, 7],   # silent attack
             [0, 0, 0, 0, 99, 0, 99, 0, 0],
             [40, 50, 60, 45, 70, 70, 20, 20, 5]]  # equal levels, L4 > 0
    tap(b, ed, "T")
    tap(b, ed, "T")
    worst = compared = skipped = 0
    for scale in range(6):
        if scale:
            tap(b, ed, "Y")
        seconds = .5 * 2 ** scale
        sets = fixed if scale in (0, 2) else [
            [rnd.randrange(100) for _ in range(8)] + [rnd.randrange(8)]
            for _ in range(3 if scale > 3 else 6)]
        for op, p in enumerate(sets, 1):
            base = EDIT + (6 - op) * 21
            b.ram[base:base + 8] = bytes(p[:8])
            b.ram[base + 13] = p[8]
        run(b, ed, 1.3)
        for op, p in enumerate(sets, 1):
            px = graph(ed, op)
            got, want = spans(px), envelope(p, seconds)
            w = slack(p, seconds)
            if w > COLS // 4:       # the steps are too coarse to compare
                skipped += 1
                continue
            compared += 1
            assert all(px[y][COLS // 2] == "#" for y in range(0, 30, 3))
            for x in range(COLS):
                if x == COLS // 2:              # the key-off dots
                    continue
                assert got[x] and near(got, want, x, w) and near(
                    want, got, x, w), (seconds, op, p, x, got[x], want[x],
                                    "\n".join(px))
                worst = max(worst, abs(got[x][1] - want[x][1]))
    for _ in range(2):                          # stays at 16 s
        tap(b, ed, "Y")
    assert "16 s" in ed.text().splitlines()[7]
    assert compared > 2 * skipped, (compared, skipped)
    print("PASS: envelope graphs follow the EGS model from 0.5 to 16 s (%d, "
          "%d too slow for their scale)" % (compared, skipped))


EXP = (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 14, 16, 19, 23, 27, 33, 39, 47, 56,
       66, 80, 94)


def check_scaling():
    t = Bench()
    t.panel(6)
    t.wait("voice 7", lambda: t.loaded(6))
    t.panel(36)
    t.panel(22)                                 # break point: scaling view
    t.key("F4", .1)
    odd = 0
    for voice in (6, 7, 22):
        if voice != 6:
            t.panel(37)
            t.panel(voice)
            t.wait("voice", lambda: t.loaded(voice))
            t.panel(36)
        run(t.b, t.ed, 1.5)
        for op in range(1, 7):
            i = 6 - op
            curve = t.b.ram[0x1187 + 43 * i:0x1187 + 43 * (i + 1)]
            rows = [1 + (v * 30 >> 8) for v in curve[:42]]
            got = spans(graph(t.ed, op))
            v = t.b.ram[EDIT + i * 21:EDIT + (i + 1) * 21]
            dots = 2 * ((v[8] + 20) // 3 - 1)
            for x in range(COLS):
                if x == dots:
                    continue
                y = rows[x // 2]
                span = (y, y) if x % 2 or not x else (
                    min(y, rows[x // 2 - 1]), max(y, rows[x // 2 - 1]))
                assert got[x] == span, (voice + 1, op, x, got[x], span)
            assert all(graph(t.ed, op)[y][dots] == "#"
                       for y in range(0, 30, 3))
            # Is this the curve the parameters ask for?
            level = 99 - v[16] if v[16] > 19 else LOW[v[16]]
            for g in range(42):
                n = g + 1 - (v[8] + 20) // 3
                depth, kind = (v[10], v[12]) if n > 0 else (v[9], v[11])
                n = abs(n)
                if n > 22:          # Yamaha's steps are larger there, and
                    # past 35 v1.8 reads beyond the end of its tables
                    continue
                k = n * 8 if kind in (0, 3) else EXP[n]
                k = min(127, k * depth * 329 // 128 // 256)
                want = max(0, min(127, level + (-k if kind > 1 else k)))
                off = abs(curve[g] // 2 - want)
                assert off <= 2, (voice, op, g, curve[g] // 2, want)
                odd = max(odd, off)
    print(f"PASS: scaling graphs show the firmware's curves (formula "
          f"within {odd})")


def check_keys():
    t = Bench()
    t.panel(10)
    t.wait("voice 11", lambda: t.loaded(10))
    t.panel(36)
    t.panel(20)                                 # EG rate
    t.key("F4", .3)
    op = 6 - t.ram(0x209F)
    r, c = 8 + (op - 1) // 2 * 5, 0 if op % 2 else 20
    at = 0x2000 + t.ram(0x209F) * 21

    def rows():
        return t.ed.text().splitlines()

    def shows(text):
        return rows()[r + 4].ljust(40)[c + 14:c + 20] == text

    t.wait("readout", lambda: shows("R1  %02d" % t.ram(at)))
    assert t.ed.attr_at(r + 4, c + 18) == 0xF8
    t.wait("graph", lambda: any("#" in p for p in graph(t.ed, op)))
    run(t.b, t.ed, .5)
    before, value = graph(t.ed, op), t.ram(at)
    t.key("PGDN")
    t.wait("ten steps", lambda: t.ram(at) == value - 10
           and shows("R1  %02d" % (value - 10)), 6)
    t.key("DOWN", .6)                           # level 1, as with numbers
    t.wait("level", lambda: t.ram(0x20A3) == 21
           and shows("L1  %02d" % t.ram(at + 4)))
    level = t.ram(at + 4)
    t.key("PGDN")
    t.key("PGDN")
    t.wait("level steps", lambda: t.ram(at + 4) == level - 20, 8)
    t.wait("the graph follows", lambda: graph(t.ed, op) != before, 3)
    t.key("DOWN", .6)                           # frequency coarse
    t.wait("coarse", lambda: t.ram(0x20A3) == 17
           and t.ed.attr_at(r + 3, c + 15) == 0xF8)
    assert shows("      ")
    t.key("F3", .8)                             # scaling, still graphs
    t.wait("scaling", lambda: rows()[r + 4].ljust(40)[
        c + 14:c + 16] in ("BP", "Lc"))
    t.key("F4", .4)                             # back to numbers
    assert "Lft" in rows()[9] and not any(
        "#" in p for p in graph(t.ed, op))
    t.key("F4", .3)
    t.key("F1", .3)
    assert not any(t.ed.bmp), "no graphics in the Directory"
    print("PASS: F4, readout, editing with graphs, F3, page change")


CHECKS = {"diagram": check_diagram, "eg": check_eg,
          "scaling": check_scaling, "keys": check_keys}

if __name__ == "__main__":
    for section in sys.argv[1:] or CHECKS:
        CHECKS[section]()
