// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_4053.sv - the 4053 analog switch between the main CPU's port 2 and
// the sub-CPU handshake (DX7 main board).
//
// Its three select inputs sit on /RES. During reset it ties P20/P21/P22 to
// 0/0/1, the HD6303's mode pins (mode 2 read at the end of reset). Once
// reset ends, it connects:
//   P20  <-> sub-CPU C2 (BUSY, a main CPU output, high = ready)
//   P21  <-  IC5 /Q (READY, low = byte waiting; the same net is /IRQ1)
//   P22  <-  the 250 kHz net (SCI clock for MIDI)
//
// p2_pin is what the main CPU's port 2 pins see; P23/P24 (MIDI) pass
// through. busy is what the sub-CPU's C2 sees: the main CPU's P20 pin.
// While P20 is still an input, and while the switch is on its reset side,
// C2 floats; we read 0 (busy), as sim/dx7_board.py does, so the sub-CPU
// sends nothing until the firmware has set P20 up.

module dx7_4053 (
	input  logic       reset,
	input  logic [4:0] p2_out,       // main CPU port 2 latch
	input  logic [4:0] p2_ddr,
	input  logic [1:0] midi_in,      // to P23/P24 when they are inputs
	input  logic       ready_n,
	input  logic       net250,
	output logic [4:0] p2_pin,       // into the main CPU port 2
	output logic       busy          // to sub-CPU C2
);
	wire p20 = p2_ddr[0] & p2_out[0];

	assign busy   = ~reset & p20;
	assign p2_pin = reset ? {midi_in, 3'b100}
	                      : {midi_in, net250, ready_n, p20};
endmodule
