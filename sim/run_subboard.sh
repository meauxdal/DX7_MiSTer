#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Sub-CPU board check: rtl/board/dx7_sub.sv (HD6805 core running the real
# mask ROM, key/panel matrix, M58990 A/D, IC5 handshake) against the
# Python board model, both with a stub main CPU and the same scripted
# session of keys, panel switches and A/D moves (sim/sub_board_ref.py).
# The two message lists ("us byte0 byte1") must be identical.
# Usage: sh sim/run_subboard.sh [hd6805s1p-a33.ic13] [ms]
set -e
cd "$(dirname "$0")/.."
ROM=${1:-rom/dx7/hd6805s1p-a33.ic13}
MS=${2:-300}
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6805.sv rtl/board/m58990.sv \
	rtl/board/dx7_sub.sv sim/tb_sub.sv
python -I sim/sub_board_ref.py "$ROM" sim/out/sub_ev.txt "$MS" \
	> sim/out/sub_ref_msgs.txt
vsim -c -quiet -lib sim/work_cpu tb_sub +rom="$ROM" +ev=sim/out/sub_ev.txt \
	+out=sim/out/sub_rtl_msgs.txt +ms="$MS" -do "run -all; quit -f" \
	| grep "tb_sub:\|Error\|cannot"
echo "model: $(wc -l < sim/out/sub_ref_msgs.txt) messages," \
	"RTL: $(wc -l < sim/out/sub_rtl_msgs.txt)"
if diff --strip-trailing-cr sim/out/sub_ref_msgs.txt sim/out/sub_rtl_msgs.txt \
	> sim/out/sub_diff.txt
then
	echo "run_subboard: messages match"
else
	echo "run_subboard: MISMATCH (sim/out/sub_diff.txt)"
	head -20 sim/out/sub_diff.txt
	exit 1
fi
