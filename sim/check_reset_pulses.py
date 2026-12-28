#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Isolate the muted voice reset in tx7_env4.mid without a CPU trace."""
from check_silent_stages import CancelOnTick, CancelPending, Egs


def reset(model, attack, release, phase):
    e = model()
    # Slot 80 starts idle at zero with TL=255. All targets are silent.
    e.eg_rate[20:24] = [attack, 63, 63, release]
    e.write(0xF1, 1)
    for n in range(3000):  # q38 needs ~2731 samples to fall from 512
        if n == 2:
            e.write(0xF1, 2)
        e.n = phase + n
        e.slot(80)
        if e.stage[80] == 4:
            return e.level[80]
    raise AssertionError("release never finished")


def main():
    # These are model predictions, not measurements. q12 has one tick in
    # 512 samples. q38 has six in 32, while q48 and q63 tick every sample.
    for attack in (12, 63):
        for release in (38, 48, 63):
            for model in (Egs, CancelPending, CancelOnTick):
                levels = [reset(model, attack, release, p) for p in range(512)]
                # A rise ends at 512, less up to 48 while the old rate runs on
                assert all(v == 0 or 464 <= v <= 512 for v in levels)
                expected = 512
                if attack == 12:
                    if model is Egs:
                        expected = 2
                    elif model is CancelOnTick and release == 38:
                        expected = 2 + 6 * 16
                count = levels.count(0)
                print(f"R1 q{attack}, R4 q{release}, {model.__name__}: {count}/512 at zero")
                assert count == expected


if __name__ == "__main__":
    main()
