# DX7

DX7 for MiSTer FPGA

**Work in progress.** Audio fidelity is unfinished and unverified. Editor mode is unfinished. UI is barebones. Expect bugs and rough edges.

## Files

- /_Devices/DX7*.rbf
- /games/DX7/boot0.rom
- /games/DX7/boot1.rom
- a .syx voice bank

| File      | Contents                           | Size  | MD5                              |
| --------- | ---------------------------------- | ----- | -------------------------------- |
| boot0.rom | firmware v1.8 (`ig11469.ic14`)     | 16384 | 6580f668fa67e63c22ad2617a0aaebd7 |
| boot1.rom | sub-CPU ROM (`hd6805s1p-a33.ic13`) | 2048  | 6a28bd646f9dd2bda483fb4d62009f0a |

To make both from MAME's dx7.zip: 

| OS      | Command                                   |
|---------|-------------------------------------------|
| Windows | `python tools/make_boot_roms.py dx7.zip`  |
| Linux   | `python3 tools/make_boot_roms.py dx7.zip` |

## MIDI

Plug in the USB MIDI keyboard first, then in the MiSTer OSD set UART mode to MIDI and MidiLink to USB. (MidiLink only offers USB if the keyboard was present when you cycle the option.)

Use the pitch wheel on the same MIDI channel as your notes (channel 1 by default). Both interfaces accept standard MIDI pitch bend. The core starts at **±2 semitones**. Yamaha v1.8 uses the upper 7 bits of the wheel value.

To change the range, select **Panel and Editor**, use `F10` if needed to enter Editor, then press `Tab` for Function. Select **Pitch Bend Range** with the arrow keys and adjust with `-` or `=`. Leave **Pitch Bend Step** at 0 for smooth bends. A range of 0 disables bending, and a nonzero Step forces a 12-semitone range.

The **mod wheel** (CC1) starts at range 50 with Pitch on, Amplitude and EG Bias off. These are global Function settings. Each voice sets its own LFO speed and pitch modulation sensitivity. In Panel, press `F8` for Function, then `A` for range, `S` for pitch, `D` for amplitude or `F` for EG bias. Adjust with `-` or `=`. Press `F6` to return to internal voices.

**Foot control** (CC4) and **channel aftertouch** (channel pressure, D0 on channel 1) start with the same pitch-only settings as the wheel. **Breath control** (CC2) starts at range 0 with all assignments off. These settings apply across Panel, Editor and Play.

| Controller | Panel after `F8` (Range / Pitch / Amplitude / EG Bias) | Editor after `Tab` | Play |
| --- | --- | --- | --- |
| Foot | `G` / `H` / `J` / `K` | `F7` | FC |
| Channel aftertouch | `B` / `N` / `M` / `,` | `F8` | AT |
| Breath | `Z` / `X` / `C` / `V` | `F9` | BC |

In Editor, use Up/Down to select a field. Repeat the shortcut to return to Function. Adjust with `-` or `=` in either interface. Try **ROM1A 02 BRASS 2** for vibrato. Pitch requires nonzero range, Pitch on and voice pitch sensitivity. Amplitude and EG Bias depend on operator amplitude sensitivity. EG Bias can quiet the voice when the controller is at zero.

**Sustain** (CC64) works independently of CC4. Set the pedal to send 127 down and 0 up. Yamaha v1.8 treats any nonzero value as down. Hold the pedal, release the keys, then lift the pedal to release the sustained notes. Play shows `*` while down and `-` while up.

To check the wheel, select **ROM1A 02 BRASS 2**, hold a note and sweep CC1 from 0 to 127 and back. Listen for vibrato that deepens and then stops. **ROM2B 02 SYN-LEAD 3** has higher sensitivity. Both start with zero automatic pitch modulation. With **ROM1A 31 TRAIN**, the wheel reading should still move but pitch sensitivity is zero.

In the eight factory banks checked, 238 of 256 slots have nonzero pitch modulation sensitivity. The following slots have **zero** sensitivity. All other slots can respond to pitch modulation, though short notes and voices with strong automatic modulation can make the change hard to hear.

| Bank | Voice numbers with no wheel vibrato |
| --- | --- |
| ROM1A | 31 |
| ROM1B, ROM2A, ROM4A | None |
| ROM2B | 07, 22, 31 |
| ROM3A | 02, 09 |
| ROM3B | 01, 02, 03, 04, 06, 08, 12 |
| ROM4B | 15, 20, 21, 30, 31 |

**Volume Boost** in the MiSTer OSD raises the output in 3 dB steps from 0 to +21 dB. The default is 0 dB. High settings can clip loud peaks.

## Play mode

Choose **Interface → Play** in the MiSTer OSD to see all 32 internal voices and play them from the PC keyboard. For a quick start, turn on **Auto-load Startup Bank** and choose a bank with **Select Startup Bank**. This replaces the internal voices and restarts the synth. Save settings to start in Play with that bank next time.

| Keys | Action |
| --- | --- |
| Left / Right | Previous / next internal voice, wrapping at 1 and 32 |
| Up / Down | Shift the keyboard one octave, from −1 to +2 |
| `Z S X D C V G B H N J M ,` | Lower octave, starting at MIDI note 48 by default |
| `Q 2 W 3 E R 5 T 6 Y 7 U I` | Upper octave, starting at middle C by default |

MIDI stays active. The highlighted row follows the selected voice and each `#` shows a gated voice. Switching interfaces releases the PC notes and resets the octave. Selecting another voice can discard unsaved edits.

Below the voices, **PB** shows pitch bend (064 at center), **MW** mod wheel (CC1), **FC** foot controller (CC4), **BC** breath (CC2) and **AT** channel aftertouch. These show the firmware input values from 000 to 127 even when a controller has no audible assignment. Sustain (CC64) has a separate on/off indicator.

**Panel and Editor** remains the default. Switch back to it for the original DX7 controls and use `F10` to toggle between panel and editor keys.

## Load a voice bank

For manual MIDI loading, select **Interface → Panel and Editor** and use the panel keys.

The PC keyboard is the front panel: `1`-`8`, `Q`-`I`, `A`-`K`, `Z`-`,` are voice buttons 1-32, `F1`-`F8` the mode buttons, `-`/`=` NO/YES, `[`/`]` the data slider. 

1. `F2` `-` (MEMORY PROTECT INTERNAL > set MEMORY PROTECT INTERNAL to OFF)
2. `F8` `8` `8` `=` (EDIT > MIDI > SYS INFO > set SYS INFO to AVAIL)
3. `F6` (INTERNAL VOICE)
4. Access the MiSTer OSD (`F12`) > Send Voices to MIDI In > select .syx

After loading a bank, press e.g. `1` to play voice 1 (otherwise you just get a silent, empty voice).

### Load a bank at startup

In the MiSTer OSD, choose **Select Startup Bank** and select a standard Yamaha DX7 32-voice `.syx` file. MiSTer remembers the selected path. Turn **Auto-load Startup Bank** on and choose **Save Settings**. On the next RBF launch, the core imports the bank directly into the 32 internal voice slots. The file can have any `.syx` name, including `boot.syx`.

Auto-load defaults to **Off**. MiSTer remembers the selection even while auto-load is off. If auto-load is off or the file is missing or invalid, no bank is imported. Turning auto-load on takes effect on the next core launch. To apply it immediately, turn it on and select the file again. A successful import replaces the internal bank and restarts the synth without requiring changes to the DX7's memory protect or SysEx receive settings.

For a manual SysEx load with auto-load off, follow the panel steps above and select the file with **Send Voices to MIDI In**.

## License

Copyright (C) 2026 Elle Ball. This core is free software under the GNU General Public License, version 2 or (at your option) any later version; see [LICENSE](LICENSE). The MiSTer framework in sys/ keeps its authors' copyright under the same licence, and rtl/pll* is Altera-generated IP.

No Yamaha firmware is included or built into the core: boot0.rom and boot1.rom are supplied by the user and loaded at run time.

## Credits

- Ken Shirriff's die readouts of the YM21280 OPS ("DX7 reverse-engineering", parts II-IV): the log-sine, exponential and algorithm ROMs in rtl/mem/ops_*.hex (tools/gen_ops_roms.py).
- Raph Levien's measurements of the DX7 envelope generator, as published in msfa (Apache-2.0), and the measured hold times, detune curve and amp mod scaling from Dexed (GPL-3.0): the EGS constants in rtl/sound/dx7_egs.sv and sim/egs_model.py.
- MAME's dx7 driver, used as a reference for the memory map and CPU cycle counts.
- Hitachi's HD6301/HD6303 handbook (tools/gen_hd6303_ucode.py), HD6805S1 and HD44780U data sheets (the LCD font in tools/gen_lcd_font.py).
- The Yamaha DX7 Technical Analysis and service documentation.

LLM assistance was used in the creation of this core.
