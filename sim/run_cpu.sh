#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# HD6303 checks: replay bus-cycle traces from sim/hd6303.py through
# rtl/cpu/hd6303.sv. 1) DX7 v1.8 firmware boot + factory bank + key events,
# 2) random-program fuzz covering every op code and the on-chip peripherals.
# Usage: sh sim/run_cpu.sh <DX7-V1-8.OBJ> <32-voice bank .syx>
set -e
cd "$(dirname "$0")/.."
FW=${1:-rom/DX7-V1-8/DX7-V1-8.OBJ}
BANK=${2:-rom/DX7-ROM1A.syx}
mkdir -p sim/out
python -I tools/gen_hd6303_ucode.py
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6303.sv sim/tb_hd6303.sv
python -I sim/dx7_board.py "$FW" --secs 2 --bank "$BANK" \
	--key 1.0:60:3 --key 1.3:64:8 --key 1.6:60:0 \
	--trace sim/out/cpu_trace.txt
vsim -c -quiet -lib sim/work_cpu tb_hd6303 +trace=sim/out/cpu_trace.txt \
	-do "run -all; quit -f" | grep "cycle \|tb_hd6303:"
python -I sim/cpu_fuzz.py sim/out/cpu_fuzz.txt 2000000 1
vsim -c -quiet -lib sim/work_cpu tb_hd6303 +trace=sim/out/cpu_fuzz.txt \
	-do "run -all; quit -f" | grep "cycle \|tb_hd6303:"
