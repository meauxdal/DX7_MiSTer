#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""DX7 main board around the HD6303 model: memory map, 8255 PPI, HD44780
LCD, LEDs, sub-CPU handshake, and logs of the EGS / OPS register writes.

Memory map (Technical Analysis p.57, firmware disassembly):
  $0000-$001F  HD6303 internal registers       (in hd6303.py)
  $0080-$00FF  HD6303 internal RAM             (in hd6303.py)
  $1000-$27FF  external RAM, battery backed (voices, work area, stack)
  $2800-$2803  8255 PPI: A = LCD data, B = LCD control, C = LCD busy,
               cartridge flags, pedals
  $2804/$2805  OPS mode / algorithm+feedback
  $280A        DAC volume (3 bits)
  $280C        ACEPT strobe to the sub-CPU
  $280E/$280F  LED digits
  $3000-$37FF  EGS (256 registers, mirrored)
  $4000-$4FFF  cartridge
  $C000-$FFFF  firmware ROM

Usage: python -I sim/dx7_board.py <firmware.bin> --sub <hd6805s1p-a33.ic13>
       [--secs S] [--key time:note:travel_ms ...]
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hd6303 import HD6303  # noqa: E402

E_HZ = 9.4265e6 / 8          # 9.4265 MHz crystal / 2 to EXTAL, / 4 to E
MIDI_BAUD = 31250


class HD44780:
    """Instruction-level HD44780 model (8-bit bus, 2 lines, A00 font)."""

    def __init__(self):
        self.ddram = bytearray(b' ' * 80)
        self.cgram = bytearray(64)
        self.ac = 0
        self.to_cg = False
        self.inc = True
        self.shift = False
        self.display = self.cursor = self.blink = False
        self.log = []

    def addr_ok(self, a):
        return a % 0x40 < 40 and a < 0x68

    def _ddidx(self, a):
        return (a & 0x3F) + (40 if a & 0x40 else 0)

    def _step_ac(self, up=None):
        if up is None:
            up = self.inc
        if self.to_cg:
            self.ac = (self.ac + (1 if up else -1)) & 0x3F
        else:
            a = self.ac + (1 if up else -1)
            if self.ac == 0x27 and up:
                a = 0x40
            elif self.ac == 0x40 and not up:
                a = 0x27
            self.ac = a & 0x7F

    def write(self, rs, v):
        self.log.append((rs, v))
        if rs:
            if self.to_cg:
                self.cgram[self.ac & 0x3F] = v
            else:
                self.ddram[self._ddidx(self.ac)] = v
            self._step_ac()
            return
        if v & 0x80:
            self.ac, self.to_cg = v & 0x7F, False
        elif v & 0x40:
            self.ac, self.to_cg = v & 0x3F, True
        elif v & 0x20:
            pass                                  # function set
        elif v & 0x10:
            if not v & 8:
                self._step_ac(bool(v & 4))
        elif v & 0x08:
            self.display = bool(v & 4)
            self.cursor = bool(v & 2)
            self.blink = bool(v & 1)
        elif v & 0x04:
            self.inc = bool(v & 2)
            self.shift = bool(v & 1)
        elif v & 0x02:
            self.ac, self.to_cg = 0, False
        elif v & 0x01:
            self.ddram[:] = b' ' * 80
            self.ac, self.to_cg, self.inc = 0, False, True

    def read(self, rs):
        if rs:
            v = (self.cgram[self.ac & 0x3F] if self.to_cg
                 else self.ddram[self._ddidx(self.ac)])
            self._step_ac()
            return v
        return self.ac & 0x7F                     # busy flag: never busy yet

    def lines(self):
        def txt(b):
            return ''.join(chr(c) if 32 <= c < 127 else '.' for c in b)
        return txt(self.ddram[0:16]), txt(self.ddram[40:56])


class SubBoard:
    """IC13, the HD6805S1 sub-CPU, running its real mask ROM, plus the parts
    on its ports: keyboard contacts, panel switches, M58990 A/D and the
    IRQ1 handshake flip-flop to the main CPU.

    Wiring per the schematic (docs/SUB_CPU.md):
      B0-B3   group select (IC1/IC2 40H138): 0-12 keyboard (12 = low C),
              13-15 panel rows SA-SC
      B4 low  enables IC4 (40H240): break contacts / switches S1-S8
      B5 low  enables IC3 (40H240): make contacts / switches S9-S16
      B6      inverted (IC6) to A/D OE: low puts the data on port A
      B7      inverted (IC6) to A/D START and ALE
      A0-A7   data in; message bytes out to main P10-P17 (DDRA = $FF)
      C0      falling edge (470p into /PR) sets IC5 flip-flop: /Q = READY
              to main IRQ1 and P21 goes low, Q = C1 goes high
      C1      flip-flop Q (byte pending); main ACEPT ($280C) clears it
      C2      BUSY = main P20 through the 4053 (high = main ready)
      C3      A/D EOC
    Keyboard: port A bit k = octave k, key code = $20 + group + 12k (code
    31 = group 12 bit 0, the lowest C = MIDI 36, so MIDI = code + 5). Port
    A lines are pulled up and read through inverting buffers, and a closed
    contact pulls its line to the selected (low) decoder output, so a
    closed contact reads 1 and an unconnected bit reads 0. Break contacts
    are closed at rest (1); the 1->0 edge starts the touch timer. Make
    contacts and panel switches read 1 while closed / pressed; the ROM
    sends $98 for a press (0->1) and $99 for a release.
    """

    # A/D inputs, 8-bit raw. Order as the firmware's $90+n sources: 0 data
    # entry, 1 pitch bend (centre), 2 mod wheel, 3 foot, 4 breath, 5 after
    # touch, 6 battery, 7 unused.
    ADC_POWER_UP = [0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0xA0, 0x00]
    # M58990P timing at the 250 kHz CLK (4 us), counted from START falling
    # (B7 rising): EOC drops after 1-8 clocks (we take 4), the result is
    # latched and EOC rises after 64 compare clocks + that delay + 1 latch
    # clock. The ROM holds START high ~60 us, so the conversion starts then.
    ADC_EOC_US = 4 * 4
    ADC_CONV_US = (64 + 4 + 1) * 4

    def __init__(self, main, rom, dump=None):
        from hd6805 import HD6805
        self.main = main
        self.brk = {c: 1 for c in range(31, 92)}
        self.mk = {c: 0 for c in range(31, 92)}
        self.panel = [0x00] * 6    # rows: S1-S8 / S9-S16 per group 13-15
        self.adc_in = list(self.ADC_POWER_UP)
        self.adc_ch = 0
        self.adc_data = 0
        self.adc_eoc = 1
        self.adc_events = []       # (us, what)
        self.kbd_events = []       # (us, table, code, value)
        self.ff = False
        self.b = 0xFF
        self.c0 = 1
        self.sent = []             # (sub us, byte)
        self.cpu = HD6805(rom, self.port_in, self.port_out)
        self.dump = None
        if dump:
            self.start_dump(dump)

    def start_dump(self, f):
        """Write a replay trace for sim/tb_hd6805.sv from reset on."""
        from hd6805 import trace_rom, trace_reset
        assert self.cpu.cycles == 0, "the trace starts at reset"
        self.dump = f
        f.write(trace_rom(self.cpu.rom))
        f.write(trace_reset(self.cpu, 0))
        self.cpu.trace = []

    # contacts ---------------------------------------------------------
    @staticmethod
    def code_of(note):
        code = note - 5
        assert 31 <= code <= 91, "note %d off the keyboard" % note
        return code

    def press(self, note, travel_us):
        """Key down: break opens now, make closes travel_us later."""
        code, t = self.code_of(note), self.cpu.cycles
        self.kbd_events += [(t, self.brk, code, 0),
                            (t + travel_us, self.mk, code, 1)]
        self.kbd_events.sort(key=lambda e: e[0])

    def release(self, note, travel_us=5000):
        code, t = self.code_of(note), self.cpu.cycles
        self.kbd_events += [(t, self.mk, code, 0),
                            (t + travel_us, self.brk, code, 1)]
        self.kbd_events.sort(key=lambda e: e[0])

    def _group_bits(self, table, g):
        if g == 12:
            return table[31]
        v = 0
        for k in range(5):
            v |= table[0x20 + g + 12 * k] << k
        return v

    # ports ------------------------------------------------------------
    def port_in(self, n):
        if n == 0:
            b = self.b
            if not b & 0x40:
                return self.adc_data
            g = b & 0x0F
            if not b & 0x10:
                return (self._group_bits(self.brk, g) if g < 13
                        else self.panel[g - 13])
            if not b & 0x20:
                return (self._group_bits(self.mk, g) if g < 13
                        else self.panel[g - 10])
            return 0xFF
        if n == 2:
            m = self.main
            ready = m.ddr2 & 1 and m.p2 & 1
            return (0x01 | (0x02 if self.ff else 0) | (0x04 if ready else 0)
                    | (0x08 if self.adc_eoc else 0))
        return 0xFF

    def port_out(self, n, v, ddr):
        v = (v & ddr) | (~ddr & 0xFF)          # undriven pins float high
        if n == 0:
            if ddr == 0xFF:
                self.main.p1_in = v
        elif n == 1:
            if self.b & 0x80 and not v & 0x80:
                self.adc_latch(v & 7)
            elif not self.b & 0x80 and v & 0x80:
                self.adc_start()
            self.b = v
        elif n == 2:
            c0 = v & 1
            if self.c0 and not c0:
                self.ff = True
                self.main.irq1 = True
                self.main.p2_in &= ~0x02
                self.sent.append((self.cpu.cycles, self.main.p1_in))
            self.c0 = c0

    def acept(self):
        self.ff = False
        self.main.irq1 = False
        self.main.p2_in |= 0x02

    # A/D --------------------------------------------------------------
    # START and ALE are both B7 inverted (IC6). B7 falling = START/ALE
    # rising: the channel is latched and the SAR held in reset. B7 rising =
    # START falling: the conversion runs from here.
    def adc_latch(self, ch):
        self.adc_ch = ch
        self.adc_events = []

    def adc_start(self):
        t = self.cpu.cycles
        self.adc_events = [(t + self.ADC_EOC_US, 'eoc0'),
                           (t + self.ADC_CONV_US, 'done')]

    def _events(self, now):
        while self.adc_events and self.adc_events[0][0] <= now:
            _, what = self.adc_events.pop(0)
            if what == 'eoc0':
                self.adc_eoc = 0
            else:
                self.adc_data = self.adc_in[self.adc_ch]
                self.adc_eoc = 1
        while self.kbd_events and self.kbd_events[0][0] <= now:
            _, table, code, val = self.kbd_events.pop(0)
            table[code] = val

    def run_to(self, us):
        cpu = self.cpu
        while cpu.cycles < us:
            self._events(cpu.cycles)
            cpu.step()
            if self.dump:
                from hd6805 import trace_step
                for e in cpu.trace:
                    self.dump.write(trace_step(e))
                cpu.trace.clear()

    def messages(self):
        """Pair the sent bytes into (us, byte0, byte1) messages."""
        s = self.sent
        return [(s[i][0], s[i][1], s[i + 1][1])
                for i in range(0, len(s) - 1, 2)]


class Board:
    def __init__(self, rom, sub_rom, sub_dump=None):
        assert len(rom) == 0x4000, "firmware image must be 16 KB"
        self.rom = rom
        self.ram = bytearray(0x1800)
        self.ram[0x1328] = 2  # $2328: power-on pitch bend range in semitones
        for offset in (0, 2, 6):  # Wheel, foot and channel pressure
            self.ram[0x132E + offset] = 1  # Pitch only
            self.ram[0x1336 + offset] = 50
        self.lcd = HD44780()
        self.ppi_ctrl = 0x9B
        self.pa = self.pb = 0
        self.pc_in = 0x7C             # LCD not busy, no cartridge, pedals up
        self.cart = None              # 4096 bytes: see insert()
        self.leds = [0, 0]
        self.egs = {}
        self.egs_log = []
        self.ops_log = []
        self.dac = None
        self.cpu = HD6303(self.read, self.write)
        self.sub = SubBoard(self.cpu, sub_rom, sub_dump)
        self.sclk_acc = 0
        self.cpu.hook = self.hook
        self.dump = None
        # Reset again now that the hook is attached, so the reset cycles see
        # the same pins as everything after them (and land in the dump).
        self.cpu.cycles = 0
        self.cpu.reset()

    def hook(self):
        """Called by the CPU at the end of every E cycle."""
        # 250 kHz SCI clock on P22: toggle at 500 kHz, phase accumulator in
        # units of 1/2 E-cycle Hz so it stays exact (E = 1178312.5 Hz).
        self.sclk_acc += 1000000
        if self.sclk_acc >= 2356625:
            self.sclk_acc -= 2356625
            self.cpu.p2_in ^= 0x04
        # Sub-CPU: 4 MHz crystal, 1 us cycles. Run it up to the end of this E
        # cycle (E = 9.4265 MHz / 8, so 8 / 9.4265 us per E cycle).
        self.sub.run_to(self.cpu.cycles * 8000000 // 9426500)

    def insert(self, data, protect=True):
        """Put a cartridge in the slot, or take it out (None)."""
        self.cart = None if data is None else bytearray(data)
        self.pc_in |= 0x60
        if data is not None:
            assert len(data) == 4096
            self.pc_in &= ~(0x20 if protect else 0x60)

    # PPI --------------------------------------------------------------
    def ppi_write(self, a, v):
        if a == 3:
            if v & 0x80:
                self.ppi_ctrl = v
            return
        if a == 0:
            self.pa = v
        elif a == 1:
            old = self.pb
            self.pb = v
            # LCD E falling edge with RW low latches a write
            if old & 4 and not v & 4 and not old & 2:
                self.lcd.write(old & 1, self.pa)

    def ppi_read(self, a):
        lcd_out = self.pb & 4 and self.pb & 2
        if a == 0:
            if self.ppi_ctrl & 0x10:
                return self.lcd.read(self.pb & 1) if lcd_out else 0xFF
            return self.pa
        if a == 1:
            return self.pb
        if a == 2:
            v = self.pc_in
            if lcd_out and not self.pb & 1:
                v = (v & 0x7F) | (self.lcd.read(0) & 0x80)
            return v
        return 0xFF

    # bus --------------------------------------------------------------
    def read(self, a):
        if a >= 0xC000:
            return self.rom[a - 0xC000]
        if 0x1000 <= a < 0x2800:
            return self.ram[a - 0x1000]
        if 0x2800 <= a < 0x2804:
            return self.ppi_read(a - 0x2800)
        if 0x4000 <= a < 0x5000:
            return self.cart[a - 0x4000] if self.cart else 0xFF
        return 0xFF

    def write(self, a, v):
        cyc = self.cpu.cycles
        if 0x1000 <= a < 0x2800:
            self.ram[a - 0x1000] = v
        elif 0x4000 <= a < 0x5000:
            if self.cart and not self.pc_in & 0x40:
                self.cart[a - 0x4000] = v
        elif 0x2800 <= a < 0x2804:
            self.ppi_write(a - 0x2800, v)
        elif a in (0x2804, 0x2805):
            self.ops_log.append((cyc, a, v))
        elif a == 0x280A:
            self.dac = v & 7
        elif a == 0x280C:
            self.sub.acept()
        elif a in (0x280E, 0x280F):
            self.leds[a - 0x280E] = v
        elif 0x3000 <= a < 0x3800:
            r = a & 0xFF
            self.egs[r] = v
            self.egs_log.append((cyc, r, v))

    def run(self, cycles):
        cpu = self.cpu
        end = cpu.cycles + cycles
        while cpu.cycles < end:
            cpu.step()
            if self.dump:
                for a, rw, v, ext, irq, p1, p2 in cpu.trace:
                    # addr rw data ext irq1 p1 p2 (data XX for dummies)
                    self.dump.write("%04X %d %s %d %d %02X %02X\n" % (
                        a, rw == 'r', "XX" if v is None else "%02X" % v,
                        ext, irq, p1, p2))
            cpu.trace.clear()


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("firmware")
    ap.add_argument("--sub", default=os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "rom", "dx7",
        "hd6805s1p-a33.ic13"), help="sub-CPU mask ROM (2 KB)")
    ap.add_argument("--secs", type=float, default=2.0)
    ap.add_argument("--trace", help="write a bus-cycle trace for tb_hd6303")
    ap.add_argument("--sub-trace", help="write a step trace for tb_hd6805")
    ap.add_argument("--bank", help="32-voice .syx loaded into internal RAM")
    ap.add_argument("--key", action="append", default=[],
                    help="time:note:travel_ms (break-to-make time); "
                    "travel 0 = key up")
    ap.add_argument("--msgs", action="store_true",
                    help="list the sub-CPU messages")
    args = ap.parse_args()

    sub_dump = (open(args.sub_trace, "w", newline="\n")
                if args.sub_trace else None)
    b = Board(open(args.firmware, 'rb').read(), open(args.sub, 'rb').read(),
              sub_dump)
    if args.bank:
        syx = open(args.bank, 'rb').read()
        b.ram[0:4096] = syx[6:6 + 4096]
    # The dump starts with the reset vector fetch done in the constructor.
    if args.trace:
        b.dump = open(args.trace, "w", newline="\n")
    events = sorted(tuple(float(f) if i != 1 else int(f)
                          for i, f in enumerate(k.split(":")))
                    for k in args.key)
    t = 0.0
    marks = []
    for when, note, travel in events + [(args.secs, None, None)]:
        b.run(int((when - t) * E_HZ))
        t = when
        if note is not None:
            marks.append((len(b.ops_log), len(b.egs_log), when, note, travel))
            if travel:
                b.sub.press(note, int(travel * 1000))
            else:
                b.sub.release(note)
    if b.dump:
        b.dump.close()
    if sub_dump:
        sub_dump.close()
    l1, l2 = b.lcd.lines()
    print("cycles %d  pc %04X  sp %04X" % (b.cpu.cycles, b.cpu.pc, b.cpu.sp))
    print("+" + "-" * 16 + "+")
    print("|%s|\n|%s|" % (l1, l2))
    print("+" + "-" * 16 + "+")
    print("LEDs %02X %02X  DAC %s" % (b.leds[0], b.leds[1], b.dac))
    print("LCD writes %d  OPS writes %d  EGS writes %d" %
          (len(b.lcd.log), len(b.ops_log), len(b.egs_log)))
    msgs = b.sub.messages()
    print("sub messages %d" % len(msgs))
    if args.msgs:
        for us, b0, b1 in msgs:
            print("  %9.3f ms  %02X %02X" % (us / 1000, b0, b1))
    for i, (ops, egs, when, note, travel) in enumerate(marks):
        end = marks[i + 1][:2] if i + 1 < len(marks) else (None, None)
        print("key %d %s at %.3f s: OPS writes %d, EGS writes %d after" % (
            note, "down %.1f ms" % travel if travel else "up", when,
            len(b.ops_log[ops:end[0]]), len(b.egs_log[egs:end[1]])))


if __name__ == '__main__':
    main()
