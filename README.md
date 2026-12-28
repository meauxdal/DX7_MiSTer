# Yamaha DX7 for MiSTer

Play a 16-voice, six-operator FM synthesizer with a USB MIDI controller or your PC keyboard. The core runs the original DX7 firmware. You can browse a bank of 32 voices, use the DX7 front panel, or edit a sound on screen while playing over MIDI.

**Work in progress.** Audio fidelity and the editor are still under development.

## Install the core and firmware

You need a DX7 RBF, your own MAME `dx7.zip` and a standard Yamaha DX7 32-voice SysEx bank (`.syx`). Yamaha firmware is not included.

1. Put `dx7.zip` in the repository root. Open a terminal there and run the [firmware extraction script](tools/make_boot_roms.py) with Python 3.

   | System | Command |
   | --- | --- |
   | Windows | `python tools/make_boot_roms.py dx7.zip` |
   | Linux or macOS | `python3 tools/make_boot_roms.py dx7.zip` |

2. Copy the RBF to `/_Devices/` on the MiSTer SD card. Create `/games/DX7/` and copy the generated files and your `.syx` bank there.

   ```text
   /_Devices/DX7_YYYYMMDD.rbf
   /games/DX7/boot0.rom
   /games/DX7/boot1.rom
   /games/DX7/DX7.nvr
   /games/DX7/ROM1A.syx
   ```

   Keep the two ROM filenames exactly as shown. The RBF date and bank name are examples.

The script checks the contents of each ZIP entry by MD5, so renamed dumps work. It writes the files to the current directory unless you supply an output folder after `dx7.zip`. If it reports a missing dump or an MD5 mismatch, check your set against these values.

| Output | Firmware | Bytes | MD5 |
| --- | --- | ---: | --- |
| `boot0.rom` | Main CPU v1.8 (`ig11469.ic14`) | 16384 | `6580f668fa67e63c22ad2617a0aaebd7` |
| `boot1.rom` | Sub-CPU (`hd6805s1p-a33.ic13`) | 2048 | `6a28bd646f9dd2bda483fb4d62009f0a` |

## Get your first sound

1. Launch DX7 from **Devices** and press `F12` to open the MiSTer on-screen display (OSD).
2. Choose **Load bank** and pick your `.syx` file. It replaces all 32 internal voices at once and restarts the synth. Set **Startup voices** to **Last bank** to load it again at every launch.
3. Set **Interface → Play**. Choose **Save Settings** to start with this bank and interface next time.
4. Close the OSD. Press **Right** to select a voice, then hold `Q` for middle C. Try `Q`, `E` and `T` together for a C major chord. No MIDI equipment is needed.

**Load bank** takes a complete 4,104-byte DX7 bank with a valid checksum, a raw 4,096-byte cartridge dump (`.bin` or `.rom`), or an 8,192-byte dump of a two-bank cartridge, of which it uses bank A. If the file is invalid, the screen shows **Bank rejected - voices unchanged** for about four seconds. This also applies to an invalid startup file when **Last bank** is selected. Loading ignores the DX7's memory protection and SysEx receive settings.

**Startup voices** decides what the internal voices are after a launch. **Battery**, the default, keeps the ones in the battery memory file (see below). **Last bank** loads the bank you picked last. MiSTer remembers that file by itself, but its row in the OSD doesn't show the name. Changing Startup voices takes effect at the next launch, after **Save Settings**.

## Keep your voices

A DX7 keeps its memory in battery-backed RAM. Here a file does that job. In the OSD, choose **Battery memory** and pick `DX7.nvr` once. MiSTer remembers it.

From then on the core saves by itself: the 32 internal voices and the Function settings one second after a change, and the current voice, including unsaved edits, within ten seconds. Opening the OSD saves at once, so do that if you want to switch off right after a change. Memory protection is on again after every start, as on a DX7.

Picking an empty file saves the current memory into it. Picking a used one replaces the current memory and restarts the synth. Any file of 8,192 zero bytes with the extension `.nvr` works, so you can keep several.

If **Startup voices** is **Last bank**, that bank replaces the saved voices at every launch, in the file too. Leave it at **Battery** to keep voices you store yourself.

## Cartridges

Under **CARTRIDGE** in the OSD, choose **Insert** and pick a 32-voice `.syx` bank, a raw 4,096-byte `.bin` or `.rom` dump, or an 8,192-byte dump of a two-bank ROM cartridge. MiSTer remembers it, and the row shows the file name from then on. To take the cartridge out, open that row and press `Backspace` in the file list.

- **Play it:** in Panel press `F7` and then a voice button. In Editor press `F3` in the Directory to see the cartridge's voices and `Enter` to load one.
- **A/B switch** is the bank switch of a two-bank cartridge. It is greyed out for the others.
- **Write protect** is the protect switch of a RAM cartridge, **On** by default. Turn it **Off** to let the DX7 write to the file. It is greyed out without a cartridge and for a read-only file. The firmware has its own protection too: in Panel press `F3`, then `-`.
- **Store a voice:** with both protections off, press `F7`, then hold `F1` and press a voice button.
- **All 32 voices:** press `F8` for Function, then `U` to save the internal voices to the cartridge or `I` to load them from it, and answer the questions with `=`. Loading needs **Memory Protect Internal** off (`F2`, then `-`). `E` formats a cartridge.

What the DX7 writes goes into the file a second later. A `.syx` file stays a valid bulk dump. **Work on a copy** if you want to keep the original.

## Play mode

**Interface → Play** turns the PC keyboard into a two-octave musical keyboard. `F11` switches between Play and Panel and Editor without opening the OSD. Press `Esc` for the Play reference card and `Esc` again to return. You can keep playing with the card open. The screen lists all 32 internal voices and highlights the current sound. Each `#` marks an active note gate. MIDI remains active, so you can also browse sounds with the arrow keys while playing a MIDI keyboard.

| Keys | Action |
| --- | --- |
| Left / Right | Previous / next internal voice, wrapping at 1 and 32 |
| Up / Down | Shift the keyboard one octave, from −1 to +2 |
| `Z S X D C V G B H N J M ,` | Lower octave, starting at MIDI note 48 by default |
| `Q 2 W 3 E R 5 T 6 Y 7 U I` | Upper octave, starting at middle C by default |

The two rows overlap at middle C (`,` and `Q`). Octave changes affect new notes. Switching interfaces releases held PC notes and resets the octave. **Changing voices can discard unsaved edits.**

Below the voices, **PB** shows pitch bend (064 at center), **MW** mod wheel (CC1), **FC** foot controller (CC4), **BC** breath (CC2) and **AT** channel aftertouch. These show the firmware input values from 000 to 127 even when a controller has no audible assignment. Sustain (CC64) has a separate on/off indicator.

## Panel and Editor

Choose **Interface → Panel and Editor** (the default) in the OSD, or press `F11` to switch between it and Play. Press `F10` to switch between the two key layouts. Check the **Panel** or **Editor** label at the top of the screen before using the function keys. Press `Esc` to turn the screen over for the active keyboard’s reference card. Press `Esc` again to return. MIDI stays live. In both layouts the PC keyboard controls the synth and you can play notes over MIDI.

### Panel keys

Press `F6` for internal memory, then press a voice button. For example, `F6` then `Q` selects voice 9. In Edit and Function the same 32 buttons select parameters.

| Keys | DX7 panel controls |
| --- | --- |
| `1 2 3 4 5 6 7 8` | Buttons 1–8 |
| `Q W E R T Y U I` | Buttons 9–16 |
| `A S D F G H J K` | Buttons 17–24 |
| `Z X C V B N M ,` | Buttons 25–32 |
| `F1` | Store |
| `F2` / `F3` | Memory Protect, internal / cartridge |
| `F4` / `F5` | Operator Select / Edit |
| `F6` / `F7` | Memory, internal / cartridge |
| `F8` | Function |
| `-` / `=` | No (−1) / Yes (+1) |
| Hold `[` / `]` | Move the data entry slider down / up |

### Editor keys

Directory, Edit and Function each have an `Esc` card. In Edit, the `E` number above the navigation keys identifies the DX7 button selected in the firmware.

The **Directory** lists the internal or the cartridge voices. Move the yellow cursor with the arrow keys and press `Enter` to load that voice. Loading a voice replaces any unsaved edits. Moving the cursor does not. **Edit** changes the current sound. **Function** changes global settings such as Poly/Mono, pitch bend and portamento. The numbers 2–7 beside these settings are DX7 panel buttons. Use Up and Down to select a setting in Editor.

| Keys | Action |
| --- | --- |
| `F1` | Switch between Directory and Edit |
| `F2` in Edit | Switch between LFO and pitch envelope (Pitch EG), which is a graph too after `F4` |
| `F3` in Edit | Switch the operator blocks between envelopes (EG) and keyboard scaling: left/right curve and depth, break point (BP) |
| `F4` in Edit | Switch the operator blocks between numbers and graphs |
| `T` / `Y` with envelope graphs | Halve / double the time shown, from 0.5 to 16 seconds |
| `F2` in Directory | Store the current voice in the highlighted slot |
| `F3` in Directory | Switch between internal and cartridge voices |
| `F4` in Directory | Recall the last edit held in the DX7 recall buffer |
| `F5` in Edit | Edit the ten-character voice name |
| `Tab` | Open Function or return to the previous page |
| `F6` / `F7` / `F8` / `F9` in Function | Open Mod Wheel / Foot / Channel Aftertouch / Breath settings. Press the same key again to go back |
| Arrow keys | Choose a voice in Directory. Move between Edit parameters. Use Up / Down in Function |
| `Enter` in Directory | Load the voice under the yellow cursor |
| `1`–`6` in Edit | Switch operators 1–6 on or off |
| `Home` / `End` in Directory | First / last voice |
| `Page Up` / `Page Down` in Directory | Switch columns, staying on the same row |
| `-` / `=` in Edit or Function | Decrease / increase by 1 |
| `Page Down` / `Page Up` in Edit or Function | Decrease / increase by 10 |
| `Home` / `End` in Edit or Function | Maximum / minimum using the DX7 data entry slider |

**Name** opens the DX7’s character entry mode. Type letters (shown in capitals), digits, spaces, hyphens or periods. Left and Right move the cursor. Each character replaces the one under the cursor. Press `Enter` or `Esc` to finish. The name stays in the edit buffer until you store the voice.

**Store and Recall** both ask for confirmation. Press `Enter` to proceed or `Esc` to cancel. Store overwrites the yellow slot in the displayed bank. First turn off internal memory protection in Panel with `F2`, then `-`, or follow the cartridge instructions above. Return to Editor with `F10`. Recall replaces the current edit with the firmware’s saved edit, for example after loading another voice.

The Edit page draws the current algorithm. The bracket on the right of an operator is the feedback loop, and an operator that is switched off loses its box.

With graphs, the arrow keys and values work as before. The selected parameter and its value appear below the operator's frequency. Envelope graphs show the note C3 without the output level, and the dotted line is where the key is released. Keyboard scaling graphs show the output level over the whole key range, and the dotted line is the break point. The pitch envelope graph has a second dotted line at level 50, where the pitch does not change.

### Joypad

A joypad drives the Editor in either key layout, but not in Play. Assign the buttons with **Define joystick buttons** in the OSD.

| Button | Action |
| --- | --- |
| D-pad | Move the cursor. Hold to repeat |
| `A` | Load the voice in Directory. Increase by 1 in Edit and Function. Hold to repeat |
| `B` | Decrease by 1. Hold to repeat |
| `X` | Internal / cartridge voices in Directory. Next view: envelopes, envelope graphs, keyboard scaling, scaling graphs in Edit, or Mod Wheel / Foot / Channel Aftertouch / Breath / general in Function |
| `Y` in Edit | Switch between LFO and Pitch EG |
| `L` / `R` | Decrease / increase by 10 |
| `Select` | Open Function or return to the previous page |
| `Start` | Switch between Directory and Edit |

The editor presses DX7 panel buttons for you. Yellow marks the requested field and red marks the firmware's current selection. Allow time for the red cursor to catch up, especially after a large change.

## Load a bank through MIDI

**Load bank** is the quick way. This one sends the file to the DX7's MIDI input instead, as a computer would, so it also takes other DX7 SysEx files, such as a single voice. It works with `.syx` files and raw 4,096-byte cartridge dumps (`.bin` or `.rom`). In **Panel**, press the keys in sequence.

1. Press `F2`, then `-` to set **Memory Protect Internal** to **Off**.
2. Press `F8` for **Function**, then `8` twice and `=` to set **MIDI SYS INFO** to **AVAIL**.
3. Press `F6` for internal memory.
4. Press `F12`, open **MIDI**, choose **Send as MIDI** and select the bank.
5. After the transfer, press `1` to select the first voice. The previous edit buffer may be silent until you select a voice.

## MIDI

### Play a MIDI file

Open **MIDI → Play MIDI file** in the MiSTer OSD and pick a Type 0
`.mid` file up to 32 KiB. Playback starts as soon as the file loads.
**MIDI → Stop playback** releases the file's held notes and sustain.

The DX7 firmware responds to file events on its configured receive channel
(channel 1 by default). Program changes select voices from the DX7's bank.
Files with DX7 voice dumps, such as the TX7 test sequences, require
**MIDI SYS INFO → AVAIL** and memory protection off, as described above.
Live MIDI inputs are paused while the file plays. The player handles
channel messages and Yamaha SysEx, and skips standalone MIDI File escape events.

### Play from a MIDI controller

Plug in the USB MIDI keyboard first, then in the MiSTer OSD set UART mode to MIDI and MidiLink to USB. (MidiLink only offers USB if the keyboard was present when you cycle the option.)

Use the pitch wheel on the same MIDI channel as your notes (channel 1 by default). Both interfaces accept standard MIDI pitch bend. The core starts at **±2 semitones**. Yamaha v1.8 uses the upper 7 bits of the wheel value.

To change the range, select **Panel and Editor**, use `F10` if needed to enter Editor, then press `Tab` for Function. Select **Pitch Bend Range** with the arrow keys and adjust with `-` or `=`. Leave **Pitch Bend Step** at 0 for smooth bends. A range of 0 disables bending, and a nonzero Step forces a 12-semitone range.

The **mod wheel** (CC1) starts at range 50 with Pitch on, Amplitude and EG Bias off. These are global Function settings. Each voice sets its own LFO speed and pitch modulation sensitivity. In Panel, press `F8` for Function, then `A` for range, `S` for pitch, `D` for amplitude or `F` for EG bias. In Editor, press `Tab` and then `F6`. Adjust with `-` or `=`. Press `F6` to return to internal voices.

**Foot control** (CC4) and **channel aftertouch** (channel pressure, D0 on channel 1) start with the same pitch-only settings as the wheel. **Breath control** (CC2) starts at range 0 with all assignments off. These settings apply across Panel, Editor and Play.

| Controller | Panel after `F8` (Range / Pitch / Amplitude / EG Bias) | Editor after `Tab` | Play |
| --- | --- | --- | --- |
| Mod wheel | `A` / `S` / `D` / `F` | `F6` | MW |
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

## Other MiSTer settings

On the **Audio & Video** page:

- **Volume boost** raises the output in 3 dB steps from 0 to +21 dB. The default is 0 dB. High settings can clip loud peaks.
- **Output filter** models the DX7's 16 kHz output filter and the way it converts one voice at a time. The default is On. Off sends the plain sum of the voices.
- **Video** selects 240p (15 kHz) or 480p (31 kHz).
- **Test tone** plays a tone straight from the sound chip, without the firmware.

On the **MIDI** page, **User port MIDI in** enables a MIDI receiver on the MiSTer user port. Leave it off for USB alone.

MIDI volume (CC 7) changes the level in 8 steps, as on the DX7. The lowest step is silent.

## License

Copyright (C) 2026 Elle Ball. This core is free software under the [GNU General Public License](LICENSE), version 2 or (at your option) any later version. The MiSTer framework in sys/ keeps its authors' copyright under the same licence, and rtl/pll* is Altera-generated IP.

No Yamaha firmware is included or built into the core: boot0.rom and boot1.rom are supplied by the user and loaded at run time.

## Credits

- The first MiSTer version was a port of TU Berlin's [RISC-V SoC FM synthesizer (`soc-riscv-synth`)](https://git.tu-berlin.de/timholzhey/soc-riscv-synth) by Tim Holzhey, Dennis Ries, Sebastian Kasch and Vladyslav Sorokin. Their FPGA design and Tim Holzhey's [DX7 C reference implementation](https://github.com/timholzhey/dx7-synthesizer) provided the starting point for getting sound working on MiSTer.
- Ken Shirriff's die readouts of the YM21280 OPS ("DX7 reverse-engineering", parts II-IV): the log-sine, exponential and algorithm ROMs in rtl/mem/ops_*.hex (tools/gen_ops_roms.py).
- Raph Levien's measurements of the DX7 envelope generator, as published in msfa (Apache-2.0) and its wiki, checked and extended with our own recordings of a TX7: the EGS constants in rtl/sound/dx7_egs.sv and sim/egs_model.py.
- MAME's dx7 driver, used as a reference for the memory map and CPU cycle counts.
- Hitachi's HD6301/HD6303 handbook (tools/gen_hd6303_ucode.py), HD6805S1 and HD44780U data sheets (the LCD font in tools/gen_lcd_font.py).
- The Editor's LED digits are our own drawing, inspired by the DSEG7 Classic Bold typeface by [keshikan](https://www.keshikan.net). No DSEG font data is included.
- The Yamaha DX7 Technical Analysis and service documentation.

LLM assistance was used in the creation of this core.
