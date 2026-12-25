#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Run the 31,250-baud MIDI-to-audio test with Verilator and the local ROMs.
# Pass +startup_bank to check banks picked in the OSD and the one sent at launch.
# Pass +volume_boost to check gain and clipping at the core audio outputs.
# Pass +dac to check MIDI volume and the output filter option.
# Pass +play to test the PC keyboard and save sim/out/midi/play.ppm.
# Pass +bend to check MIDI pitch bend on a held note.
# Pass +levels to check controller amplitude and EG bias on an AMS 3 carrier.
# Pass +wheel to check CC1, CC4, pressure, sustain and capture Play controller values.
# Pass +memory to start with a battery memory file and use a cartridge file.
set -eu
cd "$(dirname "$0")/.."
out=sim/out/midi
mkdir -p "$out"
printf '`define BUILD_DATE "sim"\n' > "$out/build_id.v"

# The paths in files.qip are relative to the project and contain no spaces.
sources=$(awk '$3 == "SYSTEMVERILOG_FILE" { print $4 }' files.qip)
if ! verilator --binary --timing -j 4 --top-module tb_system --Mdir "$out/obj" \
	"-I$out" -Wno-fatal -Wno-PINMISSING -Wno-TIMESCALEMOD \
	sim/stubs/stubs.sv sim/hps_files.sv $sources sim/tb_midi_audio.sv > "$out/compile.log" 2>&1; then
	cat "$out/compile.log"
	exit 1
fi

ulimit -c 0
if "$out/obj/Vtb_system" "$@" > "$out/run.log" 2>&1; then
	cat "$out/run.log"
else
	rc=$?
	cat "$out/run.log"
	exit "$rc"
fi
