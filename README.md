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

   The script creates a blank `DX7.nvr`. You can also use the [blank battery memory file](releases/DX7.nvr) from the releases folder. **Never overwrite an existing battery file with a blank copy when updating.**

The script checks the contents of each ZIP entry by MD5, so renamed dumps work. It writes the files to the current directory unless you supply an output folder after `dx7.zip`. If it reports a missing dump or an MD5 mismatch, check your set against these values.

| Output | Firmware | Bytes | MD5 |
| --- | --- | ---: | --- |
| `boot0.rom` | Main CPU v1.8 (`ig11469.ic14`) | 16384 | `6580f668fa67e63c22ad2617a0aaebd7` |
| `boot1.rom` | Sub-CPU (`hd6805s1p-a33.ic13`) | 2048 | `6a28bd646f9dd2bda483fb4d62009f0a` |

## Get your first sound

1. Launch DX7 from **Devices** and press `F12` to open the MiSTer on-screen display (OSD).
2. Open **Advanced → Internal memory `*.NVR`** and select `/games/DX7/DX7.nvr` once. MiSTer remembers the file. Leave **Autoload** set to **Battery** to keep your edits between sessions.
3. If you need a bank, return to the main OSD and choose **Load `*.SYX,BIN,ROM`** under **INTERNAL MEMORY** and pick your `.syx` file. This replaces all 32 internal voices and restarts the synth. Skip this step if your battery file already has the voices you want.
4. Close the OSD. After loading a bank, voice 01 is already active. Hold `Q` for middle C or play a MIDI note. Try `Q`, `E` and `T` together for a C major chord.
5. In **Voices**, move with the arrows, then press `Enter` to change sounds. Press `Esc` for the controls on any page.

**Load** copies the voices into internal memory. Storing an edit there leaves the source file untouched. Use **Advanced → Internal memory `*.NVR`** to keep those edits between sessions. A file mounted with **Insert** under **Cartridge** can be written back directly.

**Load** takes a complete 4,104-byte DX7 bank with a valid checksum, a raw 4,096-byte cartridge dump (`.bin` or `.rom`), or an 8,192-byte dump of a two-bank cartridge, of which it uses bank A. If the file is invalid, the screen shows **Bank rejected** for about four seconds and keeps the previous voices. This also applies to an invalid startup file when **Last bank** is selected. Loading ignores the DX7's memory protection and SysEx receive settings.

**Advanced → Autoload** decides what the internal voices are after a launch. **Battery**, the default, keeps the ones in the battery memory file (see below). **Last bank** loads the bank you picked last. MiSTer remembers that file by itself, but its row in the OSD doesn't show the name. Changing Autoload takes effect at the next launch, after **Save Settings**.

## Keep your voices

A DX7 keeps its memory in battery-backed RAM. Here a file does that job. In the OSD, choose **Advanced → Internal memory `*.NVR`** and pick `DX7.nvr` once. MiSTer remembers it.

From then on the core saves by itself: the 32 internal voices and the Function settings one second after a change, and the current voice, including unsaved edits, within ten seconds. Opening the OSD saves at once, so do that if you want to switch off right after a change. **INTERNAL MEMORY → Write protect** defaults to **Off** and **MIDI SYS INFO** to **AVAIL**. The cartridge file switch defaults to **On** (protected). You can temporarily change Yamaha’s own locks and SYS INFO in Panel. Resetting the synth or changing either protection switch in the OSD restores the OSD settings and enables SYS INFO. Panel cannot override a protected or read-only cartridge file.

Picking an empty file saves the current memory into it. Picking a used one replaces the current memory and restarts the synth. Any file of 8,192 zero bytes with the extension `.nvr` works, so you can keep several.

If **Autoload** is **Last bank**, that bank replaces the saved voices at every launch, in the file too. Leave it at **Battery** to keep voices you store yourself.

## Cartridges

Under **CARTRIDGE** in the OSD, choose **Insert** and pick a 32-voice `.syx` bank, a raw 4,096-byte `.bin` or `.rom` dump, or an 8,192-byte dump of a two-bank ROM cartridge. MiSTer remembers it, and the row shows the file name from then on. To take the cartridge out, open that row and press `Backspace` in the file list.

- **Play it:** in Panel press `F7` and then a voice button. In Editor press `F3` in Voices to see the cartridge's voices and `Enter` to load one.
- **Bank** selects A or B on a two-bank cartridge. It is greyed out for other cartridges.
- **Write protect** is the protect switch of a RAM cartridge, **On** by default. Turn it **Off** to let the DX7 write to the file. It is greyed out without a cartridge and for a read-only file. Switching this setting also updates the firmware’s cartridge protection.
- **Store a voice:** with protection off, use Store in Voices or, in Panel, press `F7`, then hold `F1` and press a voice button.
- **All 32 voices:** press `F8` for Function, then `U` to save the internal voices to the cartridge or `I` to load them from it, and answer the questions with `=`. Loading needs **Memory Protect Internal** off (`F2`, then `-`). `E` formats a cartridge.

What the DX7 writes goes into the file a second later. A `.syx` file stays a valid bulk dump. **Work on a copy** if you want to keep the original.

## Playing in Editor

**Editor** is the default, including when upgrading from an older Interface setting. To use the original DX7 switches, choose **Advanced → Interface → DX7 Panel** in the OSD. The header shows which keyboard is active. F10 and F11 no longer switch interfaces.

| Keys | Action |
| --- | --- |
| `Z S X D C V G B H N J M ,` | Lower octave, starting at MIDI note 48 |
| `Q 2 W 3 E R 5 T 6 Y 7 U I` | Upper octave, starting at middle C |
| `[` / `]` | Down / up an octave (−1 through +2), for new notes |
| Hold `Space` | Sustain, independent of the MIDI pedal |

Comma and Q share middle C at octave +0. Keep playing across Voices, Edit, Function, their controls cards and Store/Recall confirmations. Press `Esc` again to close a card. Name entry and Panel release the musical PC keys and leave MIDI active.

The monitor below Voices follows the playing sound. The amber lights show the 16 gates. **Vel** holds the last nonzero strike velocity until the synth resets. The bars show modulation, foot, breath, channel pressure and pitch bend, even with no audible assignment. The MIDI lamp indicates input activity.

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

**Voices** shows 32 slots. The amber bar follows the cursor and the separate marker stays beside the loaded voice. Browsing leaves edits intact. **Loading another voice can discard unsaved edits.** Edit changes the current sound. Function changes global settings.

| Keys | Action |
| --- | --- |
| `F1` | Switch between Voices and Edit |
| `F2` in Edit | Switch between LFO and pitch envelope (Pitch EG), which is a graph too after `F4` |
| `F3` in Edit | Switch the operator blocks between envelopes (EG) and keyboard scaling: left/right curve and depth, break point (BP) |
| `F4` in Edit | Switch the operator blocks between numbers and graphs |
| `F6` / `F7` with envelope graphs | Halve / double the time shown, from 0.5 to 16 seconds |
| `F2` in Voices | Store the current voice in the highlighted slot |
| `F3` in Voices | Switch between internal and cartridge voices |
| `F4` in Voices | Recall the last edit held in the DX7 recall buffer |
| `F5` in Edit | Edit the ten-character voice name |
| `Tab` | Open Function or return to the previous page |
| `F6` / `F7` / `F8` / `F9` in Function | Open Mod Wheel / Foot / Channel Aftertouch / Breath settings. Press the same key again to go back |
| Arrow keys | Choose a voice in Voices. Move between Edit parameters. Use Up / Down in Function |
| `Enter` in Voices | Load the voice under the amber cursor |
| `Shift` + `1`–`6` in Edit | Switch operators 1–6 on or off |
| `Home` / `End` in Voices | First / last voice |
| `Page Up` / `Page Down` in Voices | Switch columns, staying on the same row |
| `-` / `=` in Edit or Function | Decrease / increase by 1 |
| `Page Down` / `Page Up` in Edit or Function | Decrease / increase by 10 |
| `Home` / `End` in Edit or Function | Maximum / minimum using the DX7 data entry slider |

**Name** opens the DX7’s character entry mode. Type letters (shown in capitals), digits, spaces, hyphens or periods. Left and Right move the cursor. Each character replaces the one under the cursor. Press `Enter` or `Esc` to finish. The name stays in the edit buffer until you store the voice.

**Store and Recall** both ask for confirmation. Press `Enter` to proceed or `Esc` to cancel. Store overwrites the amber slot in the displayed bank. Check the OSD protection switch for the destination. Recall replaces the current edit with the firmware’s saved edit, for example after loading another voice.

The Edit page draws the current algorithm. The bracket on the right of an operator is the feedback loop, and an operator that is switched off loses its box.

With graphs, the arrow keys and values work as before. The selected parameter and its value appear below the operator's frequency. Envelope graphs show the note C3 without the output level, and the dotted line is where the key is released. Keyboard scaling graphs show the output level over the whole key range, and the dotted line is the break point. The pitch envelope graph has a second dotted line at level 50, where the pitch does not change.

### Joypad

A joypad drives the Editor in either key layout. Assign the buttons with **Define joystick buttons** in the OSD. Use the physical D-pad for directions so the sticks stay free for playing.

| Button | Action |
| --- | --- |
| D-pad | Move the cursor. Hold to repeat |
| `A` (Yes) | Load the voice in Voices. Increase by 1 in Edit and Function. Hold to repeat |
| `B` (No) | Decrease by 1. Hold to repeat |
| `X` | Internal / cartridge voices in Voices. Next view: envelopes, envelope graphs, keyboard scaling, scaling graphs in Edit, or Mod Wheel / Foot / Channel Aftertouch / Breath / general in Function |
| `Y` in Edit | Switch between LFO and Pitch EG |
| `L` / `R` | Decrease / increase by 10 |
| `Select` | Open Function or return to the previous page |
| `Start` | Switch between Voices and Edit |

The editor presses DX7 panel buttons for you. Yellow marks the requested field and red marks the firmware's current selection. Allow time for the red cursor to catch up, especially after a large change.

#### Sticks and triggers

Open **Input** in the OSD to assign each player 1 axis to Pitch, Mod (CC1), Foot (CC4), Breath (CC2), Touch (channel aftertouch) or Off. These drive the DX7's local controls in either key layout. The CC numbers identify the corresponding MIDI functions.

| Axis | Default |
| --- | --- |
| Left X | Bend pitch left or right. Release to return to tune |
| Left Y | Push up for modulation, including while bending |
| Right X | Push right for foot control |
| Right Y | Push up for breath control |
| LT / RT | Off. Assign both to Pitch for separate down and up triggers |

For pitch, left and down lower the note, right and up raise it. Other assignments increase from zero when you push right, push up or squeeze a trigger. If several axes drive one control, the strongest wins in each direction.

Watch the meters in **Voices** while you play. Breath starts with no audible effect. Press `Tab` then `F9` in Editor to raise its range and switch on an assignment.

## Load a bank through MIDI

**Load** is the quick way. This one sends the file to the DX7's MIDI input instead, as a computer would, so it also takes other DX7 SysEx files, such as a single voice. It works with `.syx` files and raw 4,096-byte cartridge dumps (`.bin` or `.rom`). The default settings allow SysEx and internal writes.

1. If necessary, turn **INTERNAL MEMORY → Write protect** off in the OSD. If you disabled SYS INFO in Panel, press `F8`, then `8` twice and `=` to restore **AVAIL**.
2. In the OSD open **MIDI → Send SysEx** and select the file.
3. After a bank transfer, choose a voice in Voices and press `Enter`. The previous edit buffer may be silent until you select a voice.

## MIDI

### Play a MIDI file

Open **MIDI → Play `*.MID`** in the MiSTer OSD and pick a Type 0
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

**MIDI → User I/O MIDI** defaults to **Enabled**, including on the first launch after upgrading from the input-only version. With a compatible MiSTer MIDI adapter, the core receives on `USER_IN[0]` and sends the DX7's MIDI output on `USER_OUT[1]`. USB MIDI remains available. The two inputs share one receiver, so send from only one source at a time.

If you use the User I/O port for another accessory, choose **Disabled** and save your settings. This ignores the adapter input and releases the output pin. MidiLink still works.

Use the pitch wheel on the same MIDI channel as your notes (channel 1 by default). Both interfaces accept standard MIDI pitch bend. The core starts at **±2 semitones**. Yamaha v1.8 uses the upper 7 bits of the wheel value.

To change the range, in Editor press `Tab` for Function. Select **Pitch Bend Range** with the arrow keys and adjust with `-` or `=`. Leave **Pitch Bend Step** at 0 for smooth bends. A range of 0 disables bending, and a nonzero Step forces a 12-semitone range.

The **mod wheel** (CC1) starts at range 50 with Pitch on, Amplitude and EG Bias off. These are global Function settings. Each voice sets its own LFO speed and pitch modulation sensitivity. In Panel, press `F8` for Function, then `A` for range, `S` for pitch, `D` for amplitude or `F` for EG bias. In Editor, press `Tab` and then `F6`. Adjust with `-` or `=`. Press `F6` again for general Function settings.

**Foot control** (CC4) and **channel aftertouch** (channel pressure, D0 on channel 1) start with the same pitch-only settings as the wheel. **Breath control** (CC2) starts at range 0 with all assignments off. These settings apply in both interfaces.

| Controller | Panel after `F8` (Range / Pitch / Amplitude / EG Bias) | Editor after `Tab` | Voices meter |
| --- | --- | --- | --- |
| Mod wheel | `A` / `S` / `D` / `F` | `F6` | Mod |
| Foot | `G` / `H` / `J` / `K` | `F7` | Foot |
| Channel aftertouch | `B` / `N` / `M` / `,` | `F8` | Touch |
| Breath | `Z` / `X` / `C` / `V` | `F9` | Breath |

In Editor, use Up/Down to select a field. Repeat the shortcut to return to Function. Adjust with `-` or `=` in either interface. Try **ROM1A 02 BRASS 2** for vibrato. Pitch requires nonzero range, Pitch on and voice pitch sensitivity. Amplitude and EG Bias depend on operator amplitude sensitivity. EG Bias can quiet the voice when the controller is at zero.

**Sustain** (CC64) works independently of CC4. Set the pedal to send 127 down and 0 up. Yamaha v1.8 treats any nonzero value as down. Hold the pedal, release the keys, then lift the pedal to release the sustained notes. The Sustain label lights while either Space or the pedal is down.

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
- **Video mode** selects 240p (15 kHz) or 480p (31 kHz).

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
