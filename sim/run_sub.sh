#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# HD6805 checks: replay step traces from sim/hd6805.py through
# rtl/cpu/hd6805.sv. 1) the real sub-CPU ROM in the board sim (power-up
# scan, A/D, key presses at different velocities), 2) random-program fuzz
# covering every op code, the timer options and the interrupts.
# Usage: sh sim/run_sub.sh [DX7-V1-8.OBJ] [32-voice bank .syx]
set -e
cd "$(dirname "$0")/.."
FW=${1:-rom/DX7-V1-8/DX7-V1-8.OBJ}
BANK=${2:-rom/DX7-ROM1A.syx}
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6805.sv sim/tb_hd6805.sv
python -I sim/dx7_board.py "$FW" --secs 2 --bank "$BANK" \
	--key 1.0:60:3 --key 1.3:64:8 --key 1.6:60:0 --key 1.7:64:0 \
	--sub-trace sim/out/sub_trace.txt | tail -1
vsim -c -quiet -lib sim/work_cpu tb_hd6805 +trace=sim/out/sub_trace.txt \
	-do "run -all; quit -f" | grep "step \|tb_hd6805:"
python -I sim/sub_fuzz.py sim/out/sub_fuzz.txt 2000000 1
vsim -c -quiet -lib sim/work_cpu tb_hd6805 +trace=sim/out/sub_fuzz.txt \
	-do "run -all; quit -f" | grep "step \|tb_hd6805:"
