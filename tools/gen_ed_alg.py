#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Lay out the on-screen editor's 32 algorithm diagrams.

Which operator modulates which, the carriers and the feedback loops are
read out of the OPS's algorithm ROM (rtl/mem/ops_alg.hex), so the picture
always shows what dx7_ops.sv plays. Each diagram is centred in WIDTH x
HEIGHT pixels: 7 x 7 boxes, carriers in the bottom row joined by a line,
the modulators above them, and a bracket on the right of the feedback loop.

gen_ed_edit.py writes them into the editor's tables with asm(). Run alone
it draws all 32 as text.
"""
import os

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
ROW, COL = 2, 11                # first cell on the Edit page
ROWS, COLS = 6, 9               # cells: all between title and operators
WIDTH, HEIGHT = COLS * 6, ROWS * 8
BOX, PITCH, STEP = 7, 8, 10     # box size, column and row spacing
LOOP = 3                        # room for the feedback bracket


def topology(number):
    """Algorithm 1-32: (carriers, {operator: modulators}, (from, to))"""
    with open(os.path.join(ROOT, "rtl", "mem", "ops_alg.hex")) as f:
        rom = [int(v, 16) for v in f.read().split()]
    none = frozenset()
    mem = fed = prev = none
    mods = {}
    for _ in range(3):          # until the registers repeat
        for k in range(6):
            op = 6 - k
            e = rom[(number - 1) * 6 + (5 if k == 0 else k - 1)]
            total = (mem if e & 16 else none) | (prev if e & 8 else none)
            sel = e >> 6
            mods[op] = {1: prev, 2: total, 3: mem, 4: fed}.get(sel, none)
            if sel == 5:
                loop_to = op
            if e & 32:
                fed = prev
                loop_from, = prev
            mem = total
            if k == 0:
                carriers = total
            prev = frozenset([op])
    return sorted(carriers), {o: sorted(m) for o, m in mods.items()}, (
        loop_from, loop_to)


def layout(number):
    """({operator: (x, y)}, [(x, y, length)] across, the same down)"""
    carriers, mods, (src, dst) = topology(number)
    targets = {o: [t for t in mods if o in mods[t]] for o in mods}
    depth = {}

    def sink(op, d):
        depth[op] = d
        for m in mods[op]:
            sink(m, d + 1)

    for c in carriers:
        sink(c, 0)
    assert len(depth) == 6

    # Columns from left to right; a modulator sits over the middle of what
    # it modulates, or its target under the middle of its modulators
    x, free = {}, 0

    def place(op):
        nonlocal free
        own = [m for m in mods[op] if len(targets[m]) == 1]
        for m in own:
            place(m)
        if own:
            x[op] = sum(x[m] for m in own) // len(own)
        else:
            x[op] = free
            free += PITCH + (LOOP + 1 if op == dst else 0)

    for c in carriers:
        place(c)
    for op in range(1, 7):
        if len(targets[op]) > 1:
            t = [x[v] for v in targets[op]]
            x[op] = sum(t) // len(t)
    right = max(x.values()) + BOX
    right = max(right, x[dst] + BOX + LOOP)
    left = (WIDTH - right) // 2
    assert left >= 0
    # the boxes and the line that joins the carriers, two pixels below
    high = STEP * max(depth.values()) + BOX + 2
    assert high <= HEIGHT
    base = (HEIGHT - high) // 2 + high - 2 - BOX
    foot = base + BOX
    box = {o: (x[o] + left, base - STEP * depth[o]) for o in x}

    across, down = [], []
    mid = BOX // 2
    done = set()
    for op in range(1, 7):      # modulators of the same operator share a bus
        group = mods[op]
        key = tuple(group)
        if not group or key in done:
            continue
        done.add(key)
        to = targets[group[0]]
        y = box[op][1] - 3
        xs = [box[o][0] + mid for o in (*group, *to)]
        if len(set(xs)) == 1:
            down.append((xs[0], y, 3))
            continue
        across.append((min(xs), y + 1, max(xs) - min(xs) + 1))
        down += [(box[m][0] + mid, y, 1) for m in group]
        down += [(box[t][0] + mid, y + 2, 1) for t in to]
    xs = [box[c][0] + mid for c in carriers]
    down += [(v, foot, 1) for v in xs]
    if len(xs) > 1:
        across.append((xs[0], foot + 1, xs[-1] - xs[0] + 1))
    else:
        down[-1] = (xs[0], foot, 2)

    bx = box[dst][0] + BOX
    top, end = box[dst][1] + 1, box[src][1] + BOX - 2
    across += [(bx, top, LOOP - 1), (bx, end, LOOP - 1)]
    down.append((bx + LOOP - 1, top, end - top + 1))
    return box, across, down


def asm(w):
    """The tables: per algorithm x, y of operators 1-6, then the lines
    across and the lines down, each list ending with $FF."""
    names = {}
    w(f"ALGPOS\tequ\t{ROW * 40 + COL}\t\t; first cell")
    w(f"ALGROWS\tequ\t{ROWS}")
    w(f"ALGCOLS\tequ\t{COLS}")
    w("algtab:")
    body = []
    for n in range(1, 33):
        box, across, down = layout(n)
        data = [v for o in range(1, 7) for v in box[o]]
        for lines in (across, down):
            data += [v for s in lines for v in s] + [255]
        body.append(f"alg_{n}:")
        for i in range(0, len(data), 12):
            body.append("\tfcb\t" + ",".join(map(str, data[i:i + 12])))
        names[n] = len(data)
        w(f"\tfdb\talg_{n}")
    for line in body:
        w(line)
    w("")
    return sum(names.values()) + 64


def main():
    for n in range(1, 33):
        box, across, down = layout(n)
        px = [[" "] * WIDTH for _ in range(HEIGHT)]

        def put(px_x, px_y, c):
            assert 0 <= px_x < WIDTH and 0 <= px_y < HEIGHT, n
            assert px[px_y][px_x] in (" ", "+", "|", "-"), (n, px_x, px_y)
            px[px_y][px_x] = c

        for o, (x, y) in box.items():
            for i in range(BOX * BOX):
                put(x + i % BOX, y + i // BOX, str(o))
        for x, y, k in across:
            for i in range(k):
                put(x + i, y, "-")
        for x, y, k in down:
            for i in range(k):
                put(x, y + i, "|")
        print("Algorithm", n, topology(n))
        print("\n".join("".join(r) for r in px))


if __name__ == "__main__":
    main()
