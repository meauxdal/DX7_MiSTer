#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Joypad check (sim/tb_pad.sv). Build the editor first:
# sh tools/build_editor.sh. sim/check_editor_pad.py covers the program side.
set -e
cd "$(dirname "$0")/.."
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6303.sv \
	rtl/board/dx7_editor.sv rtl/board/dx7_pad.sv sim/tb_pad.sv
vsim -c -quiet -l sim/out/pad.vsim.log -lib sim/work_cpu tb_pad \
	-do "run -all; quit -f" | tr -d '\r' | grep "tb_pad\|ERROR\|Error\|Fatal" \
	| tee sim/out/pad.log
grep -q "tb_pad: PASS" sim/out/pad.log
