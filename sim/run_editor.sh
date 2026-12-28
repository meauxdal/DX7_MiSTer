#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Run every editor check against Yamaha v1.8, all sections side by side
# (one process each). Build the editor first: sh tools/build_editor.sh.
# Logs: sim/out/editor-<check>-<section>.log. PYTHON picks the interpreter.
# Usage: sh sim/run_editor.sh
cd "$(dirname "$0")/.." || exit 1
PYTHON=${PYTHON:-python}
mkdir -p sim/out

pids=
start() {
	log=sim/out/editor-$1-${2:-all}.log
	# shellcheck disable=SC2086
	{
		t=$(date +%s)
		"$PYTHON" "sim/check_editor_$1.py" $2
		r=$?
		echo "      $1 ${2:-all}: $(($(date +%s) - t)) s"
		exit $r
	} >"$log" 2>&1 &
	pids="$pids $!:$log"
}

for s in directory reload help name store protected cartstore recall cartridge slot operators steps; do start directory $s; done
for s in settings trips wheel foot aftertouch breath; do start function $s; done
for s in edit breakpoint panel values; do start scaling $s; done
for s in diagram eg scaling peg pegslow played keys pitchkeys; do start graphs $s; done
start pitch_eg
start pad

fail=0
for p in $pids; do
	wait "${p%%:*}" || { fail=1; echo "FAIL: ${p#*:}"; }
	cat "${p#*:}"
done
[ $fail = 0 ] && echo "run_editor: all passed"
exit $fail
