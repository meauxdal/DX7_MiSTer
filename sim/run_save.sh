#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Battery memory and cartridge files (sim/tb_save.sv).
# sim/check_memory.py checks what the firmware does with them.
set -e
cd "$(dirname "$0")/.."
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/board/dx7_nvram.sv \
	rtl/board/dx7_cart.sv sim/hps_files.sv sim/tb_save.sv
vsim -c -quiet -l sim/out/save.vsim.log -lib sim/work_cpu tb_save \
	-do "run -all; quit -f" | tr -d '\r' \
	| grep "tb_save:\|ERROR\|Error:\|Fatal" | tee sim/out/save.log
grep -q "tb_save: PASS" sim/out/save.log
