#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
cd "$(dirname "$0")/.."
out=sim/out/midi-file
mkdir -p "$out"
python3 tools/make_tx7_test.py rom/DX7-ROM1A.syx "$out"
python3 sim/check_midi_file.py "$out"
if ! verilator --binary --timing -j 4 --top-module tb_midi_file --Mdir "$out/obj" \
	-Wno-TIMESCALEMOD rtl/board/midi_file.sv sim/tb_midi_file.sv > "$out/compile.log" 2>&1; then
	cat "$out/compile.log"
	exit 1
fi
ulimit -c 0
if "$out/obj/Vtb_midi_file" > "$out/run.log" 2>&1; then
	cat "$out/run.log"
else
	rc=$?
	cat "$out/run.log"
	exit "$rc"
fi
