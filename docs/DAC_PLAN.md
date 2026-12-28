# DAC and output stage

Status: `rtl/sound/dx7_dac.sv` passes simulation (2026-12-24); built in Quartus but not yet compared with a recording. `sh sim/run_dac.sh` checks it against `sim/dac_model.py`, and `sh sim/run_midi_audio.sh +dac` checks the volume steps through the real firmware. Component values are read from the DX7 overall circuit diagram and the TX7 service manual schematic; responses are calculated from those values, not measured.

## Signal path in the DX7

1. **IC46 volume (4051).** A resistor ladder sets the DAC's reference voltage in 8 steps. The mux output passes 150K into 0.1 uF, so a volume change glides with a time constant of about 15 ms.
2. **IC42 DAC (BA9221), 12 bits**, one voice at a time, 16 voices per sample (785.5 kHz).
3. **IC41 scaler.** An R-2R ladder divides by 1, 2, 4 or 8, chosen by SF0-SF3. `dx7_ops.sv` already drives `sf` this way.
4. **IC52 sample and hold.** Two capacitors, loaded by SH1 and SH2, whose outputs are summed. Shirriff traces SH1 and SH2 as alternating from voice to voice; the TX7 manual says one takes voices 1-8 and the other 9-16. Not settled.
5. **IC54 low-pass**, five poles, then foot volume, panel volume and the output amplifier.

## Volume steps

| Step | Gain | dB |
|---|---|---|
| 0 | 0 | off |
| 1 | 0.0209 | -33.6 |
| 2 | 0.0418 | -27.6 |
| 3 | 0.0793 | -22.0 |
| 4 | 0.1482 | -16.6 |
| 5 | 0.2902 | -10.7 |
| 6 | 0.5407 | -5.3 |
| 7 | 1 | 0 |

**The step number is the bit-reversed latch value.** D0 drives the mux's C (high) select input and D2 drives A. The v1.8 firmware's volume routine looks its value up in the table 0 4 2 6 1 5 3 7 before writing $280A, which agrees with the wiring. Using the latch value directly would swap steps 1 and 4, and 3 and 6. The firmware writes 7 at reset, so normal playing is at full level.

## Low-pass filter

Three poles (3.3K x 3; 8.2 nF, 15 nF, 1 nF) followed by two (1.2K x 2; 68 nF, 1 nF; 16.08 kHz, Q 4.12). The second stage's peak cancels the first stage's droop:

| Frequency | Response |
|---|---|
| up to 14 kHz | within 0.5 dB of flat |
| 14.9 kHz | +0.7 dB (peak) |
| 16 kHz | -0.2 dB |
| 17.0 kHz | -3 dB |
| 20 kHz | -14 dB |
| 24.5 kHz | -27 dB |
| 34 kHz | -44 dB |

The TX7 uses the same component values here, so a TX7 recording can check this filter. Its mixer (22K, 330 pF) and output amplifier (27K, 330 pF) add two gentle poles the DX7 lacks: about -2.0 dB together at 10 kHz and -4.4 dB at 16 kHz. Remove those before comparing. Its volume control is a VCA, so it says nothing about the DX7's volume steps.

## Design

- `rtl/sound/dx7_dac.sv` takes `da`, `sf`, `da_voice` and `da_stb` from the OPS, plus the volume latch. The 15 ms volume glide is modelled.
- **Filter on:** the voices play as evenly spaced slots at 785.5 kHz, the two holds are summed and the filter runs at that rate. Even and odd voices alternate between the holds. The SH1/SH2 question changes only details far above the audio band.
- **Filter off:** the sum of 16 voices per sample, with the volume steps applied. Both paths have the same pass-band level (0.03 dB apart at 1 kHz).
- One shared multiplier runs one first-order and two second-order sections in 27 of about 64 clocks per slot. The filter is within 0.05 dB of the IC54 circuit up to 20 kHz. Drop the option first if resources ever run short; the 2026-12-24 build uses 35% of ALMs and 37% of DSP blocks.
- The hardware averages the voices, so 16 full-scale voices do not clip. The DAC output has room for that too. Only the final 16-bit output clips, after Volume boost, from about half of that maximum.
- Not modelled: resistor tolerance, DAC settling and noise (no source gives values, so they wait for recordings), the small RC poles around the op-amps (0.1 dB at 16 kHz) and the coupling capacitors (a high-pass near 16 Hz).

## TX7 recording

`python tools/make_tx7_test.py` writes `tx7_test.mid` (7:35), `tx7_level.mid` (0:40) and a cue sheet with the start time of every step to `sim/out/tx7`. It needs `rom/DX7-ROM1A.syx`. The factory voices end up in the MIDI file, so it stays out of Git. `python sim/check_tx7_midi.py` plays both files into the v1.8 firmware model and checks voices, notes and pitch. `python sim/check_tx7_firmware.py` (about a minute) plays the same voices into the TX7's v1.4 firmware as well and compares what the two write to the chips.

| Section | For |
|---|---|
| 0, 7: sync tones | Aligning recordings and measuring clock drift |
| 1: 10 seconds of silence | Noise floor |
| 2: sine from 65 Hz to 24.4 kHz, quarter tones from 10.5 kHz | Filter response, and images above 24.5 kHz |
| 3: 440 Hz decaying to silence over about 53 seconds | Scaler steps and low-level noise |
| 4: 1, 2, 4, 8 and 16 voices, first the same note, then different notes | Summing and headroom; the same note adds with random phase, so measure levels on the different notes |
| 5: operator levels, algorithms with 1 to 6 carriers, modulation depth, feedback 0-7 | The OPS widths listed in `sim/ops_model.py` |
| 6: BRASS 1, STRINGS 1, E.PIANO 1, BASS 1, TUB BELLS | Listening |

Voices go to the edit buffer only, so the TX7's stored voices stay as they are; an unsaved edit in the buffer is lost.

On the TX7:

1. Set MIDI receive channel 1, control change reception on, attenuation 7 and master tune to centre. The file sets the volume to maximum itself.
2. Connect line out to the interface. Record at 96 kHz, 24 bit, with no processing. The player must send SysEx.
3. Play `tx7_level.mid` and set the input gain so its loudest part peaks near -6 dBFS. Leave the gain alone from here on.
4. Record `tx7_test.mid` in one take.

On the core, turn Memory Protect Internal off and set MIDI SYS INFO to AVAIL (README, "Load a bank through MIDI", steps 1 and 2), leave Volume boost at 0 dB, and play the same file on MIDI channel 1. Record once with Output filter on and once with it off.

### Comparing the recordings

```
python tools/compare_tx7.py --tx7 tx7.wav --core filter_on.wav --dry filter_off.wav
```

Any one of the three is enough, so the TX7 can be checked against our models before the core is recorded. The tool needs numpy and `rom/DX7-ROM1A.syx`. It finds the test in the recording, corrects the clock from the two sync tones, takes the TX7's two extra poles out of its readings and prints one column per recording beside the value our models predict. It covers noise floor, filter response (with the best-fitting shift of the corners), images, slow decay, voice summing, operator and carrier levels, modulation and feedback depth, and the factory voices.

- **Modulation and feedback depth** are given in octaves from our model. 0 means the assumed width is right; +1 or -1 means one bit more or less.
- **Feedback near +2.56 octaves** in every step would mean something else: that algorithm 32's level cut (COM) does not reach the fed back signal. Our model says it does, which nothing we have confirms.
- **Images** need a recording above 50 kHz; 96 kHz shows them up to 47 kHz. They also give the OPS sample rate.
- A warning about note timing means a dropout or a missed note. Record again.

### Envelope recording

`make_tx7_test.py` also writes `tx7_env.mid` (4:39, with its own cue sheet). It covers what the constants in `sim/egs_model.py` rest on: levels after slow and fast attacks, attack shapes, 29 decay rates, rate scaling, hold times, sustain levels, detune and amp mod. It plays one voice at a time and is never louder than the sync tone, so the gain of the first recording fits. 48 kHz is enough.

```
python tools/compare_tx7_env.py tx7_env.wav
```

The tool runs the TX7 firmware once to get its register writes (about two minutes; the log is kept in `sim/out/tx7`), plays them through the EGS model and measures model and recording with the same code. `python sim/check_compare_tx7_env.py` (10 seconds) tests it on a synthetic recording with known faults.

### TX7 firmware against DX7 firmware

`check_tx7_firmware.py` answers which differences in the recording belong to the TX7 only (2026-12-25):

- **Sections 0 to 5 and 7: none.** Both firmwares write the same operator, voice pitch, total level and OPS registers in every step compared (39; only every 8th step of the long sections). What the recording shows there comes from the chips or the analogue side, so chip corrections apply to the DX7.
- **Velocity.** The TX7 has a table with an entry for every MIDI velocity; the DX7 works in steps of 4. At sensitivity 7 the TX7 is up to 2.6 dB louder at velocities 24 to 96, up to 1.5 dB quieter at 100 to 120, and 21 dB quieter at velocity 1.
- **Keyboard scaling.** The TX7 puts breakpoints one semitone higher, which moves some notes to the next step of the curve.

The last two only affect the factory voices in section 6. The core runs the DX7's firmware and keeps its behaviour, so allow for them when comparing that section.

### Operator level: the EGS top is 4080

Our EGS model was 240 units (0.94 octaves, 5.6 dB) too quiet until 2026-12-25. Dexed puts output level 99 without velocity at 3840. We had taken that for total level 0, but the firmware writes 15 there. The top is therefore 3840 + 16 x 15 = 4080, which makes the level the inverted total level register times 16, with $FF as silence.

Three independent parts of the TX7 recording agree. "Before" and "after" are what `compare_tx7.py` gives with the top at 3840 and 4080:

| Reading | Before | After |
|---|---|---|
| Modulation depth at level 99, 90, 80 | +0.97, +1.03, +1.06 octaves | +0.03, +0.09, +0.12 |
| Feedback 4, 5, 6, 7 | +0.88, +0.91, +0.94, +1.00 octaves | -0.06, -0.03, 0.00, +0.06 |
| Slow decay, 72 dB down, distance from a straight line (TX7: -2.4 dB) | -7.1 dB | -3.2 dB |

The decay rules out deeper modulation inside the OPS as the explanation: it has no modulation, and the TX7 still plays cleanly where our operator had already rounded to silence. The OPS widths assumed in `sim/ops_model.py` stay as they are.

Notes are 5.6 dB louder than before at the same Volume boost. A voice at level 99 uses half of the operator's range, so 16 of them only reach the 16-bit limit if all their peaks line up.

### Envelope speed and attack

Until 2026-12-25 our EGS model ran Dexed's envelope steps at Dexed's 44.1 kHz, 10% too slow. Raph Levien's published measurement, 0.2819 dB/s at the slowest rate, is exactly one step per sample at the chip's own 49096 Hz. The TX7 agrees: it decays at 1.695 dB/s at rate 16, where the model now gives 1.691 and gave 1.520 before. Dexed's hold times are in real time, so they are now 480 level units instead of 431, for the same length.

The attack changes with it. Levien's page gives its factor as 2 + (full scale - level) / 256, one less than Dexed's code. Time from 18 to 3 dB below the held level, for the seven STRINGS 1 notes, model against TX7:

| Speed | Dexed's factor | Published factor |
|---|---|---|
| 44.1 kHz steps | 0.91 (before) | 1.10 |
| 49096 Hz steps | 0.81 | 0.99 (now) |

The 35 single factory notes, with the TX7 firmware's own register writes played through the models, are off by 0.75 dB in the median instead of 1.34 dB. STRINGS 1 improves most (0.09 dB from 0.35 dB). E.PIANO 1 still differs most (1.4 dB). Only rate 16 has been measured on its own; the other rates rest on the published formula, Dexed's hold times and these voices.

### Results of the envelope recording

`tx7_env.mid` was recorded on 2026-12-25 (48 kHz, not clipped, silent between the notes). Report: `sim/out/tx7/report_tx7_env_20261225.txt`, made with the model as it was before these changes.

| Constant | Result | Fit after the change |
|---|---|---|
| Decay rates | as in the model: (4 + q mod 4) x 2^(q / 4) steps | 29 rates within 0.2% |
| Attack factor | 16 - level / 256, seen directly as whole numbers from 10 to 2 | times within about 1% at levels 99 and 80 |
| Rate scaling | RS x (voice pitch - 3968) / 2048, rounded down | 20 readings within 0.2% |
| Detune | detune x (12056 - voice pitch) / 4096 F units, rounded down | 24 readings within 0.11 cents, 22 of them exact |
| Amp mod sensitivity | 0, 1/4, 1/2, 1 | 9 readings within 0.2% |

Dexed's numbers for the last three were close but not right: rate scaling was one rate low at some notes, detune up to 2.6 cents off, and AMS 2 15% too weak.

### From one stage to the next

`tx7_env2.mid` (3:35, mono mode, so that the history of the one voice is known) was recorded on 2026-12-25. It gives the rules now in `sim/egs_model.py` and `dx7_egs.sv`:

- Levels are whole numbers. A stage rises if it finds the level below its target and falls otherwise. Rising ends at or above the target, falling only below it, and nothing is clamped. With equal levels every stage therefore steps across the target once, and the note does not wait.
- Falling levels lose the step; rising ones gain (~level x step) / 256 + 1. At slow rates the step is 1, which gives the whole-number attack factors; from rate 48 on it is 1 or 2 times a power of two, up to 16. This is why levels end above the target after fast stages.
- Below 1536 a rising level gains ~level / 8 + 1 at a time instead.
- The target is 4080 - 16 x total level - 64 x EG level. The attack factor had suggested 4095, because the sync tone itself ends above its target.

The exact order of events at a stage change is not known: 720 variants of stepping rules and delays did not reproduce the levels after fast stages one by one. The model limits the short correction after stage 1 to a step of 8, which fits the 138 loud levels of both recordings best: 0.32 dB off on average, against 0.46 dB without the limit and 0.43 dB for stopping 8 units above the target. The worst is 1.5 dB. All 21 new detune readings, at other keys, ratios and fixed frequencies, fit within 0.001 cents.

### Silent stages and voice reuse

A rise from 0 to the minimum target of 1 ends at 512, still inaudible. The old rate then runs on for 3 samples (`RUN_ON`, since 2026-12-27), and the next silent stage must fall from there. Starting the attack at 512 instead reverses the two directions and can turn a delay into a missing note or an immediate attack.

Both firmware models reuse voice 1 for CC126 value 1. A voice dump sends
off, on, off to each voice. The firmware also writes off before the actual
note. In the original FPGA recording both q20 double-silence notes started
immediately. Replaying the DX7 writes showed that the last off could restart
a finished release at 0 and raise the level to 512 before the note.

The EGS now starts release only when the gate falls. This is an inference from the recordings. Run `python sim/check_silent_stages.py` to compare onsets with the TX7. Unlike testing each note in isolation, this keeps the EGS running through the preceding release, voice dump and pre-note off. Since 2026-12-27 the EGS follows the rules under "The climb explained" below, and the replay covers what the TX7 did in 71 of 77 probes of env2 and env3. Repeat the recording on hardware before treating the timing as verified.

### Recording the silent attacks

Run `python tools/make_tx7_test.py` and play `sim/out/tx7/tx7_env3.mid`
once on channel 1 with SysEx enabled. Save any edits first. The test
replaces the edit buffer, sets full volume, uses mono mode and returns
to poly at the end. Use the same gain as for env2 and leave the recorder
running through the silences and the closing sync tone (3:08.770 total).

The first 25 notes after sync sweep internal rates 0 through 24. The
remaining groups test rates 12 and 16 with release settings 99 and 60.
Each octave-down marker precedes two probes. Compare the second note
with and without an identical voice dump at gaps of 850 and 2000 ms.
The 80 ms gap tests a rapid retrigger without a dump.

Run `python tools/compare_tx7_env3.py tx7.wav core.wav` with one or more
recordings. The tool needs NumPy and FFmpeg. It measures onset in 5 ms
bins using the two sync tones and checks all 20 markers. “Ringing”
means the preceding note was still above threshold at the retrigger.

### Silent attack replay

The physical TX7 env3 take passed all 20 markers. In the q0–24 sweep
only q4 and q14 were silent. q3, q10 and q18 took 250, 50 and 15 ms.
The remaining 20 attacks appeared in the first 5 ms bin.

| Release | Second note after 850 / 2000 ms | q12 (ms) | q16 (ms) |
|---|---|---|---|
| 99 | Repeat or reload | 0 / 0 | 0 / 0 |
| 60 | Repeat | 165 / 155 | 75 / 80 |
| 60 | Reload | silent / silent | silent / silent |

At release 60 the first q16 note was already silent in the 2000 ms
reload pair and the 80 ms repeat pair. At 80 ms the q12 release tail
was still audible. These trials do not isolate a reload effect.

Run the following from the repository root. The reports show the level at key-on, the range of audible onsets and counts of silent or ringing trials. The TX7 column is one take. The model times start at the EGS key write.

```
python sim/check_silent_stages.py --phases 32
python sim/check_silent_stages.py --env3 --phases 32
```

The rest of this section and the next describe experiments with the EGS as it was before "The climb explained". Their options `--compare` and `--cancel` and the three-model table of `check_reset_pulses.py` last existed in commit 60686fe.
The DX7 CPU waits are shortened by default. The EGS keeps the full
spacing, including markers, dumps and repeats. The eight regular
counter offsets missed all four fast-release reloads. The dump keys
the muted voice on for one or two samples with the previous rates.
Unless L1 ticks during that pulse, release starts at 0 and rises to
512. Falling from 512 takes 5.34 s at q12 or 2.67 s at q16.
`--pulse-phases` also tests offsets that put a tick inside each pulse.
On this trace each of the seven additional offsets restored only one
attack. Exact offsets depend on CPU timing.

`--compare` tries two target floors without changing RTL. A release-only
minimum of 16 leaves 15 after slow release and gives 147–157 ms at q12
and 73–78 ms at q16 on long repeats. It also loses both env2 q20 delays
(1–4 ms instead of 1333–1335 ms). Applying the minimum to every stage
keeps the delays but makes slow repeats immediate. Neither explains the
fast reloads. The next question is how release starts when the preceding
attack never took a step. Any change must also preserve slow reload
silences and the two-stage delays.

### Key-off before the first attack step

The TX7 firmware model mutes the slot, pulses the gate for about 38 µs
and then writes the new envelope rates. The previous voice therefore
controls the pulse. In the DX7 replay the pulse lasts one or two EGS
samples. A q12 attack ticks just once in 512 samples.

At that time `check_reset_pulses.py` started at rest and swept all 512 offsets for a two-sample pulse. The table counts offsets finishing at zero for q12. The remaining offsets finish at 512. With q63 attack
all three models finish at zero every time.

| Model | Release 60 (q38) | Release 75 (q48) | Release 99 (q63) |
|---|---:|---:|---:|
| Current EGS | 2 | 2 | 2 |
| Cancel before the first attack tick | 512 | 512 | 512 |
| Cancel only if release ticks at key-off | 98 | 512 | 512 |

These counts describe the models. The chip's state is unknown.
Use `--cancel --phases 8` with `sim/check_silent_stages.py` to compare
the rules on env2, `--env3` or `--env4`. Unconditional cancellation
recovers the four fast env3 reloads but makes all four slow reloads
sound. Requiring a release tick keeps 27 of 32 slow reload trials
silent. Both lose the immediate env2 double-silence q12 attack after
fast release and neither explains the slow repeat delays.

To isolate the reset, record `sim/out/tx7/tx7_env4.mid` (1:22.700)
using the same settings as env3. Save edits first. The sequence
replaces the edit buffer, sets full volume and returns to poly mode.
After each marker it loads a voice without playing it, waits 250 ms,
then loads a probe. Only the unplayed voice's attack and release rates
vary for a given probe. The second pass reverses the order.

Keep both sync tones and run
`python tools/compare_tx7_env3.py --env4 refs/tx7-env4.aif`.
At level zero the single silent stage should sound promptly and the
double silent stage should delay about 1.3 s. At 512 the single should
stay silent and the double should sound promptly. These are separate
trials, so clock phase may differ. Release 75 ticks every sample like
99 but steps by one unit like 60. A systematic difference between 75
and 99 would challenge the explanation based on tick coincidence alone.

### Release increment sweep

Both passes of the physical env4 recording gave the same pattern.
With prior attack q12, releases 60 and 75 left the single probe silent
and the double prompt. At 99 the single was prompt and the double took
1240 and 1245 ms. With prior attack q63 all singles were prompt and
all doubles took 1220–1260 ms. Release tick coincidence alone cannot
explain the split between 75 and 99.

Run `python tools/make_tx7_test.py` and record `sim/out/tx7/tx7_env5.mid`
(3:05.520) once with the env3 settings. Save edits first. Keep both
sync tones and the silences. The prior attack stays at q12. Releases
75, 77, 79, 80 and 82 give q48–52, progressing from unit increments
through mixed steps to increments of two. Releases 60 and 99 are controls.
Each pass uses both probes at every setting. Passes 1 and 2 run forward
and backward, then 3 and 4 interleave rates in opposite orders. The
gap after the marker increases by 5 ms per pass to vary timing. This
does not guarantee coverage of specific chip phases.

Run `python tools/compare_tx7_env3.py --env5 refs/tx7-env5.aif` and
check whether outcomes vary across repeats at the mixed rates.

### High release rates and adjacent repeats

In the physical env5 take all 20 singles at q48–52 were silent and
all 20 doubles sounded within 20 ms. One of four R60 singles sounded
and one of four R99 singles was silent. The R99 doubles consistently
took 1220–1235 ms. A release increment of two alone does not explain
the change.

Generate the files with `python tools/make_tx7_test.py`. For a physical
TX7, play `sim/out/tx7/tx7_env6.mid` once from an external MIDI player
with SysEx enabled on channel 1. Save edits first. The file replaces
the edit buffer, sets full volume and returns to poly mode at the end.
Record continuously for 25:59.300 plus a few seconds at either end.
Keep the markers, silent gaps and both sync tones. Run
`python tools/compare_tx7_env3.py --env6 refs/tx7-env6.aif`.

The 480 trials cover prior attack q12 with R60, R75 and every internal
release rate q52–63, plus a prior q63 attack with R60 as a control.
Each condition has 16 singles and 16 doubles. Passes 1–12 vary the
order and timing. Passes 13 and 14 repeat each probe twice in succession
(A/B), with a fresh marker and both dumps each time. Compare adjacent
disagreements with variation across passes. Chip phase is uncontrolled,
so a difference alone cannot establish randomness.

For the MiSTer player's 32 KiB buffer, use `tx7_env6_1.mid` through
`tx7_env6_8.mid` instead. Each has its own sync tones and 60 trials.
Measure each recording separately with `--part 1` through `--part 8`
in place of `--env6`.

#### Result (recorded 2026-12-27)

The physical env6 take has all 480 markers and both sync tones. `python tools/summarize_tx7_env6.py refs/tx7-env6.aif` measures it at 1 ms; the markers jitter by about 1 ms. "At zero" counts singles that sound and doubles that sound late, 16 of each per row.

| Prior attack | Prior release | At zero | 95% interval |
|---|---|---:|---:|
| q12 | q38, q48, q52-56 | 7/224 | 2-6% pooled, at most 2/32 per rate |
| q12 | q57 | 6/32 | 9-35% |
| q12 | q58 | 12/32 | 23-55% |
| q12 | q59 | 11/32 | 20-52% |
| q12 | q60 | 20/32 | 45-77% |
| q12 | q61 | 16/32 | 34-66% |
| q12 | q62 | 23/32 | 55-84% |
| q12 | q63 | 26/32 | 65-91% |
| q63 | q38 (control) | 24/32 | 58-87% |

- The outcome is a probability that rises with the prior release rate, not a switch at one rate. It leaves the floor at q57 (5 units per sample) and reaches about the level of the control at q62-63. Singles and doubles agree on the trend.
- Adjacent repeats agree in 16 of 32 pairs where both outcomes occur, so repeating a trial at once does not repeat its outcome. Chip phase is uncontrolled, so this is no proof of randomness in the chip.
- The control is not always at zero, as env4's 8 of 8 suggested. The current EGS and both cancel rules give zero every time there. For q12 the current EGS gives zero in 2 of 512 phases at q38, q48 and q63 alike. None of them explains the table.
- It is not a simple race with the next register write either. In the TX7 firmware model the old release rate stays loaded for 4.06 ms (199 samples) after the pulse, long enough to fall 512 units at any rate from q54 up. The pulse itself lasts 38 us, about 1.9 samples.

The onsets show two more differences. The model values are for 60 random phases:

| Probe, starting level | TX7 | Model |
|---|---|---|
| Single q12, zero | 61 of 69 within -2 to 1 ms, 8 at 49-75 ms | 0.4-10.7 ms |
| Double q20, zero | 1210-1269 ms | 1333-1335 ms |
| Double q20, 512 | 129 of 164 within -1 to 5 ms, 35 at 10-19 ms | 1.2-3.6 ms |

A q12 stage steps about every 10.4 ms, so the TX7 does not wait for a free-running step before it leaves a silent first stage: it either checks the target without a step, or key-on restarts the step clock. The delayed doubles correspond to about 465-487 units at q20 instead of 512, and the late groups to 4-7 units at either rate. So the level left behind is probably not just 0 or 512. No rule for that is known yet, and the EGS is unchanged.

#### Combined rules tried (2026-12-27)

A scratch simulator (`sim/out/reset`, not in Git) replays the TX7 firmware's register timing for env2 to env6 at random phases through one envelope slot with switchable rules, about 13000 combinations. It scores the predicted onsets against the TX7's by log likelihood; closer to 0 is better. The last sweep ran only 2 passes of env6 and 24 of the others per combination, so small differences in rank mean nothing. These runs used 40 and 400:

| Rules | env3 | env4 | env6 | Delayed doubles, 5/50/95% (ms) |
|---|---:|---:|---:|---|
| TX7 | | | -270 at best | 1219 / 1239 / 1264 |
| Current EGS | -291 | -76 | -1141 | 1333 / 1334 / 1335 |
| A + B, 3 extra steps | -184 | -19 | -558 | 1208 / 1229 / 1231 |
| A + B + C, 3 extra steps | -139 | -9 | -654 | 1208 / 1229 / 1231 |
| A + B + C, 2 extra steps | -152 | -9 | -653 | 1250 / 1270 / 1272 |
| A + B + C, key-off restarts release | -248 | -120 | -1418 | 1208 / 1229 / 1231 |

- **A, incomplete (see the follow-up):** a release ends once the level is below 16 while the voice is unmuted, but the other stages run on to silence. This alone gives the 160-167 ms (q12) and 78-82 ms (q16) delays of all four long repeats after a slow release, which the current EGS misses, but it breaks the reloads after a slow release. Muted (total level $FF) the release has to run to silence as well, or the fit is lost.
- **B, supported:** after a silent stage has risen to 512, the old rate runs on for 2 or 3 samples before the next stage takes over. That shortens the two-stage delay to the TX7's range. Neither number covers the whole range alone.
- **C, mixed:** the rise from silence does not wait for a step while the voice is unmuted. It gives the TX7's immediate onsets, but not the late ones, and env6 scores better without it.
- **Rejected:** a repeated key-off that restarts the release. An unconditional rise without a step also fails, because then every reset ends at zero.
- **Not explained:** the climb with the release rate. With these rules the q12 trials end at zero in about 18% of cases at every release rate, where the TX7 goes from 3% to 81%, and the q63 control always ends at zero instead of in 75%. The one or two samples that the pulse covers do not make up for that. One step of 8 clearing a remainder of 4 to 7 units would start the climb at the right rate, but no combination tried leads there. After a fast release the rules also leave 6 or 14 units, where the TX7 mostly leaves none.

#### Follow-up: B only after silent rises (2026-12-27)

The simulator above applied B after every rise. Against the audible levels of env and env2 (138 levels, 16 phases, the step limit of 8 kept) that raises the mean error from 0.450 to 0.659 dB with 2 samples and 0.803 dB with 3. Limited to rises whose target is silence, the error stays at 0.452 and 0.451 dB. A does not change it either (0.451 dB). The 138 levels are a reconstructed set, so these figures only compare with each other, not with the 0.32 dB given earlier.

Replaying the narrow rule through the silent probes, without C:

| Rules | env2 | env3 | env4 | env5 | env6 |
|---|---:|---:|---:|---:|---:|
| Current EGS | -42 | -291 | -76 | -67 | -1141 |
| B, 2 samples | -28 | -291 | -29 | -61 | -948 |
| B, 3 samples | -28 | -291 | -29 | -61 | -947 |
| A + B, 3 samples | -60 | -183 | -19 | -46 | -555 |

- **B alone is a clean gain.** It moves both q20 delays in env2, all six delayed doubles after a q63 attack in env4 and the 11 in the env6 control into the TX7's range. No probe loses more than 15 points of predicted chance. Three samples give about 1229 ms and two about 1270 ms; the TX7's median is 1239 ms.
- **A is not ready,** although its total is better. It corrects the repeats after a slow release, but turns the reloads after one from always silent, as on the TX7, to never silent: four in env3 and three in env2. Ending the release at 16 while muted as well restores those, but then spoils the fast releases in env3 and env4. Something about the reset pulse is still missing, probably the same thing that causes the climb.

B with 3 samples is now in `sim/egs_model.py` and `rtl/sound/dx7_egs.sv`, as a 2-bit counter per slot that any key event clears. "Current EGS" in the tables above means the version before it. `check_silent_stages.py` gives 1208-1231 ms for the delayed doubles of env2 and env4 over 8 phases. After a fast release a silenced voice now rests at 464 to 472 instead of 512, which changes no outcome in these probes.

#### The climb explained (2026-12-27)

One set of rules reproduces the climb with the release rate and nearly everything else in env2 to env6. It was found by searching about 93,000 rule sets on an isolated voice reset and replaying the best 800 against all five recordings (scratch code in `sim/out/reset`, `iso2.cpp` and `full2.cpp`).

1. A release ends as soon as the level is below 16, muted or not. After a fast one, whose steps are 8 or 16, the voice rests a few units above silence, typically at 6 or 14. After R60 it rests at 15.
2. In the first sample after a key-on the level still falls by one step of the old rate. The new stage only looks at the level after that.
3. If the first stage is silent, the level is at 0 and no step is due, the stage ends at once.
4. After a rise to silence the old rate runs on for 2 or 3 samples (rule B, already in the EGS).
5. A key-off takes effect one sample later than a key-on, so the reset pulse covers 2 or 3 samples instead of 1 or 2.

The climb follows from 1 and 2. During the reset pulse a single step of the previous release rate has to clear the 6 or 14 units that are left. Steps of up to 4 (q56 and below) never do, the mix of 4 and 8 at q57 to q59 does so more and more often, and from q60 on nearly every step does. If the level gets to 0, the stage is skipped, the next one rises to 512 and the key-off brings that back down: the voice ends at zero. If not, the key-off finds the level below 16 and lifts it to 512.

Chance of ending at zero, singles and doubles together:

| Prior attack, release | TX7 (of 32) | Model |
|---|---:|---:|
| q12, q38-56 | 3% (of 224) | 1% |
| q12, q57 | 19% | 21% |
| q12, q58 | 38% | 46% |
| q12, q59 | 34% | 65% |
| q12, q60 | 62% | 89% |
| q12, q61 | 50% | 89% |
| q12, q62 | 72% | 89% |
| q12, q63 | 81% | 87% |
| q63, q38 (control) | 75% | 81% |

Log likelihood over 40 (env6) and 400 (others) random phases, closer to 0 is better. The best possible for env6 is about -270:

| Rules | env2 | env3 | env4 | env5 | env6 | Total |
|---|---:|---:|---:|---:|---:|---:|
| EGS before rule B | -34 | -243 | -63 | -59 | -909 | -1309 |
| EGS with rule B only | -23 | -243 | -28 | -56 | -813 | -1164 |
| All five | -13 | -44 | -4 | -27 | -361 | -449 |
| without 1, unmuted | -37 | -104 | -4 | -29 | -366 | -540 |
| without 1, muted | -35 | -106 | -46 | -280 | -1960 | -2427 |
| without 2 | -37 | -236 | -88 | -59 | -920 | -1340 |
| without 3 | -16 | -144 | -27 | -49 | -669 | -904 |
| without 4 | -19 | -44 | -48 | -50 | -756 | -916 |
| without 5 | -13 | -156 | -22 | -43 | -437 | -672 |

This also clears up rule A: on its own it broke the reloads after a slow release, together with the others it gets them right.

Still off: the model climbs too steeply at q59 to q61. Of the 158 probes in env2 to env5, seven have an outcome that the model gives less than 5% of the time. Four are single onsets 20 to 60 ms late after a fast release, one is q3 in the env3 sweep (254 ms), one is the q20 delay after a slow release in env2, and one is an R60 single in env5 that sounded. The rules describe what the chip does from outside; the real circuit may get there differently.

All five rules are in `sim/egs_model.py` and `rtl/sound/dx7_egs.sv` since 2026-12-27. The pending key-off is one more state bit per slot. `check_reset_pulses.py` now tests the climb on that model: 0-2% up to q56, then 19, 26, 54 and 87% at q57 to q60 and 88% for the control. The audible levels of env and env2 stay where they were: 0.454 dB mean error over 4 clock phases, 0.448 dB before, with 0.443 to 0.460 dB between phases.

`python sim/check_compare_tx7.py` tests the tool on synthetic recordings with known faults (15 seconds). The factory voices in it are stand-ins, so that section is only tested to run.
