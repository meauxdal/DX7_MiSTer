#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Instruction-level model of the Hitachi HD6805S1 (the DX7 sub-CPU).

Source: Hitachi HD6805S1 data sheet (refs/HD6805S1.pdf): memory map (Fig. 2),
registers, timer, interrupts (Table 1, 11 cycles to stack and vector) and
instruction set (Tables 2-6, op codes, bytes and cycles). Flag behaviour
follows the data sheet's Table 7 and agrees with MAME's m6805 core.

The HD6805 runs its whole bus inside the chip, so nothing outside sees
individual bus cycles. The model therefore steps one instruction at a time
and counts cycles (1 cycle = 4 oscillator clocks, so 1 MHz on the DX7's
4 MHz crystal). Port pins and /INT are sampled once at the start of each
step. Within a step, memory accesses take one cycle each in the order the
instruction needs them, then the step idles out its data sheet cycle count;
the timer is brought up to date before TDR/TCR accesses so they land on the
same cycle as in rtl/cpu/hd6805.sv (a read sees the ticks of earlier cycles,
a write wins over a tick in its own cycle).

Memory map (11-bit address, 2 KB):
  $000-$002  ports A, B, C (C is 4 bits wide, C4-C7 read as 1)
  $004-$006  data direction registers A, B, C (write only, read $FF)
  $008       timer data register (TDR)
  $009       timer control register (TCR)
  $040-$07F  RAM (64 bytes; the stack lives at the top, SP = $61-$7F)
  $080-$7FF  mask ROM (user code from $3C0, self check $784-$7F7,
             vectors $7F8-$7FF: timer, INT, SWI, reset)

The system supplies port_in(n) -> pin levels of port n and gets
port_out(n, value, ddr) whenever an output latch or DDR changes. self.int_pin
is the /INT pin level (True = high), self.timer_pin the TIMER input.
"""

import sys

# Condition code bits (upper three read as 1)
C, Z, N, I, H = 1, 2, 4, 8, 16

V_TIMER, V_INT, V_SWI, V_RESET = 0x7F8, 0x7FA, 0x7FC, 0x7FE
AMASK = 0x7FF

# ----------------------------------------------------------------------
# Op code table: op -> (mnemonic, mode, cycles). Shared with the
# disassembler. Modes: inh, imm, dir, ext, ix, ix1, ix2, rel, bsc (bit
# set/clear), btb (bit test and branch).
# ----------------------------------------------------------------------
OPS = {}

for _n in range(8):
    OPS[0x00 + 2 * _n] = ("BRSET%d" % _n, "btb", 10)
    OPS[0x01 + 2 * _n] = ("BRCLR%d" % _n, "btb", 10)
    OPS[0x10 + 2 * _n] = ("BSET%d" % _n, "bsc", 7)
    OPS[0x11 + 2 * _n] = ("BCLR%d" % _n, "bsc", 7)

for _i, _m in enumerate("BRA BRN BHI BLS BCC BCS BNE BEQ BHCC BHCS BPL BMI "
                        "BMC BMS BIL BIH".split()):
    OPS[0x20 + _i] = (_m, "rel", 4)

RMW = {0x0: "NEG", 0x3: "COM", 0x4: "LSR", 0x6: "ROR", 0x7: "ASR",
       0x8: "LSL", 0x9: "ROL", 0xA: "DEC", 0xC: "INC", 0xD: "TST",
       0xF: "CLR"}
for _lo, _m in RMW.items():
    OPS[0x30 | _lo] = (_m, "dir", 6)
    OPS[0x40 | _lo] = (_m + "A", "inh", 4)
    OPS[0x50 | _lo] = (_m + "X", "inh", 4)
    OPS[0x60 | _lo] = (_m, "ix1", 7)
    OPS[0x70 | _lo] = (_m, "ix", 6)

OPS.update({
    0x80: ("RTI", "inh", 9), 0x81: ("RTS", "inh", 6), 0x83: ("SWI", "inh", 11),
    0x97: ("TAX", "inh", 2), 0x98: ("CLC", "inh", 2), 0x99: ("SEC", "inh", 2),
    0x9A: ("CLI", "inh", 2), 0x9B: ("SEI", "inh", 2), 0x9C: ("RSP", "inh", 2),
    0x9D: ("NOP", "inh", 2), 0x9F: ("TXA", "inh", 2),
    0xAD: ("BSR", "rel", 8),
})

ALU = "SUB CMP SBC CPX AND BIT LDA STA EOR ADC ORA ADD JMP JSR LDX STX".split()
# cycles per mode for ordinary reads; STA/STX one more, JMP one less,
# JSR its own column (data sheet Table 2)
_MODES = [(0xA, "imm", 2), (0xB, "dir", 4), (0xC, "ext", 5),
          (0xD, "ix2", 6), (0xE, "ix1", 5), (0xF, "ix", 4)]
_JSR = {"dir": 7, "ext": 8, "ix2": 9, "ix1": 8, "ix": 7}
for _hi, _mode, _cyc in _MODES:
    for _lo, _m in enumerate(ALU):
        if _mode == "imm" and _m in ("STA", "STX", "JMP", "JSR"):
            continue
        c = _cyc
        if _m in ("STA", "STX"):
            c += 1
        elif _m == "JMP":
            c -= 1
        elif _m == "JSR":
            c = _JSR[_mode]
        OPS[(_hi << 4) | _lo] = (_m, _mode, c)

LEN = {"inh": 1, "ix": 1, "imm": 2, "dir": 2, "ix1": 2, "rel": 2, "bsc": 2,
       "ext": 3, "ix2": 3, "btb": 3}


class IllegalOp(Exception):
    pass


class HD6805:
    RAM_LO = 0x40

    def __init__(self, rom, port_in=None, port_out=None, timer_div=6,
                 timer_ext=(1, 4)):
        """rom: the 2 KB dump (addresses $000-$7FF; $000-$07F ignored).

        The timer's clock source and prescaler are mask options, not
        readable from the dump. timer_div is log2 of the prescaler (0-7).
        timer_ext = (num, den) counts TIMER-pin clock edges at num/den per
        CPU cycle (the DX7 feeds 250 kHz into TIMER, 1/4 of the 1 MHz
        cycle rate); None counts CPU cycles gated by self.timer_pin.
        Defaults: /64 on the 250 kHz pin, 256 us per count. The ROM writes
        TCR = $76 at reset (external source, prescaler 6); on the S1 those
        bits are fixed at manufacture, so we take the write as the chosen
        mask options. Not checked against hardware."""
        assert len(rom) == 0x800, "HD6805S1 ROM must be 2 KB"
        self.rom = bytes(rom)
        self.port_in = port_in or (lambda n: 0xFF)
        self.port_out = port_out or (lambda n, v, ddr: None)
        self.timer_div = timer_div
        self.timer_ext = timer_ext
        self._tacc = 0
        self.int_pin = True
        self.timer_pin = True
        self.cycles = 0
        self.trace = None          # list -> trace_state() + (n, op)
        self.ram = bytearray(0x40)     # powers up clear, kept over reset
        self.pins = [0xFF] * 3
        self.icyc = self._tdone = 0
        self.reset()

    # ------------------------------------------------------------------
    def reset(self):
        self.a = self.x = 0
        self.sp = 0x7F
        self.cc = 0xE0 | I
        self.latch = [0, 0, 0]
        self.ddr = [0, 0, 0]
        self.tdr = 0xFF
        self.prescale = 0x7F
        self.tcr = 0x40            # request clear, mask set
        self.int_req = False
        self._int_last = self.int_pin
        self.waiting = False
        for n in range(3):
            self.port_out(n, self.latch[n], self.ddr[n])
        self.pc = self.rd16(V_RESET)
        self.icyc = 0

    # ------------------------------------------------------------------
    # Memory
    # ------------------------------------------------------------------
    PMASK = (0x00, 0x00, 0xF0)     # bits not present on each port

    def port_read(self, n):
        pins = self.pins[n]
        d = self.ddr[n]
        return self.PMASK[n] | (self.latch[n] & d) | (pins & ~d & 0xFF)

    def _catchup(self, k):
        """Bring the timer up to cycle k of the current step."""
        if k > self._tdone:
            self.timer(k - self._tdone)
            self._tdone = k

    def read(self, a):
        a &= AMASK
        i = self.icyc
        self.icyc += 1
        if a >= 0x80:
            return self.rom[a]
        if a >= self.RAM_LO:
            return self.ram[a - self.RAM_LO]
        if a <= 2:
            return self.port_read(a)
        if a == 8:
            self._catchup(i)
            return self.tdr
        if a == 9:
            self._catchup(i)
            return self.tcr & 0xF7     # PSC reads as 0
        return 0xFF

    def write(self, a, v):
        a &= AMASK
        v &= 0xFF
        i = self.icyc
        self.icyc += 1
        if a >= 0x80:
            return
        if a >= self.RAM_LO:
            self.ram[a - self.RAM_LO] = v
        elif a <= 2:
            v &= ~self.PMASK[a] & 0xFF
            if v != self.latch[a]:
                self.latch[a] = v
                self.port_out(a, v, self.ddr[a])
        elif 4 <= a <= 6:
            n = a - 4
            v &= ~self.PMASK[n] & 0xFF
            if v != self.ddr[n]:
                self.ddr[n] = v
                self.port_out(n, self.latch[n], v)
        elif a == 8:
            self._catchup(i + 1)
            self.tdr = v
        elif a == 9:
            self._catchup(i + 1)
            # TIR can only be cleared by software; PSC ignored (no prescaler
            # clear on the S1). Source and divisor are mask options.
            self.tcr = (self.tcr & (v & 0x80)) | (v & 0x77)

    def rd16(self, a):
        return (self.read(a) << 8) | self.read(a + 1)

    def fetch(self):
        v = self.read(self.pc)
        self.pc = (self.pc + 1) & AMASK
        return v

    def push(self, v):
        self.write(self.sp, v)
        self.sp = self.sp - 1 if self.sp > 0x60 else 0x7F

    def pull(self):
        self.sp = self.sp + 1 if self.sp < 0x7F else 0x60
        return self.read(self.sp)

    # ------------------------------------------------------------------
    # Timer: clock (TIMER pin edges, or phi2 gated by TIMER) through a
    # 2^div prescaler. On the DX7 the vectors show the timer interrupt is
    # unused; the ROM reads TDR to time key travel (initial touch).
    # ------------------------------------------------------------------
    def timer(self, n):
        if self.timer_ext:
            num, den = self.timer_ext
            self._tacc += n * num
            n, self._tacc = divmod(self._tacc, den)
        elif not self.timer_pin:
            return
        mask = (1 << self.timer_div) - 1
        p = (self.prescale & mask) + n
        dec = p >> self.timer_div
        self.prescale = p & 0x7F
        if dec:
            if (self.tdr or 256) <= dec:
                self.tcr |= 0x80
            self.tdr = (self.tdr - dec) & 0xFF

    # ------------------------------------------------------------------
    # Flags and ALU
    # ------------------------------------------------------------------
    def nz(self, r):
        self.cc = (self.cc & ~(N | Z)) | (N if r & 0x80 else 0) | \
            (0 if r & 0xFF else Z)

    def setc(self, c):
        self.cc = (self.cc | C) if c else (self.cc & ~C)

    def add(self, a, m, c):
        r = a + m + c
        self.cc &= ~(H | C)
        if (a ^ m ^ r) & 0x10:
            self.cc |= H
        self.setc(r & 0x100)
        self.nz(r)
        return r & 0xFF

    def sub(self, a, m, c):
        r = a - m - c
        self.setc(r < 0)
        self.nz(r & 0xFF)
        return r & 0xFF

    def rmw(self, op, v):
        c = self.cc & C
        if op == "NEG":
            r = (-v) & 0xFF
            self.setc(r != 0)
        elif op == "COM":
            r = ~v & 0xFF
            self.setc(1)
        elif op == "LSR":
            self.setc(v & 1)
            r = v >> 1
        elif op == "ROR":
            self.setc(v & 1)
            r = (v >> 1) | (0x80 if c else 0)
        elif op == "ASR":
            self.setc(v & 1)
            r = (v >> 1) | (v & 0x80)
        elif op == "LSL":
            self.setc(v & 0x80)
            r = (v << 1) & 0xFF
        elif op == "ROL":
            self.setc(v & 0x80)
            r = ((v << 1) | c) & 0xFF
        elif op == "DEC":
            r = (v - 1) & 0xFF
        elif op == "INC":
            r = (v + 1) & 0xFF
        elif op == "TST":
            r = v
        else:                      # CLR
            r = 0
        self.nz(r)
        return r

    def branch_taken(self, m):
        cc = self.cc
        t = {
            "BRA": True, "BRN": False,
            "BHI": not cc & (C | Z), "BLS": bool(cc & (C | Z)),
            "BCC": not cc & C, "BCS": bool(cc & C),
            "BNE": not cc & Z, "BEQ": bool(cc & Z),
            "BHCC": not cc & H, "BHCS": bool(cc & H),
            "BPL": not cc & N, "BMI": bool(cc & N),
            "BMC": not cc & I, "BMS": bool(cc & I),
            "BIL": not self.int_pin, "BIH": self.int_pin,
            "BSR": True,
        }
        return t[m]

    # ------------------------------------------------------------------
    # Execution
    # ------------------------------------------------------------------
    def interrupt(self, vec):
        self.push(self.pc & 0xFF)
        self.push(self.pc >> 8)
        self.push(self.x)
        self.push(self.a)
        self.push(self.cc)
        self.cc |= I
        self.pc = self.rd16(vec) & AMASK
        return 11

    def trace_state(self):
        """State at a step boundary, as tb_hd6805.sv checks it."""
        return (self.cycles, self.pc, self.a, self.x, self.cc, self.sp,
                self.tdr, self.tcr, self.prescale,
                self.latch[0], self.latch[1], self.latch[2],
                self.ddr[0], self.ddr[1], self.ddr[2],
                int(self.int_pin), self.pins[0], self.pins[1], self.pins[2],
                int(self.timer_pin))

    def step(self):
        """Run one instruction or interrupt entry; returns its cycles."""
        self.pins = [self.port_in(n) & 0xFF for n in range(3)]
        self.icyc = self._tdone = 0
        start = self.trace_state() if self.trace is not None else None
        # /INT is latched on its falling edge
        if self._int_last and not self.int_pin:
            self.int_req = True
        self._int_last = self.int_pin
        op = -1
        if not self.cc & I and self.int_req:
            self.int_req = False
            n = self.interrupt(V_INT)
        elif not self.cc & I and self.tcr & 0x80 and not self.tcr & 0x40:
            n = self.interrupt(V_TIMER)
        else:
            pc = self.pc
            op = self.fetch()
            if op not in OPS:
                raise IllegalOp("illegal op %02X at %03X" % (op, pc))
            m, mode, n = OPS[op]
            self.execute(op, m, mode)
        assert self.icyc <= n
        self._catchup(n)
        self.cycles += n
        if start is not None:
            self.trace.append(start + (n, op))
        return n

    def ea(self, mode):
        if mode == "dir":
            return self.fetch()
        if mode == "ext":
            hi = self.fetch()
            return ((hi << 8) | self.fetch()) & AMASK
        if mode == "ix":
            return self.x
        if mode == "ix1":
            return (self.fetch() + self.x) & AMASK
        if mode == "ix2":
            hi = self.fetch()
            return (((hi << 8) | self.fetch()) + self.x) & AMASK
        raise ValueError(mode)

    def execute(self, op, m, mode):
        if mode == "btb":
            v = self.read(self.fetch())
            rel = self.fetch()
            bit = (v >> ((op >> 1) & 7)) & 1
            self.setc(bit)
            if bit == (0 if op & 1 else 1):
                self.pc = (self.pc + rel - (256 if rel & 0x80 else 0)) & AMASK
            return
        if mode == "bsc":
            a = self.fetch()
            b = 1 << ((op >> 1) & 7)
            v = self.read(a)
            self.write(a, (v & ~b) if op & 1 else (v | b))
            return
        if mode == "rel":
            rel = self.fetch()
            if m == "BSR":
                self.push(self.pc & 0xFF)
                self.push(self.pc >> 8)
            if self.branch_taken(m):
                self.pc = (self.pc + rel - (256 if rel & 0x80 else 0)) & AMASK
            return
        if 0x30 <= op < 0x80:
            if mode == "inh":
                name = m[:-1]
                if op < 0x50:
                    self.a = self.rmw(name, self.a)
                else:
                    self.x = self.rmw(name, self.x)
            else:
                a = self.ea(mode)
                r = self.rmw(m, self.read(a))
                if m != "TST":
                    self.write(a, r)
            return
        if op < 0xA0:
            self.control(m)
            return
        self.alu(m, mode)

    def control(self, m):
        if m == "RTI":
            self.cc = self.pull() | 0xE0
            self.a = self.pull()
            self.x = self.pull()
            hi = self.pull()
            self.pc = ((hi << 8) | self.pull()) & AMASK
        elif m == "RTS":
            hi = self.pull()
            self.pc = ((hi << 8) | self.pull()) & AMASK
        elif m == "SWI":
            self.interrupt(V_SWI)
        elif m == "TAX":
            self.x = self.a
        elif m == "TXA":
            self.a = self.x
        elif m == "CLC":
            self.cc &= ~C
        elif m == "SEC":
            self.cc |= C
        elif m == "CLI":
            self.cc &= ~I
        elif m == "SEI":
            self.cc |= I
        elif m == "RSP":
            self.sp = 0x7F

    def alu(self, m, mode):
        if mode == "imm":
            v = self.fetch()
            a = None
        else:
            a = self.ea(mode)
            if m == "JMP":
                self.pc = a
                return
            if m == "JSR":
                self.push(self.pc & 0xFF)
                self.push(self.pc >> 8)
                self.pc = a
                return
            if m == "STA":
                self.write(a, self.a)
                self.nz(self.a)
                return
            if m == "STX":
                self.write(a, self.x)
                self.nz(self.x)
                return
            v = self.read(a)
        c = self.cc & C
        if m == "SUB":
            self.a = self.sub(self.a, v, 0)
        elif m == "CMP":
            self.sub(self.a, v, 0)
        elif m == "SBC":
            self.a = self.sub(self.a, v, c)
        elif m == "CPX":
            self.sub(self.x, v, 0)
        elif m == "AND":
            self.a &= v
            self.nz(self.a)
        elif m == "BIT":
            self.nz(self.a & v)
        elif m == "LDA":
            self.a = v
            self.nz(v)
        elif m == "EOR":
            self.a ^= v
            self.nz(self.a)
        elif m == "ADC":
            self.a = self.add(self.a, v, c)
        elif m == "ORA":
            self.a |= v
            self.nz(self.a)
        elif m == "ADD":
            self.a = self.add(self.a, v, 0)
        elif m == "LDX":
            self.x = v
            self.nz(v)


# ----------------------------------------------------------------------
# Replay traces for sim/tb_hd6805.sv
# ----------------------------------------------------------------------
def trace_rom(rom):
    """L line: load the 2 KB ROM image."""
    return "L " + bytes(rom).hex().upper() + "\n"


def trace_reset(cpu, base):
    """R line: reset with the timer mask options; ext-clock edges fall on
    the cycles k where (k - base + 1) % den == 0 (timer_ext = (1, den))."""
    ext = cpu.timer_ext
    assert ext is None or (ext[0] == 1 and ext[1] >= 2)
    return "R %d %d %d %d\n" % (cpu.timer_div, ext is not None,
                                 ext[1] if ext else 0, base)


def trace_step(e):
    """S line: cycle n pc a x cc sp tdr tcr pre la lb lc da db dc int pa pb
    pc tpin op (state at the step start, pins during the step)."""
    return ("S %d %d %03X %02X %02X %02X %02X %02X %02X %02X %02X %02X %X "
            "%02X %02X %X %d %02X %02X %X %d %s\n" % (
                e[0], e[20], e[1], e[2], e[3], e[4], e[5], e[6], e[7], e[8],
                e[9], e[10], e[11], e[12], e[13], e[14], e[15], e[16], e[17],
                e[18] & 0x0F, e[19], "--" if e[21] < 0 else "%02X" % e[21]))


# ----------------------------------------------------------------------
# Disassembler
# ----------------------------------------------------------------------
NAMES = {0x00: "PORTA", 0x01: "PORTB", 0x02: "PORTC", 0x04: "DDRA",
         0x05: "DDRB", 0x06: "DDRC", 0x08: "TDR", 0x09: "TCR"}


def disasm(mem, pc, names=NAMES):
    """Return (text, length, targets) for the instruction at pc."""
    op = mem[pc]
    if op not in OPS:
        return ("FCB  $%02X" % op, 1, [])
    m, mode, _ = OPS[op]
    n = LEN[mode]
    b = [mem[(pc + i) & AMASK] for i in range(n)]

    def sym(a):
        return names.get(a, "$%02X" % a if a < 0x100 else "$%03X" % a)

    def rel(off, at):
        return (pc + at + off - (256 if off & 0x80 else 0)) & AMASK

    tg = []
    if mode == "inh":
        arg = ""
    elif mode == "imm":
        arg = "#$%02X" % b[1]
    elif mode == "dir":
        arg = sym(b[1])
    elif mode == "ext":
        a = (b[1] << 8) | b[2]
        arg = sym(a & AMASK)
        if m in ("JMP", "JSR"):
            tg = [a & AMASK]
    elif mode == "ix":
        arg = ",X"
    elif mode == "ix1":
        arg = "$%02X,X" % b[1]
    elif mode == "ix2":
        arg = "$%03X,X" % ((b[1] << 8) | b[2])
    elif mode == "rel":
        t = rel(b[1], 2)
        arg = "$%03X" % t
        tg = [t]
    elif mode == "bsc":
        arg = sym(b[1])
    else:  # btb
        t = rel(b[2], 3)
        arg = "%s,$%03X" % (sym(b[1]), t)
        tg = [t]
    if m in ("JMP", "JSR") and mode == "dir":
        tg = [b[1]]
    return ("%-6s %s" % (m, arg), n, tg)


def trace_code(mem, entries):
    """Follow control flow from entries; return set of instruction starts."""
    seen = set()
    todo = list(entries)
    while todo:
        pc = todo.pop()
        while pc not in seen and 0x80 <= pc <= AMASK:
            seen.add(pc)
            op = mem[pc]
            if op not in OPS:
                break
            m, mode, _ = OPS[op]
            _, n, tg = disasm(mem, pc)
            todo.extend(tg)
            if m in ("JMP", "BRA", "RTS", "RTI"):
                break
            pc = (pc + n) & AMASK
    return seen


def listing(rom, lo=0x80, hi=0x800, entries=None):
    mem = rom
    if entries is None:
        entries = [((mem[v] << 8) | mem[v + 1]) & AMASK
                   for v in (V_TIMER, V_INT, V_SWI, V_RESET)]
    code = trace_code(mem, entries)
    labels = set()
    for pc in code:
        labels.update(t for t in disasm(mem, pc)[2] if t >= 0x80)
    out = []
    pc = lo
    while pc < hi:
        lab = "L%03X:" % pc if pc in labels else ""
        if pc in code:
            txt, n, _ = disasm(mem, pc)
        else:
            txt, n = "FCB  $%02X" % mem[pc], 1
        raw = " ".join("%02X" % mem[pc + i] for i in range(n))
        out.append("%03X  %-9s %-7s %s" % (pc, raw, lab, txt))
        pc += n
    return "\n".join(out)


if __name__ == "__main__":
    import argparse
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("rom", help="hd6805s1p-a33.ic13 (2 KB)")
    ap.add_argument("--dis", action="store_true", help="print a listing")
    ap.add_argument("--steps", type=int, default=0,
                    help="run N instructions with idle ports, print state")
    args = ap.parse_args()
    rom = open(args.rom, "rb").read()
    if args.dis:
        print(listing(rom))
    if args.steps:
        cpu = HD6805(rom)
        for _ in range(args.steps):
            cpu.step()
        print("cycles %d pc %03X a %02X x %02X cc %02X sp %02X" %
              (cpu.cycles, cpu.pc, cpu.a, cpu.x, cpu.cc, cpu.sp))
