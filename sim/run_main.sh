#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Main board check: rtl/board/dx7_main.sv (HD6303 with the real v1.8
# firmware, PPI, LCD, LEDs, sub-CPU board with the real mask ROM) against
# the Python board (sim/main_board_ref.py): boot with a voice bank in RAM,
# tap member button 5, compare the LCD and LEDs before and after.
# Usage: sh sim/run_main.sh [firmware] [sub rom] [bank .syx]
set -e
cd "$(dirname "$0")/.."
FW=${1:-rom/DX7-V1-8/DX7-V1-8.OBJ}
SUB=${2:-rom/dx7/hd6805s1p-a33.ic13}
BANK=${3:-rom/DX7-ROM1A.syx}
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6303.sv rtl/cpu/hd6805.sv \
	rtl/board/m58990.sv rtl/board/dx7_sub.sv rtl/board/dx7_4053.sv \
	rtl/board/ppi8255.sv rtl/board/hd44780.sv rtl/board/dx7_main.sv \
	sim/tb_main.sv
python -I sim/main_board_ref.py "$FW" "$SUB" "$BANK" | tr -d '\r' \
	> sim/out/main_ref.txt
vsim -c -quiet -lib sim/work_cpu tb_main +fw="$FW" +sub="$SUB" \
	+bank="$BANK" -do "run -all; quit -f" | tr -d '\r' \
	| sed -n 's/^# //p' | grep "^LCD\|^LED\|^E cycles" > sim/out/main_rtl.txt
cat sim/out/main_rtl.txt
grep -v "^E cycles" sim/out/main_ref.txt > sim/out/main_ref_cmp.txt
grep -v "^E cycles" sim/out/main_rtl.txt > sim/out/main_rtl_cmp.txt
if diff sim/out/main_ref_cmp.txt sim/out/main_rtl_cmp.txt >/dev/null
then
	echo "run_main: LCD and LEDs match the model"
else
	echo "run_main: MISMATCH; model:"
	cat sim/out/main_ref.txt
	exit 1
fi
