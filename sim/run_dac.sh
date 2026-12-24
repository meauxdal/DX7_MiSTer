#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# DAC check: the constants and response of sim/dac_model.py against the
# circuit, then rtl/sound/dx7_dac.sv against the model, every output.
set -e
cd "$(dirname "$0")/.."
mkdir -p sim/out
python -I sim/dac_model.py
python -I sim/dac_model.py stim | tr -d '\r' > sim/out/dac_stim.txt
python -I sim/dac_model.py ref sim/out/dac_stim.txt | tr -d '\r' \
	> sim/out/dac_ref.txt
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/sound/dx7_dac.sv sim/tb_dac.sv
vsim -c -quiet -lib sim/work_cpu tb_dac +stim=sim/out/dac_stim.txt \
	-do "run -all; quit -f" | tr -d '\r' | sed -n 's/^# //p' \
	| grep '^-*[0-9][0-9]*$' > sim/out/dac_rtl.txt
if cmp -s sim/out/dac_ref.txt sim/out/dac_rtl.txt; then
	echo "run_dac: $(wc -l < sim/out/dac_ref.txt) outputs match the model"
else
	echo "run_dac: MISMATCH (first differences):"
	diff sim/out/dac_ref.txt sim/out/dac_rtl.txt | head -10
	exit 1
fi
