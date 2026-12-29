#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# On-screen editor check: assemble sw/editor.asm, run the editor CPU and the
# video against a voice bank (sim/tb_video.sv) and write one frame as
# sim/out/video.png (480p), video15.png (240p) and nofw.png (no firmware).
# With the firmware there, sim/editor_board.py first runs it with the
# editor (panel EDIT, then EG RATE: OP6 rate 1 selected) and its RAM gives
# the Edit page, edit.png. Panel E23 gives the keyboard scaling view, ks.png.
# F4 then gives the graphs, graph.png: that frame must equal the picture
# sim/editor_board.py makes of its own editor, pixel by pixel.
# The simulations run side by side.
# Usage: sh sim/run_video.sh [bank .syx]
set -e
cd "$(dirname "$0")/.."
BANK=${1:-rom/DX7-ROM1A.syx}
sh tools/build_editor.sh
mkdir -p sim/out
[ -d sim/work_cpu ] || vlib sim/work_cpu >/dev/null
vlog -sv -quiet -work sim/work_cpu rtl/cpu/hd6303.sv \
	rtl/board/dx7_editor.sv rtl/board/dx7_video.sv rtl/board/dx7_play_display.sv rtl/board/dx7_play_keys.sv sim/tb_video.sv
run() {		# picture name, simulator arguments
	name=$1
	shift
	vsim -c -quiet -l "sim/out/$name.vsim.log" -lib sim/work_cpu tb_video \
		+bank="$BANK" +out="sim/out/$name.ppm" "$@" \
		-do "run -all; quit -f" | tr -d '\r' | grep "tb_video\|Error\|Fatal"
}
fw_run() {	# picture name, panel steps: firmware first, then the picture
	python -I sim/editor_board.py "$FW" --bank "$BANK" --boot 2 \
		--steps "$2" --ram "sim/out/$1_ram.hex" >"sim/out/$1.log"
	run "$1" +ram="sim/out/$1_ram.hex"
}
graph_run() {
	python -I sim/editor_board.py "$FW" --bank "$BANK" --boot 2 \
		--steps "P36 P20" --ram sim/out/graph_ram.hex >sim/out/graph.log &
	python -I sim/editor_board.py "$FW" --bank "$BANK" --boot 2 \
		--steps "P36 P20 F4" --picture sim/out/graph_want.ppm \
		>sim/out/graph_want.log &
	wait
	# F4 is key 00C; six graphs, one a frame
	run graph +ram=sim/out/graph_ram.hex +key=00C +frames=9
}
FW=rom/DX7-V1-8/DX7-V1-8.OBJ
PNGS="video video15 nofw"
# old pictures must not pass for new ones
for f in $PNGS edit ks graph graph_want; do : >"sim/out/$f.ppm"; done
run video &
run video15 +tv15k=1 &
run nofw +nofw=1 &
if [ -f "$FW" ]; then
	fw_run edit "P36 P20" &
	fw_run ks "P36 P22" &
	graph_run &
	PNGS="$PNGS edit ks graph"
fi
wait
for f in $PNGS; do
	python -I sim/ppm2png.py sim/out/$f.ppm
done
[ ! -f "$FW" ] || python -I -c "
import sys
def ppm(name, w, h):
    d = open('sim/out/%s.ppm' % name, 'rb').read()
    assert len(d) >= w * h * 3, name
    d = d[-w * h * 3:]
    return [d[y * w * 3:(y + 1) * w * 3] for y in range(h)]
got = [r[80 * 3:560 * 3] for r in ppm('graph', 640, 480)[32:448]]
want = ppm('graph_want', 480, 416)
bad = [y for y in range(32, 416) if got[y] != want[y]]
sys.exit('run_video: graph.png differs in lines %s' % bad if bad else 0)
"
echo "run_video: sim/out/{$(echo $PNGS | tr ' ' ',')}.png"
