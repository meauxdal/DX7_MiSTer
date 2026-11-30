#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# OPS check: rtl/sound/dx7_ops.sv against the Python model
# (sim/ops_model.py), driven by hand-written EGS inputs from
# sim/gen_ops_stim.py. Compares every voice output and the summed sample,
# every sample.
set -e
cd "$(dirname "$0")/.."
mkdir -p sim/out
python -I tools/gen_ops_roms.py
python -I sim/gen_ops_stim.py > sim/out/ops_stim.txt
python -I sim/ops_model.py sim/out/ops_stim.txt | tr -d '\r' \
	> sim/out/ops_ref.txt
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/sound/dx7_ops.sv sim/tb_ops.sv
vsim -c -quiet -lib sim/work_cpu tb_ops +stim=sim/out/ops_stim.txt \
	-do "run -all; quit -f" | tr -d '\r' | sed -n 's/^# //p' \
	| grep '^[0-9][0-9]* -*[0-9][0-9]* ' > sim/out/ops_rtl.txt
n=$(wc -l < sim/out/ops_ref.txt)
if diff sim/out/ops_ref.txt sim/out/ops_rtl.txt >/dev/null; then
	echo "run_ops: $n samples x 16 voices match the model"
else
	echo "run_ops: MISMATCH (first differences):"
	diff sim/out/ops_ref.txt sim/out/ops_rtl.txt | head -10
	exit 1
fi
