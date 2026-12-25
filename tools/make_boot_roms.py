#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Make the DX7 core's boot0.rom and boot1.rom from a MAME dx7.zip.

Members are matched by their MD5, not their names, so a renamed set
works as long as it holds the right dumps:

  boot0.rom  firmware v1.8 (ig11469.ic14), 16 KB
  boot1.rom  sub-CPU mask ROM (hd6805s1p-a33.ic13), 2 KB

It also makes DX7.nvr, an empty file for the battery-backed memory, unless
there is one already. Copy the files to games/DX7/ on the MiSTer's SD card,
but leave a DX7.nvr that is in use there alone.

Usage: python3 make_boot_roms.py dx7.zip [output folder]
"""
import hashlib
import os
import sys
import zipfile

WANTED = {
    "6580f668fa67e63c22ad2617a0aaebd7": ("boot0.rom", "firmware v1.8 (ig11469.ic14)"),
    "6a28bd646f9dd2bda483fb4d62009f0a": ("boot1.rom", "sub-CPU ROM (hd6805s1p-a33.ic13)"),
}


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__.strip().splitlines()[-1])
    src = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) == 3 else "."

    found = {}
    with zipfile.ZipFile(src) as z:
        for info in z.infolist():
            if info.is_dir() or info.file_size > 65536:
                continue
            data = z.read(info)
            md5 = hashlib.md5(data).hexdigest()
            if md5 in WANTED and md5 not in found:
                found[md5] = (info.filename, data)

    missing = [desc for md5, (_, desc) in WANTED.items() if md5 not in found]
    if missing:
        sys.exit(f"{src}: no good dump of " + " or ".join(missing)
                 + " (MD5 mismatch or missing)")

    os.makedirs(out, exist_ok=True)
    for md5, (name, desc) in WANTED.items():
        member, data = found[md5]
        path = os.path.join(out, name)
        with open(path, "wb") as f:
            f.write(data)
        print(f"{path}  <- {member}  ({desc})")
    # The core fills this in (rtl/board/dx7_nvram.sv). Never replace one: it
    # may hold somebody's voices.
    path = os.path.join(out, "DX7.nvr")
    try:
        with open(path, "xb") as f:
            f.write(bytes(8192))
        print(f"{path}  (empty battery memory)")
    except FileExistsError:
        print(f"{path}  is there already, left alone")
    print("Copy them to games/DX7/ on the MiSTer's SD card. Keep a DX7.nvr "
          "that is in use there.")


if __name__ == "__main__":
    main()
