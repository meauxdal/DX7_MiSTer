#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# On-screen editor check: assemble sw/editor.asm, run the editor CPU and the
# video against a voice bank (sim/tb_video.sv) and write one frame as
# sim/out/video.png (480p), video15.png (240p) and nofw.png (no firmware).
# With the firmware there, sim/editor_board.py first runs it with the
# editor (panel EDIT, then EG RATE: OP6 rate 1 selected) and its RAM gives
# the Edit page, edit.png.
# Usage: sh sim/run_video.sh [bank .syx]
set -e
cd "$(dirname "$0")/.."
BANK=${1:-rom/DX7-ROM1A.syx}
sh tools/build_editor.sh
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6303.sv \
	rtl/board/dx7_editor.sv rtl/board/dx7_video.sv sim/tb_video.sv
run() {
	vsim -c -quiet -lib sim/work_cpu tb_video +bank="$BANK" "$@" \
		-do "run -all; quit -f" | tr -d '\r' | grep "tb_video\|Error\|Fatal"
}
run +out=sim/out/video.ppm
run +out=sim/out/video15.ppm +tv15k=1
run +out=sim/out/nofw.ppm +nofw=1
PNGS="video video15 nofw"
FW=rom/DX7-V1-8/DX7-V1-8.OBJ
if [ -f "$FW" ]; then
	python -I sim/editor_board.py "$FW" --bank "$BANK" --steps "P36 P20" \
		--ram sim/out/ed_ram.hex | tr -d '\r' | head -3
	run +out=sim/out/edit.ppm +ram=sim/out/ed_ram.hex
	PNGS="$PNGS edit"
fi
for f in $PNGS; do
	python -I sim/ppm2png.py sim/out/$f.ppm
done
echo "run_video: sim/out/{$(echo $PNGS | tr ' ' ',')}.png"
