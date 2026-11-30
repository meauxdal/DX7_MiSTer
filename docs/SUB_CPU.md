# DX7 sub-CPU (HD6805S1P-A33, IC13)

Findings from disassembling the mask ROM (`hd6805s1p-a33.ic13` in MAME's `dx7` romset, CRC32 ac1d84b3) with `python -I sim/hd6805.py <rom> --dis`, checked against the Technical Analysis (TA, OCR pp.12-27) and the HD6805S1 data sheet. Items marked *(listing)* are read from the code only and still need checking against the schematic in step 3.

## Chip

- 4 MHz crystal, 1 cycle = 4 clocks = 1 µs. Cycle counts per op (data sheet Tables 2-6) match MAME's HMOS table for all 256 op codes (207 legal).
- All four vectors (timer, INT, SWI, reset) point to $3C0: the ROM uses no interrupts. It is one polling loop.
- User code $3C0-$775, tables in page-zero ROM $080-$0BD, self-check $784-$7F7 (not reached). RAM $40-$7F; the loop keeps key state in $40-$4C, the send queue in $4E-$55 with timer stamps at $56-$5D, and the pending message in $5E/$5F.

## Pins

| Pin | Signal | Use |
|---|---|---|
| 7 TIMER | 250 kHz in | Clocks the timer; TDR timestamps measure break-to-make time (initial touch). Schematic: the 500 kHz oscillator (IC6) divided by IC5 (74LS74), the same net as the A/D CLK. |
| 2 /INT | in | TA says "unused". ROM tests it with BIL at $694 (skips A/D and panel scan while low), so it must sit high. Schematic: 3.3K pull-up to +5V, nothing else. |
| A0-A7 (20-27) | data bus | Input: keyboard break/make contacts, panel switches, A/D data. Output (DDRA=$FF only while sending): two-byte message to main CPU P10-P17. |
| B0-B2 (12-14) | out | Scan select: note group / panel row / A/D channel. |
| B3 (15) | out | IC select for keyboard and panel (second 3-to-8 decoder). |
| B4 (16) | out, low active | Fetch break contacts and switches S1-S8. |
| B5 (17) | out, low active | Fetch make contacts and switches S9-S16. |
| B6 (18) | out | A/D OE through an inverter (IC6): low = data on port A. |
| B7 (19) | out | A/D START and ALE through an inverter (IC6). The ROM pulses it low ~60 µs while B0-B2 hold the channel. |
| C0 (8) | out | Request to main CPU: pulsed low once per byte (CLR/INC PORTC), drives the IRQ1 flip-flop. |
| C1 (9) | in | Q of the IC5 flip-flop: high from C0's pulse until the main CPU's ACEPT write ($280C) clears it. ROM waits while C1 is high after each byte. |
| C2 (10) | in | BUSY: main CPU P20 (through the 4053), low = busy: no message is sent while low. |
| C3 (11) | in | A/D EOC: the A/D step is skipped until high. |

## Loop timing (model, ports idle)

- Main loop at $3DD: 498-505 µs per pass. TA gives 500 µs keyboard scan.
- Each pass converts one A/D channel (B = $B0+ch, then START low, then OE), channels 1-8, then one panel row ($65 counts 0-8), so a full A/D cycle is 9 passes, about 4.5 ms. TA gives 4.5 ms.
- Panel rows use B = $ED, $EE, $EF, $DD, $DE, $DF (table at $0B2), one row per A/D cycle, six rows total, so about 27 ms per full panel scan. TA gives 27 ms.

## Board wiring as modelled (sim/dx7_board.py `SubBoard`)

Inferred from how the ROM drives the ports, checked by running the real ROM against the real v1.8 firmware (see below), then checked against the overall circuit diagram (refs/DX7 Schematic - 16 Colours - Large.png) and the M58990P data sheet scans (refs/_img/adc_*.png).

- Group select B0-B3: B0-B2 drive two 40H138 decoders, B3 picks which (IC1: groups 0-7 = C# to G#; IC2: 8-12 = A, A#, B, C, low C, 13-15 = panel rows SA, SB, SC). B4 low enables IC4 and B5 low enables IC3 (40H240 inverting tri-state buffers onto port A). B4 low reads break contacts (keys) or S1-S8 (panel); B5 low reads make contacts or S9-S16. Make-contact B values come from the ROM table at $080 ($D9, $D0, $D4, $D8, ...), the octave bit mask from $099.
- Keyboard: port A bit k is octave k. Key code = $20 + group + 12k for groups 0-11 and k = 0-4, plus code 31 = group 12 bit 0 (the lowest C). Codes 31-91 are the 61 keys, MIDI note = code + 5.
- Polarity (schematic): the buffer inputs are pulled up by RM1/RM2 (10K) and a closed contact pulls its line to the selected decoder output (low) through a diode, so through the inverting buffer a closed contact reads 1 and an open or unconnected one reads 0. That gives unused port A bits = 0.
- Break contacts are closed at rest, so they read 1; the 1->0 edge queues the key in a timing slot ($4E-$55) stamped with TDR. Make contacts read 1 when closed; the slot is then sent with velocity count = stamp - TDR + 1 (clamped to $7F, also on timeout).
- Panel switches read 1 while pressed. The ROM sends $99 on a 1->0 edge and $98 on 0->1, so $98 = pressed, $99 = released.
- The 40H240 inputs for bits 6 and 7 are labelled "S7, SS" and "S8, PS" on the diagram; the sustain and portamento jacks themselves go to the main side's 8255 (PC0, PC1), so SS/PS here are only net names as far as the diagram shows.
- A/D (M58990P-1, IC11): START and ALE are both B7 inverted, OE is B6 inverted, CLK is the 250 kHz net, IN7 is grounded, outputs 2^-1..2^-8 go to A7..A0. B7 falling = ALE rising latches channel B0-B2 and START rising holds the SAR in reset; B7 rising = START falling starts the conversion. Data sheet: EOC drops 1-8 clocks after START falls and rises when the result is latched, 64 compare clocks + EOC delay + 1 latch clock after START falls (tc max 114 µs at 640 kHz = 73 clocks). Modelled with a delay of 4 clocks: EOC low 16 µs and data at 276 µs after B7 rises. The output latch holds the previous result during a conversion, so the byte read is the previous conversion, which works out so that message $90 + c carries channel c.
- Handshake: C0 reaches /PR of IC5 (74LS74) through 470p with a 3.3K/5.6K divider, so a falling edge sets the flip-flop (a pulse of about 1 µs). /Q (READY) drives main /IRQ and, through the 4053, P21 low; Q drives C1 high. The main CPU's ACEPT write ($280C, IC61 pin 3) clears it on /CL, and /RES clocks D = 0 into it at reset. C2 is BUSY, main P20 through the 4053 (high = ready). The ROM waits for C1 low after each byte. The 4053's selects sit on /RES: during reset it ties P20/P21/P22 to 0/0/1 (mode pins), afterwards P20 = BUSY, P21 = READY, P22 = the 250 kHz net.

## Messages to the main CPU

Two bytes per event, $5E then $5F, sent at $664-$687:

- Key: $5E = code | $80 for both note on and off. $5F = velocity count for note on, 0 for note off (sent as soon as the break contact closes again; a release before the make contact closes just cancels the slot).
- A/D: $5E = $90 + channel, $5F = value / 2, only on change, with hysteresis against ±1 jitter ($6B4-$6CF). Channels as the firmware uses them: 0 data entry, 1 pitch bend, 2 mod wheel, 3 foot, 4 breath, 5 aftertouch, 6 battery.
- Panel: $5E = $99 (pressed) or $98 (released), $5F = switch code $50 + 8*row + bit (row bases at $0B8: $50, $58, ... $78).

## Timer prescaler

The ROM writes TCR = $76 at reset: external TIMER source, prescaler select 6 (/64). On the HD6805S1 the source and prescaler are mask options (data sheet p.6), so the write has no effect on the chip itself; it reads as the developers mirroring the options they ordered (likely carried over from a programmable development part). The model therefore uses /64 on the 250 kHz TIMER input: 256 µs per count, so velocity counts 1-127 span 0.26-32.5 ms of break-to-make travel, a sensible range for a key. Not checked against hardware.

## Simulation results

`python -I sim/dx7_board.py rom/DX7-V1-8/DX7-V1-8.OBJ --key 1.0:60:5 --msgs` (key = time s : MIDI note : travel ms, travel 0 = release):

- Power-up: the sub-CPU sends 61 key-offs (break contacts going 0->1 from cleared RAM) and the A/D values that differ from 0 (pitch bend $40, battery $50). The firmware boots to the YAMAHA DX7 banner as before.
- Key 60 with 5 ms travel: message $B7 $16, followed by 12 EGS writes (F1=02, pitch 00/01, op levels 80-D0, F1=01). Release: $B7 $00 and the EGS key-off write. 1 ms travel gives count $07, 30 ms gives $78.
- With the ROM1A bank on BRASS 1, velocity reaches the EGS operator levels ($80-$B0): 1 ms gives 2E/0E/0C/0C, 8 ms 3B/1B/19/19, 30 ms 4E/2E/2C/2C (attenuation, so faster = louder).
- Panel: switch codes $50-$6F are member buttons 1-32, $70-$77 are STORE, M.PROTECT INT, M.PROTECT CRT, OP SELECT, EDIT, MEMORY INT, MEMORY CRT, FUNCTION (each gives the expected LCD screen). With the old, inverted panel polarity the sub-CPU also sent 48 $98 messages at power-up (every switch "pressed"); with the schematic's polarity it sends none. The firmware still ignores the first press after boot, and taps faster than about 120 ms are dropped while it loads a voice.
- sim/run_cpu.sh with the real sub-CPU: 6303 RTL replay of 2.36 M cycles and the fuzz both give 0 mismatches.

## RTL core (rtl/cpu/hd6805.sv)

The chip's bus never leaves the package, so per-cycle bus activity can't be observed and isn't documented for the NMOS 6805. The core and the Python model share one convention: each memory access (op code, operands, data, stack, vector) takes one cycle, in the order the instruction needs them, then the step idles out the data sheet's cycle count. The only on-chip state that can tell where an access lands is the timer: a TDR/TCR read sees the ticks of all earlier cycles, and a write wins over a tick in its own cycle. Port pins and /INT are sampled once per step (the model) or every cycle (the RTL), which agree as long as pins only change at step boundaries, as in the replay.

- Interface: `ce` = one 1 MHz cycle (at least two idle clk between pulses, since ROM and RAM are synchronous block RAMs addressed from the state); ROM loaded through `rom_we/rom_a/rom_d` while reset is held; reset reads the vector, so hold it 4+ clk after the load. Timer mask options as inputs `opt_div` (log2 prescaler) and `opt_ext` (1 = count TIMER falling edges, 0 = count cycles while TIMER is high). Illegal op codes are 2-cycle NOPs (undocumented; never compared).
- RAM powers up clear and is not cleared by reset (the model used to clear it on reset).
- `sh sim/run_sub.sh` replays two step traces through sim/tb_hd6805.sv, checking PC, A, X, CC, SP, TDR, TCR, prescaler, port latches and DDRs at every step: the board sim with the real ROM (`dx7_board.py --sub-trace`) and a random-program fuzz (`sim/sub_fuzz.py`: fresh random ROM per episode, random timer options, pins, /INT and TIMER, all 207 op codes, INT/SWI/timer interrupts).
- Results: board sim 2 s with four key events, 493,902 steps, 0 mismatches (493,379 before the schematic wiring fixes); fuzz 2.0 M cycles in 1198 episodes (516 INT, 1694 SWI, 106 timer interrupts), 362,111 steps, 0 mismatches. The model change (timer catch-up, pins sampled per step) leaves the board sim's message output identical to before. The whole script runs in about a minute.

## Board RTL (rtl/board/)

- `dx7_sub.sv`: IC13 (hd6805.sv, mask options /64 and external TIMER) with the parts on its ports, wired as in "Board wiring" above: IC1/IC2 decoders and IC3/IC4 buffers as a mux onto port A (inputs `kbd_brk`/`kbd_mk[60:0]`, index = MIDI note - 36, 1 = closed; `sw[47:0]`, sw[n] = switch code $50 + n, 1 = pressed), the IC6 inverters, the IC5 request flip-flop (`ready_n` out, `acept` strobe in), and the A/D. `data` holds the last byte driven with DDRA = $FF. Clocks: `ce` per sub-CPU cycle, `net250` = level of the 250 kHz net (TIMER and A/D CLK), any phase.
- `m58990.sv`: the A/D (ALE latches the channel, START high holds the SAR in reset, EOC low 4 clocks after START falls, result latched and EOC high after 69 clocks, output latch keeps the previous result).
- `dx7_4053.sv`: main port 2 mode pins 0/0/1 during reset, then P20 = BUSY to C2, P21 = READY, P22 = 250 kHz. C2 reads 0 (busy) while P20 is not an output.
- `sh sim/run_subboard.sh` runs a 300 ms session (power-up, 7 keys incl. lowest/highest C, a strike faster than the timer resolution and a release before the make contact, 3 panel switches, A/D moves) through the board RTL (sim/tb_sub.sv) and through `SubBoard` (sim/sub_board_ref.py), both with a stub main CPU that holds BUSY high and answers each byte with ACEPT 30 µs later. Result: 81 messages, identical in bytes and timing. Takes a few seconds.
- Seen in that session (same in model and RTL, so ROM behaviour or a shared wiring assumption, not yet checked): a key pressed during the power-up burst of key-offs (until ~75 ms) only sends its note-off; a second panel switch pressed in the same row while the first is held is never reported, and one in another row is reported late (switch 24 held 20 ms while 47 was held: not reported; held longer: reported ~18 ms later). Panel latency is up to one full panel scan (~27 ms).

## Open

- Hardware check of the prescaler (any DX7 owner with a scope on IC13 pin 7 and a key, or a MIDI velocity curve from a real unit).
- The A/D EOC delay is 1-8 clocks depending on internal state (data sheet); the model fixes it at 4. The 250 kHz net is asynchronous to the sub-CPU's 4 MHz crystal, so the RTL board model can derive it from the real 250 kHz clock instead.
