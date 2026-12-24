#!/bin/sh
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Assemble sw/editor.asm (with the Edit page tables that
# tools/gen_ed_edit.py writes to sim/out/edit_page.inc) into
# rtl/mem/editor.hex (16384 lines, one byte each, for $C000-$FFFF) with the
# Macro Assembler AS. ASL can point at another install; the default is the
# Windows build in C:\Tools\asl.
# Usage: sh tools/build_editor.sh
set -e
cd "$(dirname "$0")/.."
ASL=${ASL:-/c/Tools/asl/bin}
mkdir -p sim/out
python -I tools/gen_ed_edit.py sim/out/edit_page.inc | tr -d '\r'
"$ASL/asl.exe" -q -L -i sim/out -olist sim/out/editor.lst \
	-o sim/out/editor.p sw/editor.asm
"$ASL/p2bin.exe" -q -r '$C000-$FFFF' -l 0xFF sim/out/editor.p \
	sim/out/editor.bin
python -I -c "
import sys
b = open('sim/out/editor.bin', 'rb').read()
assert len(b) == 16384, len(b)
open('rtl/mem/editor.hex', 'w', newline='\n').write(
    ''.join('%02X\n' % v for v in b))
"
echo "build_editor: rtl/mem/editor.hex"
