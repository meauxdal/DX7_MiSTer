# DX7

1983 Yamaha DX7 for MiSTer FPGA.

WIP

## how to use

- /_Devices/DX7*.rbf
- /games/DX7/boot0.rom
- /games/DX7/boot1.rom

To make both files from MAME's `dx7.zip`: `python3 tools/make_boot_roms.py dx7.zip`

## files

| File      | Contents                         | Size  | MD5                              |
|-----------|----------------------------------|-------|----------------------------------|
| boot0.rom | firmware v1.8 (ig11469.ic14)     | 16384 | 6580f668fa67e63c22ad2617a0aaebd7 |
| boot1.rom | sub-CPU ROM (hd6805s1p-a33.ic13) | 2048  | 6a28bd646f9dd2bda483fb4d62009f0a |

## license

Copyright (C) 2026 Elle Ball. This core is free software under the GNU General Public License, version 2 or (at your option) any later version; see [LICENSE](LICENSE). The MiSTer framework in `sys/` keeps its authors' copyright under the same licence, and `rtl/pll*` is Altera-generated IP.

No Yamaha firmware is included or built into the core: `boot0.rom` and `boot1.rom` are supplied by the user and loaded at run time.

## credits

- Ken Shirriff's die readouts of the YM21280 OPS ("DX7 reverse-engineering", parts II-IV): the log-sine, exponential and algorithm ROMs in `rtl/mem/ops_*.hex` (`tools/gen_ops_roms.py`).
- Raph Levien's measurements of the DX7 envelope generator, as published in msfa (Apache-2.0), and the measured hold times, detune curve and amp mod scaling from Dexed (GPL-3.0): the EGS constants in `rtl/sound/dx7_egs.sv` and `sim/egs_model.py`.
- MAME's `dx7` driver, used as a reference for the memory map and CPU cycle counts.
- Hitachi's HD6301/HD6303 handbook (`tools/gen_hd6303_ucode.py`), HD6805S1 and HD44780U data sheets (the LCD font in `tools/gen_lcd_font.py`).
- The Yamaha DX7 Technical Analysis and service documentation.
