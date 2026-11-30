#!/usr/bin/env python3
# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
"""Bus-cycle-exact model of the Hitachi HD6303R (HD6301V1 core, no ROM).

Source: Hitachi HD6301/HD6303 Series Handbook (1989), HD6301V1/HD6303R
User's Manual: Table 3-3-1 "Cycle by Cycle Operation" for the bus sequence of
every instruction, section 2 for the on-chip timer, SCI, ports and
interrupts. Each call to step() runs one instruction (or one interrupt
entry) and records one entry per E cycle in self.trace as (addr, rw, data):
rw is 'r' or 'w', data is None for the dummy $FFFF cycles.

The HD6301 prefetches: the last cycle of every instruction fetches the next
op code. self.op holds that prefetched op code, belonging to self.pc.

The system supplies bus_read(addr) / bus_write(addr, val) for everything
outside the chip, plus the pin inputs (irq1, p1_in, p2_in) and the SCI
receive line as a byte queue. Internal registers live at $00-$1F and the
internal RAM at $80-$FF (expanded multiplexed mode 2, as on the DX7).
"""

FFFF = 0xFFFF

# Condition code bits
C, V, Z, N, I, H = 1, 2, 4, 8, 16, 32

# Vectors
V_TRAP, V_SCI, V_TOF, V_OCF, V_ICF = 0xFFEE, 0xFFF0, 0xFFF2, 0xFFF4, 0xFFF6
V_IRQ1, V_SWI, V_NMI, V_RESET = 0xFFF8, 0xFFFA, 0xFFFC, 0xFFFE


class HD6303:
    def __init__(self, bus_read, bus_write, mode=2):
        self.bus_read = bus_read
        self.bus_write = bus_write
        self.mode = mode
        self.trace = []
        self.cycles = 0
        # pins
        # Pins hold their value for the current E cycle. The system's hook
        # (called at the end of every cycle) sets them for the next one; the
        # CPU samples them at the end of the cycle, like the RTL's ce.
        self.irq1 = False          # True = asserted (pin low)
        self.nmi_edge = False
        self.p1_in = 0xFF
        self.p2_in = 0x1F          # P22 SCI clock, P23 RX
        self.hook = None
        self.sci_tx = []           # transmitted bytes: (cycle, byte)
        self.ram = bytearray(128)
        self.reset()

    # ------------------------------------------------------------------
    # Reset and on-chip registers
    # ------------------------------------------------------------------
    def reset(self):
        self.a = self.b = 0
        self.x = 0
        self.sp = 0
        self.cc = I | 0xC0
        self.ddr1 = self.ddr2 = self.ddr3 = self.ddr4 = 0
        self.p1 = self.p2 = self.p3 = self.p4 = 0
        self.tcsr = 0
        self.frc = 0
        self.ocr = 0xFFFF
        self.icr = 0
        self.frc_buf = 0           # high byte buffered by a $09 write
        self.frc_latch = 0         # low byte latched by a $09 read
        self.ocr_inhibit = 0
        self.tcsr_read = 0         # flags seen set by the last TCSR read
        self.rmcr = 0
        self.trcsr = 0x20
        self.rdr = 0
        self.tdr = 0
        self.trcsr_read = 0
        self.irq1_s = False
        self.ok_last = self.ok2 = False
        self.sclk_s = [1, 1, 1]
        self.rx_s = 1
        self.rx_act = False
        self.rx_ph = self.rx_bit = self.rx_sh = 0
        self.tx_act = False
        self.tx_ph = self.tx_bit = self.tx_sh = 0
        self.tx_line = 1
        self.ramcr = 0xC0 | 0x7F
        self.sleeping = False
        self.waiting = False
        self.trace = []
        # reset sequence: vector fetch, then op code fetch
        hi = self.read(V_RESET)
        lo = self.read(V_RESET + 1)
        self.pc = (hi << 8) | lo
        self.op = self.read(self.pc)

    def _mode_bits(self):
        return {0: 0, 1: 1, 2: 2, 4: 4, 5: 5, 6: 6, 7: 7}[self.mode] << 5

    def reg_read(self, a):
        if a == 0x02:
            return (self.p1 & self.ddr1) | (self.p1_in & ~self.ddr1 & 0xFF)
        if a == 0x03:
            low = (self.p2 & self.ddr2) | (self.p2_in & ~self.ddr2)
            return self._mode_bits() | (low & 0x1F)
        if a == 0x08:
            self.tcsr_read = self.tcsr & 0xE0
            return self.tcsr
        if a == 0x09:
            if self.tcsr_read & 0x20:
                self.tcsr &= ~0x20
            self.frc_latch = self.frc & 0xFF
            return self.frc >> 8
        if a == 0x0A:
            return self.frc_latch
        if a == 0x0B:
            return self.ocr >> 8
        if a == 0x0C:
            return self.ocr & 0xFF
        if a == 0x0D:
            if self.tcsr_read & 0x80:
                self.tcsr &= ~0x80
            return self.icr >> 8
        if a == 0x0E:
            return self.icr & 0xFF
        if a == 0x11:
            self.trcsr_read = self.trcsr & 0xE0
            return self.trcsr
        if a == 0x12:
            if self.trcsr_read & 0xC0:
                self.trcsr &= ~(self.trcsr_read & 0xC0)
                self.trcsr_read &= ~0xC0
            return self.rdr
        if a == 0x14:
            return self.ramcr
        return 0xFF   # write-only and unused registers read as $FF

    def reg_write(self, a, v):
        if a == 0x00:
            self.ddr1 = v
        elif a == 0x01:
            self.ddr2 = v & 0x1F
        elif a == 0x02:
            self.p1 = v
        elif a == 0x03:
            self.p2 = v & 0x1F
        elif a == 0x04:
            self.ddr3 = v
        elif a == 0x05:
            self.ddr4 = v
        elif a == 0x06:
            self.p3 = v
        elif a == 0x07:
            self.p4 = v
        elif a == 0x08:
            self.tcsr = (self.tcsr & 0xE0) | (v & 0x1F)
        elif a == 0x09:
            self.frc_buf = v
            self.frc = 0xFFF8
            self.ocr_inhibit = 2
        elif a == 0x0A:
            self.frc = (self.frc_buf << 8) | v
            self.ocr_inhibit = 2
        elif a in (0x0B, 0x0C):
            if a == 0x0B:
                self.ocr = (v << 8) | (self.ocr & 0xFF)
                self.ocr_inhibit = 2
            else:
                self.ocr = (self.ocr & 0xFF00) | v
            if self.tcsr_read & 0x40:
                self.tcsr &= ~0x40
                self.tcsr_read &= ~0x40
        elif a == 0x10:
            self.rmcr = v & 0x0F
        elif a == 0x11:
            self.trcsr = (self.trcsr & 0xE0) | (v & 0x1F)
        elif a == 0x13:
            self.tdr = v
            if self.trcsr_read & 0x20:
                self.trcsr &= ~0x20
                self.trcsr_read &= ~0x20
        elif a == 0x14:
            self.ramcr = (v & 0xC0) | 0x3F

    # In expanded multiplexed mode 2, $04-$07 (port 3/4 registers) and $0F
    # (port 3 control) are external addresses (Fig. 2-2-1, notes).
    EXTERNAL_REGS = (0x04, 0x05, 0x06, 0x07, 0x0F)

    def internal(self, a):
        if a < 0x20 and a not in self.EXTERNAL_REGS:
            return 'reg'
        if 0x80 <= a <= 0xFF and (self.ramcr & 0x40):
            return 'ram'
        return None

    # ------------------------------------------------------------------
    # Bus cycles. Every call is one E cycle.
    # ------------------------------------------------------------------
    def pins(self):
        return (int(self.irq1), self.p1_in, self.p2_in)

    def read(self, a):
        a &= 0xFFFF
        kind = self.internal(a)
        if kind == 'reg':
            v = self.reg_read(a)
        elif kind == 'ram':
            v = self.ram[a - 0x80]
        else:
            v = self.bus_read(a) & 0xFF
        self.trace.append((a, 'r', v, kind is None) + self.pins())
        self.tick()
        return v

    def write(self, a, v):
        a &= 0xFFFF
        v &= 0xFF
        kind = self.internal(a)
        self.trace.append((a, 'w', v, kind is None) + self.pins())
        if kind == 'reg':
            self.reg_write(a, v)
        elif kind == 'ram':
            self.ram[a - 0x80] = v
        else:
            self.bus_write(a, v)
        self.tick()

    def dummy(self):
        self.trace.append((FFFF, 'r', None, True) + self.pins())
        self.tick()

    # ------------------------------------------------------------------
    # On-chip peripherals, advanced once per E cycle (end of the cycle)
    # ------------------------------------------------------------------
    def tick(self):
        self.cycles += 1
        self.irq1_s = self.irq1
        # free running counter and output compare
        self.frc = (self.frc + 1) & 0xFFFF
        if self.frc == 0:
            self.tcsr |= 0x20
        if self.ocr_inhibit:
            self.ocr_inhibit -= 1
        elif self.frc == self.ocr:
            self.tcsr |= 0x40
        self.sci_tick()
        ok = self.maskable() is not None
        self.ok2 = ok and self.ok_last
        self.ok_last = ok
        if self.hook:
            self.hook()

    def sci_tick(self):
        """External clock on P22, 8 clocks per bit (RMCR CC = 11).

        Mirrors the RTL exactly: the clock and RX pins pass through a
        synchroniser, so a rising edge is seen two cycles after it happens.
        """
        s = self.sclk_s
        rise = s[1] and not s[2]
        rx = self.rx_s
        self.sclk_s = [(self.p2_in >> 2) & 1, s[0], s[1]]
        self.rx_s = (self.p2_in >> 3) & 1
        if (self.rmcr & 0x0C) != 0x0C or not rise:
            return
        if self.trcsr & 0x08:
            if not self.rx_act:
                if not rx:
                    self.rx_act, self.rx_ph, self.rx_bit = True, 0, 0
            else:
                ph = self.rx_ph
                self.rx_ph = (ph + 1) & 7
                if ph == 3:
                    if self.rx_bit == 0 and rx:
                        self.rx_act = False
                    elif 1 <= self.rx_bit <= 8:
                        self.rx_sh = (rx << 7) | (self.rx_sh >> 1)
                    elif self.rx_bit == 9:
                        self.rx_act = False
                        if not rx or self.trcsr & 0x80:
                            self.trcsr |= 0x40
                        else:
                            self.rdr = self.rx_sh
                            self.trcsr |= 0x80
                    self.rx_bit = (self.rx_bit + 1) & 0xF
        else:
            self.rx_act = False
        if self.trcsr & 0x02:
            if not self.tx_act:
                if not self.trcsr & 0x20:
                    self.tx_sh = 0x200 | (self.tdr << 1)
                    self.tx_act, self.tx_ph, self.tx_bit = True, 0, 0
                    self.trcsr |= 0x20
                    self.sci_tx.append((self.cycles, self.tdr))
            else:
                if self.tx_ph == 0:
                    self.tx_line = self.tx_sh & 1
                    self.tx_sh = 0x200 | (self.tx_sh >> 1)
                    if self.tx_bit == 10:
                        self.tx_act = False
                    self.tx_bit = (self.tx_bit + 1) & 0xF
                self.tx_ph = (self.tx_ph + 1) & 7
        else:
            self.tx_act = False
            self.tx_line = 1

    def pending(self):
        """Interrupt to take at this instruction boundary, or None.

        A maskable request is accepted only after it has been present and
        unmasked at the end of two consecutive E cycles. Hitachi's
        application notes: IRQ1 needs at least 2 machine cycles low, and
        "CLI; NOP; SEI" lets no interrupt in while "CLI; NOP; NOP; SEI"
        does (same with TAP).
        """
        if self.nmi_edge:
            return V_NMI
        if not self.ok2:
            return None
        return self.maskable()

    def maskable(self):
        """Highest-priority unmasked maskable request, or None."""
        if self.cc & I:
            return None
        if self.irq1_s:
            return V_IRQ1
        t = self.tcsr
        if t & 0x80 and t & 0x10:
            return V_ICF
        if t & 0x40 and t & 0x08:
            return V_OCF
        if t & 0x20 and t & 0x04:
            return V_TOF
        s = self.trcsr
        if (s & 0x10 and s & 0xC0) or (s & 0x04 and s & 0x20):
            return V_SCI
        return None

    # ------------------------------------------------------------------
    # Helpers
    # ------------------------------------------------------------------
    @property
    def d(self):
        return (self.a << 8) | self.b

    @d.setter
    def d(self, v):
        self.a = (v >> 8) & 0xFF
        self.b = v & 0xFF

    def fetch(self, addr):
        """Final cycle: fetch the next op code."""
        self.pc = addr & 0xFFFF
        self.op = self.read(self.pc)

    def setnz8(self, r):
        self.cc &= ~(N | Z)
        if r & 0x80:
            self.cc |= N
        if (r & 0xFF) == 0:
            self.cc |= Z

    def setnz16(self, r):
        self.cc &= ~(N | Z)
        if r & 0x8000:
            self.cc |= N
        if (r & 0xFFFF) == 0:
            self.cc |= Z

    def flag(self, bit, cond):
        if cond:
            self.cc |= bit
        else:
            self.cc &= ~bit

    def push(self, v):
        self.write(self.sp, v)
        self.sp = (self.sp - 1) & 0xFFFF

    def pull(self):
        self.sp = (self.sp + 1) & 0xFFFF
        return self.read(self.sp)

    def push_all(self, ret):
        self.push(ret & 0xFF)
        self.push(ret >> 8)
        self.push(self.x & 0xFF)
        self.push(self.x >> 8)
        self.push(self.a)
        self.push(self.b)
        self.push(self.cc)

    # ALU -----------------------------------------------------------------
    def add8(self, a, m, c=0):
        r = a + m + c
        self.flag(H, ((a & 0xF) + (m & 0xF) + c) & 0x10)
        self.flag(C, r & 0x100)
        self.flag(V, (~(a ^ m) & (a ^ r)) & 0x80)
        self.setnz8(r)
        return r & 0xFF

    def sub8(self, a, m, c=0):
        r = a - m - c
        self.flag(C, r & 0x100)
        self.flag(V, ((a ^ m) & (a ^ r)) & 0x80)
        self.setnz8(r)
        return r & 0xFF

    def add16(self, a, m):
        r = a + m
        self.flag(C, r & 0x10000)
        self.flag(V, (~(a ^ m) & (a ^ r)) & 0x8000)
        self.setnz16(r)
        return r & 0xFFFF

    def sub16(self, a, m):
        r = a - m
        self.flag(C, r & 0x10000)
        self.flag(V, ((a ^ m) & (a ^ r)) & 0x8000)
        self.setnz16(r)
        return r & 0xFFFF

    def logic8(self, r):
        self.setnz8(r)
        self.cc &= ~V
        return r & 0xFF

    def rmw(self, kind, m):
        """Single-operand read-modify-write ALU (NEG..CLR column)."""
        if kind == 'neg':
            r = self.sub8(0, m)
        elif kind == 'com':
            r = (~m) & 0xFF
            self.setnz8(r)
            self.cc = (self.cc & ~V) | C
        elif kind == 'lsr':
            self.flag(C, m & 1)
            r = m >> 1
            self.setnz8(r)
            self.flag(V, self.cc & C)          # N=0, so V = N^C = C
        elif kind == 'ror':
            r = (m >> 1) | (0x80 if self.cc & C else 0)
            self.flag(C, m & 1)
            self.setnz8(r)
            self.flag(V, bool(self.cc & N) != bool(self.cc & C))
        elif kind == 'asr':
            r = (m >> 1) | (m & 0x80)
            self.flag(C, m & 1)
            self.setnz8(r)
            self.flag(V, bool(self.cc & N) != bool(self.cc & C))
        elif kind == 'asl':
            r = (m << 1) & 0xFF
            self.flag(C, m & 0x80)
            self.setnz8(r)
            self.flag(V, bool(self.cc & N) != bool(self.cc & C))
        elif kind == 'rol':
            r = ((m << 1) | (1 if self.cc & C else 0)) & 0xFF
            self.flag(C, m & 0x80)
            self.setnz8(r)
            self.flag(V, bool(self.cc & N) != bool(self.cc & C))
        elif kind == 'dec':
            r = (m - 1) & 0xFF
            self.flag(V, m == 0x80)
            self.setnz8(r)
        elif kind == 'inc':
            r = (m + 1) & 0xFF
            self.flag(V, m == 0x7F)
            self.setnz8(r)
        elif kind == 'tst':
            r = m
            self.setnz8(r)
            self.cc &= ~(V | C)
        elif kind == 'clr':
            r = 0
            self.cc = (self.cc & ~(N | V | C)) | Z
        else:
            raise ValueError(kind)
        return r

    # ------------------------------------------------------------------
    # Interrupt entry
    # ------------------------------------------------------------------
    def interrupt(self, vec):
        # Fig. 2-7-1: the prefetched op code is discarded; PC is pushed
        # unchanged so the interrupted instruction runs on return.
        if self.waiting:
            self.waiting = False         # registers already stacked by WAI
        else:
            self.read(self.pc)
            self.dummy()
            self.push_all(self.pc)
        if vec == V_NMI:
            self.nmi_edge = False
        self.cc |= I
        hi = self.read(vec)
        lo = self.read(vec + 1)
        self.fetch((hi << 8) | lo)

    # ------------------------------------------------------------------
    # One instruction
    # ------------------------------------------------------------------
    def step(self):
        if self.sleeping or self.waiting:
            vec = self.pending()
            if vec is None:
                if self.sleeping and self.cc & I and (self.irq1_s or self._internal_req()):
                    # masked request ends sleep, execution continues
                    self.sleeping = False
                    self.dummy()
                    self.fetch(self.pc)
                    return
                self.dummy()
                return
            if self.sleeping:
                self.sleeping = False
                self.dummy()
            self.interrupt(vec)
            return
        vec = self.pending()
        if vec is not None:
            self.interrupt(vec)
            return
        self.execute(self.op)

    def _internal_req(self):
        t, s = self.tcsr, self.trcsr
        return bool((t & 0x80 and t & 0x10) or (t & 0x40 and t & 0x08) or
                    (t & 0x20 and t & 0x04) or
                    (s & 0x10 and s & 0xC0) or (s & 0x04 and s & 0x20))

    def trap(self):
        # Undefined op code: same sequence as an interrupt, vector $FFEE.
        self.read((self.pc + 1) & 0xFFFF)
        self.dummy()
        self.push_all(self.pc)
        self.cc |= I
        hi = self.read(V_TRAP)
        lo = self.read(V_TRAP + 1)
        self.fetch((hi << 8) | lo)

    # Effective-address phases (the cycles before the data cycle) --------
    def ea_dir(self):
        return self.read(self.pc + 1)

    def ea_ext(self):
        hi = self.read(self.pc + 1)
        lo = self.read(self.pc + 2)
        return (hi << 8) | lo

    def ea_idx(self, at=1):
        off = self.read(self.pc + at)
        self.dummy()
        return (self.x + off) & 0xFFFF

    def execute(self, op):
        pc = self.pc
        hi4, lo4 = op >> 4, op & 0x0F

        # ---- 0x00-0x1F: inherent -------------------------------------
        if op < 0x20:
            simple = {
                0x01: self._nop, 0x04: self._lsrd, 0x05: self._asld,
                0x06: self._tap, 0x07: self._tpa, 0x08: self._inx,
                0x09: self._dex, 0x0A: lambda: self._ccbit(V, 0),
                0x0B: lambda: self._ccbit(V, 1),
                0x0C: lambda: self._ccbit(C, 0),
                0x0D: lambda: self._ccbit(C, 1),
                0x0E: lambda: self._ccbit(I, 0),
                0x0F: lambda: self._ccbit(I, 1),
                0x10: self._sba, 0x11: self._cba, 0x16: self._tab,
                0x17: self._tba, 0x1B: self._aba,
            }
            if op in simple:
                simple[op]()
                self.fetch(pc + 1)
                return
            if op == 0x18:                          # XGDX
                self.read(pc + 1)
                self.dummy()
                self.d, self.x = self.x, self.d
                self.pc = pc + 1
                self.op = self.trace[-2][2]
                return
            if op == 0x19:                          # DAA
                self.read(pc + 1)
                self.dummy()
                self._daa()
                self.pc = pc + 1
                self.op = self.trace[-2][2]
                return
            if op == 0x1A:                          # SLP
                self.read(pc + 1)
                self.dummy()
                self.pc = pc + 1
                self.sleeping = True
                return
            self.trap()
            return

        # ---- 0x20-0x2F: relative branches ----------------------------
        if hi4 == 0x2:
            off = self.read(pc + 1)
            self.dummy()
            nxt = (pc + 2) & 0xFFFF
            if self._cond(lo4):
                nxt = (nxt + (off - 256 if off & 0x80 else off)) & 0xFFFF
            self.fetch(nxt)
            return

        # ---- 0x30-0x3F: stack / misc ---------------------------------
        if hi4 == 0x3:
            if op in (0x30, 0x31, 0x34, 0x35, 0x3A):
                if op == 0x30:
                    self.x = (self.sp + 1) & 0xFFFF
                elif op == 0x31:
                    self.sp = (self.sp + 1) & 0xFFFF
                elif op == 0x34:
                    self.sp = (self.sp - 1) & 0xFFFF
                elif op == 0x35:
                    self.sp = (self.x - 1) & 0xFFFF
                else:
                    self.x = (self.x + self.b) & 0xFFFF
                self.fetch(pc + 1)
                return
            if op in (0x32, 0x33):                  # PULA / PULB
                nxt = self.read(pc + 1)
                self.dummy()
                v = self.pull()
                if op == 0x32:
                    self.a = v
                else:
                    self.b = v
                self.pc, self.op = pc + 1, nxt
                return
            if op in (0x36, 0x37):                  # PSHA / PSHB
                self.read(pc + 1)
                self.dummy()
                self.push(self.a if op == 0x36 else self.b)
                self.fetch(pc + 1)
                return
            if op == 0x38:                          # PULX
                nxt = self.read(pc + 1)
                self.dummy()
                h = self.pull()
                l = self.pull()
                self.x = (h << 8) | l
                self.pc, self.op = pc + 1, nxt
                return
            if op == 0x39:                          # RTS
                self.read(pc + 1)
                self.dummy()
                h = self.pull()
                l = self.pull()
                self.fetch((h << 8) | l)
                return
            if op == 0x3B:                          # RTI
                self.read(pc + 1)
                self.dummy()
                self.cc = self.pull() | 0xC0
                self.b = self.pull()
                self.a = self.pull()
                xh = self.pull()
                xl = self.pull()
                self.x = (xh << 8) | xl
                h = self.pull()
                l = self.pull()
                self.fetch((h << 8) | l)
                return
            if op == 0x3C:                          # PSHX
                self.read(pc + 1)
                self.dummy()
                self.push(self.x & 0xFF)
                self.push(self.x >> 8)
                self.fetch(pc + 1)
                return
            if op == 0x3D:                          # MUL
                nxt = self.read(pc + 1)
                for _ in range(6):
                    self.dummy()
                self.d = self.a * self.b
                self.flag(C, self.b & 0x80)
                self.pc, self.op = pc + 1, nxt
                return
            if op == 0x3E:                          # WAI
                self.read(pc + 1)
                self.dummy()
                self.push_all(pc + 1)
                self.pc = pc + 1
                self.waiting = True
                return
            if op == 0x3F:                          # SWI
                self.read(pc + 1)
                self.dummy()
                self.push_all(pc + 1)
                self.cc |= I
                h = self.read(V_SWI)
                l = self.read(V_SWI + 1)
                self.fetch((h << 8) | l)
                return
            self.trap()
            return

        # ---- 0x40-0x5F: accumulator single-operand -------------------
        if hi4 in (0x4, 0x5):
            kind = RMW_KIND.get(lo4)
            if kind is None:
                self.trap()
                return
            if hi4 == 0x4:
                r = self.rmw(kind, self.a)
                if kind != 'tst':
                    self.a = r
            else:
                r = self.rmw(kind, self.b)
                if kind != 'tst':
                    self.b = r
            self.fetch(pc + 1)
            return

        # ---- 0x60-0x7F: memory single-operand, AIM/OIM/EIM/TIM, JMP ---
        if hi4 in (0x6, 0x7):
            idx = hi4 == 0x6
            if lo4 in (0x1, 0x2, 0x5, 0xB):        # AIM OIM EIM TIM
                imm = self.read(pc + 1)
                if idx:
                    ea = self.ea_idx(at=2)
                else:
                    ea = self.read(pc + 2)
                m = self.read(ea)
                if lo4 == 0xB:
                    self.logic8(m & imm)
                    self.fetch(pc + 3)
                    return
                r = {0x1: m & imm, 0x2: m | imm, 0x5: m ^ imm}[lo4]
                self.logic8(r)
                self.dummy()
                self.write(ea, r)
                self.fetch(pc + 3)
                return
            if lo4 == 0xE:                          # JMP
                ea = self.ea_idx() if idx else self.ea_ext()
                self.fetch(ea)
                return
            kind = RMW_KIND.get(lo4)
            if kind is None:
                self.trap()
                return
            ea = self.ea_idx() if idx else self.ea_ext()
            size = 2 if idx else 3
            m = self.read(ea)
            if kind == 'tst':
                self.rmw(kind, m)
            elif kind == 'clr':
                self.rmw(kind, m)
                self.write(ea, 0)
            else:
                r = self.rmw(kind, m)
                self.dummy()
                self.write(ea, r)
            self.fetch(pc + size)
            return

        # ---- 0x80-0xFF: two-operand groups ---------------------------
        accb = hi4 >= 0xC
        mode = hi4 & 0x3              # 0 imm, 1 dir, 2 idx, 3 ext
        size = {0: 2, 1: 2, 2: 2, 3: 3}[mode]

        # 16-bit operand ops and specials
        if lo4 in (0x3, 0xC, 0xE) or (lo4 == 0xD and accb):
            if mode == 0:
                if op == 0x8D or op == 0xCD:
                    pass
                if lo4 == 0xD and accb:             # $CD undefined
                    self.trap()
                    return
                h = self.read(pc + 1)
                l = self.read(pc + 2)
                m = (h << 8) | l
                size = 3
            else:
                if lo4 == 0xD:                      # STD dir/idx/ext
                    ea = self._ea(mode)
                    self.write(ea, self.a)
                    self.write(ea + 1, self.b)
                    self.setnz16(self.d)
                    self.cc &= ~V
                    self.fetch(pc + size)
                    return
                ea = self._ea(mode)
                h = self.read(ea)
                l = self.read(ea + 1)
                m = (h << 8) | l
            self._op16(op, lo4, accb, m)
            self.fetch(pc + size)
            return

        # stores
        if lo4 == 0x7:
            if mode == 0:
                self.trap()
                return
            ea = self._ea(mode)
            v = self.b if accb else self.a
            self.write(ea, v)
            self.logic8(v)
            self.fetch(pc + size)
            return
        if lo4 == 0xF:                              # STS / STX
            if mode == 0:
                self.trap()
                return
            v = self.x if accb else self.sp
            ea = self._ea(mode)
            self.write(ea, v >> 8)
            self.write(ea + 1, v & 0xFF)
            self.setnz16(v)
            self.cc &= ~V
            self.fetch(pc + size)
            return
        if lo4 == 0xD:                              # BSR / JSR
            if mode == 0:                           # BSR
                off = self.read(pc + 1)
                self.dummy()
                ret = (pc + 2) & 0xFFFF
                self.push(ret & 0xFF)
                self.push(ret >> 8)
                self.fetch(ret + (off - 256 if off & 0x80 else off))
                return
            if mode == 1:
                ea = self.read(pc + 1)
                self.dummy()
            elif mode == 2:
                ea = self.ea_idx()
            else:
                ea = self.ea_ext()
                self.dummy()
            ret = (pc + size) & 0xFFFF
            self.push(ret & 0xFF)
            self.push(ret >> 8)
            self.fetch(ea)
            return

        # 8-bit operand ops
        if mode == 0:
            m = self.read(pc + 1)
        else:
            m = self.read(self._ea(mode))
        r0 = self.b if accb else self.a
        if lo4 == 0x0:
            r = self.sub8(r0, m)
        elif lo4 == 0x1:
            self.sub8(r0, m)
            r = None
        elif lo4 == 0x2:
            r = self.sub8(r0, m, 1 if self.cc & C else 0)
        elif lo4 == 0x4:
            r = self.logic8(r0 & m)
        elif lo4 == 0x5:
            self.logic8(r0 & m)
            r = None
        elif lo4 == 0x6:
            r = self.logic8(m)
        elif lo4 == 0x8:
            r = self.logic8(r0 ^ m)
        elif lo4 == 0x9:
            r = self.add8(r0, m, 1 if self.cc & C else 0)
        elif lo4 == 0xA:
            r = self.logic8(r0 | m)
        elif lo4 == 0xB:
            r = self.add8(r0, m)
        else:
            raise AssertionError(hex(op))
        if r is not None:
            if accb:
                self.b = r
            else:
                self.a = r
        self.fetch(pc + size)

    def _ea(self, mode):
        if mode == 1:
            return self.ea_dir()
        if mode == 2:
            return self.ea_idx()
        return self.ea_ext()

    def _op16(self, op, lo4, accb, m):
        if lo4 == 0x3:
            if accb:
                self.d = self.add16(self.d, m)     # ADDD
            else:
                self.d = self.sub16(self.d, m)     # SUBD
        elif lo4 == 0xC:
            if accb:                                # LDD
                self.d = m
                self.setnz16(m)
                self.cc &= ~V
            else:                                   # CPX
                self.sub16(self.x, m)
        elif lo4 == 0xE:
            if accb:
                self.x = m
            else:
                self.sp = m
            self.setnz16(m)
            self.cc &= ~V

    # inherent helpers ------------------------------------------------
    def _nop(self):
        pass

    def _ccbit(self, bit, val):
        self.flag(bit, val)

    def _lsrd(self):
        d = self.d
        self.flag(C, d & 1)
        d >>= 1
        self.d = d
        self.setnz16(d)
        self.flag(V, self.cc & C)

    def _asld(self):
        d = self.d
        self.flag(C, d & 0x8000)
        d = (d << 1) & 0xFFFF
        self.d = d
        self.setnz16(d)
        self.flag(V, bool(self.cc & N) != bool(self.cc & C))

    def _tap(self):
        self.cc = self.a | 0xC0

    def _tpa(self):
        self.a = self.cc | 0xC0

    def _inx(self):
        self.x = (self.x + 1) & 0xFFFF
        self.flag(Z, self.x == 0)

    def _dex(self):
        self.x = (self.x - 1) & 0xFFFF
        self.flag(Z, self.x == 0)

    def _sba(self):
        self.a = self.sub8(self.a, self.b)

    def _cba(self):
        self.sub8(self.a, self.b)

    def _tab(self):
        self.b = self.logic8(self.a)

    def _tba(self):
        self.a = self.logic8(self.b)

    def _aba(self):
        self.a = self.add8(self.a, self.b)

    def _daa(self):
        a = self.a
        lo, hi = a & 0x0F, a >> 4
        corr = 0
        c = self.cc & C
        if (self.cc & H) or lo > 9:
            corr |= 0x06
        if c or hi > 9 or (hi > 8 and lo > 9):
            corr |= 0x60
        r = a + corr
        self.flag(C, c or (r & 0x100))
        self.a = r & 0xFF
        self.setnz8(self.a)
        # V is undefined on the 6800 family; MAME clears it
        self.cc &= ~V

    def _cond(self, c):
        cc = self.cc
        cf, vf, zf, nf = bool(cc & C), bool(cc & V), bool(cc & Z), bool(cc & N)
        return [
            True, False,                     # BRA BRN
            not (cf or zf), cf or zf,        # BHI BLS
            not cf, cf,                      # BCC BCS
            not zf, zf,                      # BNE BEQ
            not vf, vf,                      # BVC BVS
            not nf, nf,                      # BPL BMI
            nf == vf, nf != vf,              # BGE BLT
            not zf and nf == vf,             # BGT
            zf or nf != vf,                  # BLE
        ][c]


RMW_KIND = {0x0: 'neg', 0x3: 'com', 0x4: 'lsr', 0x6: 'ror', 0x7: 'asr',
            0x8: 'asl', 0x9: 'rol', 0xA: 'dec', 0xC: 'inc', 0xD: 'tst',
            0xF: 'clr'}
