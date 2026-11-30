#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# EGS envelope check: rtl/sound/dx7_egs.sv against the Python model
# (sim/egs_model.py), every slot's EC every sample. Verilator (WSL).
set -eu
cd "$(dirname "$0")/.."
out=sim/out/egs
mkdir -p "$out"
python3 -I sim/egs_model.py gen > "$out/stim.txt"
python3 -I sim/egs_model.py run "$out/stim.txt" > "$out/ref.txt"
if ! verilator --binary --timing -j 4 --top-module tb_egs --Mdir "$out/obj" \
	-Wno-fatal rtl/sound/dx7_egs.sv sim/tb_egs.sv > "$out/compile.log" 2>&1; then
	cat "$out/compile.log"
	exit 1
fi
"$out/obj/Vtb_egs" +stim="$out/stim.txt" | grep '^[0-9]' > "$out/rtl.txt"
n=$(wc -l < "$out/ref.txt")
if cmp -s "$out/ref.txt" "$out/rtl.txt"; then
	echo "run_egs: $n samples x 96 slots (EC and F) match the model"
else
	echo "run_egs: MISMATCH (first differing sample):"
	diff "$out/ref.txt" "$out/rtl.txt" | head -4 | cut -c1-400
	exit 1
fi
