# On-screen voice editor (YRM-103 style)

Goal: a TV screen that works like Yamaha's 1984 MSX "DX7 Voicing Program" (YRM-103, refs/YRM103.pdf; colour screenshots in refs/Yamaha YRM13 (103) ... .pdf), so the core can be driven without squinting at the LCD. It should be close in spirit, not a pixel copy. The real firmware stays in charge: the screen only reads its RAM and presses its buttons.

## What YRM-103 does (from the manual)

- Two displays, F1 toggles: **Directory** (48 voice names in 3 columns, F-key menu at the bottom) and **Edit**.
- Edit screen = 8 blocks: A (name, ALG diagram, transpose, feedback, osc sync) top left, B (LFO, or Pitch EG with SELECT) top right, C1-C6 (one per operator) below in a 2x3 grid.
- Per operator block: EG rates/levels as numbers + bars, output level bar, detune, Frq coarse.fine. SELECT swaps to keyboard scaling (BP, L/R curve + depth, Krs, Ams, Kvs). GRAPH swaps numbers for an EG or scaling curve graph. SHIFT+SELECT/GRAPH applies the same view to all six.
- TAB replaces C1-C6 with function parameters (Poly/Mono, pitch bend, portamento, mod wheel, foot, breath, aftertouch).
- Keys: arrows move the cursor, SHIFT+arrow jumps between blocks, HOME = -1/NO, DEL = +1/YES, INS+HOME/DEL = ±10, SPACE = undo the pending change, 1-6 toggle operators (orange = on, blue = off). Every parameter label carries its DX7 button (E8 = edit button 8, F2 = function button 2).
- Sync: picking a voice on the DX7 panel loads it into the editor too, so the screen always matches what you hear.

## Design

### 1. Screen geometry (CRT safe)

- A 40 x 26 character grid, 12 x 16 page pixels per cell = 480 x 416, centred on the 640 x 480 page (x 80..559, y 32..447). In 240p that is 208 of 240 lines and 75% of the active width: inside the usual overscan on a consumer CRT, with a plain border colour around it like the MSX.
- Rows 0-1, cells 12-27: the real 16 x 2 LCD (HD44780 DDRAM with A00 font and CGRAM, drawn live by the video hardware) as the "message area", the place YRM-103 had one. The left side shows Voice and the two seven-segment digits in cells 7-10, drawn by dx7_video.sv straight from the LED latches. DX7 and the keyboard owner (Panel or Editor) start at cell 31 on the right. Rows 2-25: the editor (24 rows, the MSX screen height).
- Editor program ROM is 24 KB at $A000-$FFFF. The 6×8 font is shared with the performance overlay. Palette entries 2 and 3 are membrane green and amber. The LCD has its own colours.
- The monitor and piano use the same three pixel stages as the text raster. They stay inside the grid and use doubled logical pixels, including the last row beyond the 1,024-cell bitmap.

### 2. Reading state: a second port on the main RAM

- The main RAM ($1000-$27FF) is already FPGA block RAM; make it true dual port and give the editor a read-only port. Nothing the firmware sees changes.
- Everything the screen needs is there (symbols from the v1.8 disassembly):
  - $1000-$1FFF internal voices, 32 x 128 bytes packed (names at +118); cartridge voices come later with the cartridge.
  - $2000 M_PATCH_BUFFER_EDIT (unpacked edit buffer), $209B operator on/off, $209F selected operator.
  - $20A1 M_INPUT_MODE, $20A3 current edit parameter, $20A8 current function parameter, $20A4 memory select mode, $20A5 modified flag, $20A2 last button.
- "Selections elsewhere are seeded": when the panel (or MIDI) changes the mode, parameter or operator, the editor moves its cursor/screen to match. The DX7 is the single source of truth, so there is nothing to merge.

### 3. Changing state: press the DX7's own buttons

- The editor injects switch events into dx7_sub.sv alongside the PC-keyboard panel: moving the cursor onto a parameter presses that parameter's edit/function button (and OP SELECT for the operator), minus/equals press NO/YES, ±10 repeats them, picking a voice in the Voices presses MEMORY INT + its number.
- So the firmware does every edit itself: the LCD, LEDs, memory protect and "modified" state all behave as on the real synth. No SysEx needed. (Fallback for jumps the buttons can't do cheaply: SysEx parameter change into MIDI in, which the firmware also accepts.)

### 4. Who draws the screen: a small editor CPU

- Number formats (note names, curve names, frequency ratios from coarse/fine, fixed-mode Hz), bars, 32 ALG diagrams and cursor logic are a program's job, not a state machine's. Recommendation: a second instance of our own HD6303 RTL (already verified, no new third-party code) running our own editor program from a small ROM, writing a 40 x 26 char/attr RAM that the video renders. It plays the role of the CX5M.
- Alternatives: fixed-function RTL walking a field table (no CPU, but every format becomes hardware), or a Z80 (the CX5M's real CPU; needs a third-party core such as T80).
- Toolchain for the 6303 program: the Macro Assembler AS (asl, supports 6301/6303), assembled in a sim/tools step into a .hex like our other ROMs.

### 5. Input

- Interface bit 22 selects Editor (default) or DX7 Panel. Legacy bit 17 is ignored. F10/F11 have no switching role.
- Musical keys go to the timed 6805 contacts before the Editor event latch. KEYF bit 2 snapshots Shift at make. VIEWIO ($5008) selects Name (bit 0), the Voices monitor (bit 1) or card piano (bit 2). Name and Panel release contacts and Space. Brackets transpose only new notes.
- MiSTer joypad too, for couch use on a CRT: d-pad = cursor, A/B = YES/NO, shoulders = ±10 / block jump, Start = Voices/Edit, Select = SELECT/TAB.
- Graphics as built (phase 4): a 6 bit x 8192 graphics memory in `dx7_editor.sv` ($8000-$9FFF, write only) that `dx7_video.sv` lays over the characters in each cell's foreground colour. It covers all but the last 16 cells of the help rows.
- Algorithm diagrams: `tools/gen_ed_alg.py` reads the connections, carriers and feedback out of the OPS's algorithm ROM (`rtl/mem/ops_alg.hex`), so the diagram shows what the core plays. They are always on the Edit page, cells 11-19 of rows 2-7, each centred there: yellow, or red while the algorithm is being edited.
- F4 swaps the numbers and the graphs of all six operators, for the EG and the scaling view alike. The cursor fields and their order are the same in both; in the graph view the selected one shows in the block's fourth row. A graph is redrawn when its parameters change, at most one operator per frame.
- EG graphs: `editor.asm` steps the same envelope rules as `sim/egs_model.py`, for a note at C3 (as YRM-103 did) and output level 99. The full width is 0.5-16 s (F6 / F7, 2 s at first) and the key is always released half way, so that the release stays visible. YRM-103 kept key-off at 1 s and let you move it.
- Scaling graphs: the firmware's own finished curves at $2187 (43 groups of three notes per operator, output level included); nothing is recalculated. With a very low break point the last few groups jump: v1.8 reads past the end of its 36-entry curve tables there, so a DX7 does this too.
- Pitch EG graph: with F4's graphs on, F2 shows it in block B, the same size as the operators' and on the same time scale (F6 / F7), with the selected rate or level beside it. It is computed from the rates and levels the firmware itself plays ($2160), by v1.8's own rule: one step every 6335 cycles (186 a second). It starts and ends at level 4. The rows follow the levels 0-99 as edited, with a dotted line at 50, no change of pitch; in cents, the outer levels are further apart than drawn. `check_editor_graphs.py played` compares it with a note the firmware plays.
- The editor's ROM is 24 KB ($A000-$FFFF) since the cartridge view; about 7 KB of it is free.
- Voices: F3 (or X on the pad) switches between the internal voices and the cartridge's, which the editor reads at $6000-$6FFF. Enter then presses MEMORY INT or MEMORY CARTRIDGE and the number. When the firmware moves to a voice in the other memory, the list follows. The marker and cursor are independent.
- Voices F2 stores to the highlighted slot through MEMORY INT/CRT and STORE held with the number. F4 recalls through FUNCTION, 9, YES, YES. Both wait for Enter or Esc. Edit F5 presses E32 and holds EDIT for character entry. The editor queues switch codes and highlights the character at the firmware’s $F9 pointer. The LCD models implement cursor shifts for this mode.
- STAT bits 4–6 indicate rejection, populated internal memory and manual import feedback. Manual import clears program, mode, selection, modified flag and source ($209D/$20A1/$20A4/$20A5/$20AF) before reset release. Last bank retains restored selection. Rejected files never start the copy.
- Joypad as built: `rtl/board/dx7_pad.sv` turns pad presses into the editor's key events and waits for the editor to take each one. It works in both key layouts. The d-pad, A and B repeat after 400 ms, every 110 ms, because the editor needs 100 ms per DX7 button press. A and X have codes of their own ($91, $92), since what they do depends on the page: A loads a voice in the Voices and is +1 elsewhere; X steps through the page's views (in Edit: EG, EG graphs, scaling, scaling graphs). Block jumps and operator on/off are not on the pad. `sh sim/run_pad.sh` checks the hardware side, `sim/check_editor_pad.py` (part of `run_editor.sh`) the program side.
- In Editor, F1 flips Voices/Edit, cursor keys move, - / = step by one, PgDn/PgUp by ten. Home/End use the slider for maximum/minimum. Voices uses Home/End for first/last and PgUp/PgDn to change columns. The editor's switches go through `$5006` (dx7_editor.sv) and are ORed with the keyboard panel's. It presses one button per 6 frames (3 down, 3 up) and rereads the firmware's state before each press: EDIT until in edit mode, OP SELECT until the operator matches, the parameter's button until it (and its sub-parameter: EG rate/level 1-4, curve/depth L/R, osc mode/sync) is selected, then YES/NO. Those sub-parameters live in the main CPU's on-chip RAM ($94-$96), which dx7_main.sv copies for the editor ($3000-$307F on the editor's bus). The page follows the firmware's mode (EDIT shows the Edit page, play mode the Voices). Red cursor = the parameter the firmware has selected; yellow = where the editor is still heading.
- Edit page layout, values and cursor fields are one table in tools/gen_ed_edit.py (generated into sim/out/edit_page.inc at build time; up/down/left/right neighbours computed from the positions). sim/editor_board.py runs the editor program next to the Python board model with the real firmware, to test injection end to end.
- Phase 3 adds a dedicated Function page. In Editor keyboard mode, Tab opens it from Voices or Edit, and pressing the panel's FUNCTION switch also opens it. Up and Down move through Poly/Mono (F2), Pitch Bend Range (F3), Pitch Bend Step (F4), Portamento Mode (F5), Glissando (F6), and Portamento Time (F7). The editor reads the settings from firmware and uses the same YES/NO keys as Edit. Portamento Mode shows Retain or Follow in Poly and Fingered or Full Time in Mono. When Pitch Bend Step is nonzero, the bend range displays 12 semitones, as on the firmware LCD. Tab returns to the previous view. The next edit from that view selects the appropriate firmware control.
- In Function, F6 opens Mod Wheel (buttons 17-20), F7 Foot Controller (buttons 21-24), F8 Channel Aftertouch (29-32), and F9 Breath Controller (25-28). Each view selects Range first and shares Pitch, Amplitude and EG Bias fields. Repeat the same key to return to general Function. The editor taps the firmware buttons and reads back Function RAM. Wheel, foot and pressure start at range 50 with Pitch only, breath at zero with assignments off.
- In Voices, the cursor keys move an amber cursor (up/down one voice, left/right one column, wrapping at 1 and 32) and Enter loads the voice by pressing MEMORY INT and its number. Browsing presses nothing, so it cannot discard an edit. The cursor returns to the current voice whenever that changes or the page opens. In Edit, Shift+1-6 press the edit buttons that switch operators, entering edit mode first. Esc shows the contextual card.
- `sh sim/run_editor.sh` runs all the editor checks side by side against the real firmware.
- In Edit, F3 switches all six operator blocks between EG rates/levels and keyboard scaling (left/right curve and depth, break point: E23-E25) and selects the first field of the current operator. Selecting E21-E25 on the panel opens the matching view. gen_ed_edit.py writes one complete field table per combination of F2 and F3 views.
- In Edit, F2 switches block B between LFO and Pitch EG and selects the first field in the new view. Pitch EG shows all four rates and levels. Use the arrows and the normal value keys to edit E29 (rates) and E30 (levels). Selecting an LFO or Pitch EG parameter from the panel also opens its view and highlights the selected field.

## Performance and controls

Esc turns over the current page. $5005 inhibits Panel switches while a card is up. Store and Recall use Esc to cancel, Name uses it to finish. The Editor clears graph pixels during a card and reconstructs them on return. The same piano shows the physical keys across all Editor cards.

The live strip observes RAM writes for the algorithm, feedback and controllers. The main board uses v1.8 instruction addresses to read accepted MIDI velocity before quantisation ($EC10), convert timed key counts ($C907), and combine CC64 and the pedal at $83. Other firmware revisions need separate verification. Only the main CPU substitutes reads of $83, $88 and $F8. The default locks follow OSD internal bit 23 and inverted cartridge bit 19. SYS INFO defaults on. Panel writes to the settings handlers override these until reset or an OSD lock change. The cartridge circuit independently enforces file protection.

Once the firmware has selected the field, Home/End write 255/0 to the shared data entry slider at `$5007` (ADC channel 0). A stationary slider sends no new event. When within 12 counts of the requested end, first move 12 counts inward for three frames, then apply the endpoint. The slider stays there for Panel use. The firmware maps ADC values to each parameter's range.

## Regression checks

- `sh sim/run_midi_audio.sh +picked_bank` checks manual loading, rejection and the first note. Use `+startup_bank +bank_only` for formats and launch policy, `+memory` for restored selection and cartridge writes, and `+play` for keyboard audio, velocity, protection and both sustain orders.
- `sim/tb_video.sv` supports `+keys` for held chords and modifier order, `+empty`, `+active`, `+edit`, `+func`, and `+key=76` for card captures. Run `python sim/check_editor_video.py path/to/Vtb_video` to compare 240p to even lines of 480p and the three piano regions to each other.
