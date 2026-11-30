// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_sub.sv - the DX7 sub-CPU side of the main board: IC13 (HD6805S1)
// running its real mask ROM, and the parts on its ports.
//
// Wiring from the schematic (docs/SUB_CPU.md, "Board wiring"):
//
//   B0-B2     select inputs of IC1/IC2 (40H138); B3 picks the decoder:
//             groups 0-7 = C# to G#, 8-12 = A, A#, B, C, low C,
//             13-15 = panel rows SA, SB, SC
//   B4 low    enables IC4 (40H240): break contacts / switches S1-S8
//   B5 low    enables IC3 (40H240): make contacts / switches S9-S16
//   B6        through an inverter (IC6) to A/D OE
//   B7        through an inverter (IC6) to A/D START and ALE
//   A0-A7     contact / switch / A/D data in; message bytes out to the
//             main CPU's P10-P17 while DDRA = $FF
//   C0        request: a falling edge sets IC5 (74LS74) through 470p on /PR
//   C1        IC5 Q, high while a byte waits for the main CPU's ACEPT
//   C2        BUSY, main P20 through the 4053 (high = main ready)
//   C3        A/D EOC
//   TIMER     the 250 kHz net (IC6 500 kHz oscillator / 2), also A/D CLK
//   /INT      3.3K pull-up, nothing else
//
// Contacts: a closed contact pulls its pulled-up line to the selected
// (low) decoder output through a diode, and the 40H240 inverts, so a
// closed contact reads 1 and an unconnected input reads 0. Port A bit k of
// keyboard group g is key code $20 + g + 12k (g 0-11, k 0-4); group 12 bit
// 0 is code 31, the lowest C. kbd_* index i = code - 31 = MIDI note - 36.
// Break contacts are closed at rest, make contacts close at the bottom of
// the key travel; the ROM times break-to-make with its timer (velocity).
//
// Panel: sw[n] is the switch the ROM reports as code $50 + n: rows 0-2 are
// groups 13-15 with B4 low (S1-S8), rows 3-5 the same groups with B5 low
// (S9-S16), bit = port A bit. 1 = pressed.
//
// A/D inputs: adc[c] is the 8-bit value on IN c; IN7 is grounded. As the
// firmware uses them: 0 data entry, 1 pitch bend, 2 mod wheel, 3 foot,
// 4 breath, 5 aftertouch, 6 battery.
//
// Port A has one driver at a time on the real board (the ROM enables one
// of OE, B4, B5); if code ever enabled two, we let OE win, then B4. With
// nothing enabled the lines float; we read $FF. data holds the last byte
// the sub-CPU drove with DDRA = $FF (bus capacitance), as the main CPU
// reads it after the request edge.
//
// Clocks: ce = one sub-CPU cycle (1 MHz, at least two idle clk between
// pulses, see hd6805.sv); net250 = level of the 250 kHz net, any phase.
// ROM: load through rom_* while reset is held, then hold reset 4+ clk.

module dx7_sub (
	input  logic        clk,
	input  logic        reset,       // /RES, shared with the main CPU
	input  logic        ce,
	input  logic        net250,

	input  logic        rom_we,
	input  logic [10:0] rom_a,
	input  logic [7:0]  rom_d,

	input  logic [60:0] kbd_brk,     // break contacts, 1 = closed
	input  logic [60:0] kbd_mk,      // make contacts, 1 = closed
	input  logic [47:0] sw,          // panel switches, 1 = pressed
	input  logic [7:0]  adc [7],     // A/D IN0-IN6

	output logic [7:0]  data,        // to main P10-P17
	output logic        ready_n,     // IC5 /Q: main /IRQ1, P21 via 4053
	input  logic        busy,        // main P20 via 4053, high = ready
	input  logic        acept        // main's $280C write strobe, 1 clk
);
	logic [7:0] pa_in, pa_out, pa_ddr, pb_out, pb_ddr;
	logic [3:0] pc_in, pc_out, pc_ddr;
	logic [7:0] pa_pin, pb_pin;
	logic [3:0] pc_pin;

	// Undriven port pins float high (the model does the same; the ports
	// used as outputs here are always driven after the reset code).
	assign pa_pin = (pa_out & pa_ddr) | ~pa_ddr;
	assign pb_pin = (pb_out & pb_ddr) | ~pb_ddr;
	assign pc_pin = (pc_out & pc_ddr) | ~pc_ddr;

	// IC6 inverters
	wire adc_oe    = ~pb_pin[6];
	wire adc_start = ~pb_pin[7];

	// A/D, IN7 grounded
	logic [7:0] adc_in [8];
	logic [7:0] adc_d;
	logic       adc_d_en, adc_eoc;
	logic       net250_q;

	always_comb begin
		for (int c = 0; c < 7; c++) adc_in[c] = adc[c];
		adc_in[7] = 8'h00;
	end

	always_ff @(posedge clk) net250_q <= net250;

	m58990 u_adc (
		.clk    (clk),
		.reset  (reset),
		.clk_en (net250 & ~net250_q),
		.in     (adc_in),
		.addr   (pb_pin[2:0]),
		.ale    (adc_start),
		.start  (adc_start),
		.oe     (adc_oe),
		.d      (adc_d),
		.d_en   (adc_d_en),
		.eoc    (adc_eoc)
	);

	// Keyboard / panel matrix behind IC1/IC2 and the IC3/IC4 buffers
	function automatic logic [7:0] group_bits(input logic [60:0] k,
	                                          input logic [3:0] g);
		logic [7:0] v = 8'h00;
		if (g == 4'd12)
			v[0] = k[0];
		else if (g < 4'd12)
			for (int o = 0; o < 5; o++) v[o] = k[1 + g + 12 * o];
		return v;
	endfunction

	wire [3:0] grp = pb_pin[3:0];

	always_comb begin
		if (adc_d_en)
			pa_in = adc_d;
		else if (!pb_pin[4])
			pa_in = grp >= 4'd13 ? sw[8 * (grp - 4'd13) +: 8]
			                     : group_bits(kbd_brk, grp);
		else if (!pb_pin[5])
			pa_in = grp >= 4'd13 ? sw[8 * (grp - 4'd10) +: 8]
			                     : group_bits(kbd_mk, grp);
		else
			pa_in = 8'hFF;
	end

	// IC5: request flip-flop. C0's falling edge sets it (RC pulse on /PR),
	// ACEPT clears it (/CL), /RES clocks D = 0 into it.
	logic ff, c0_q;

	always_ff @(posedge clk) begin
		if (reset) begin
			ff   <= 1'b0;
			c0_q <= 1'b1;
		end else begin
			c0_q <= pc_pin[0];
			if (c0_q & ~pc_pin[0])
				ff <= 1'b1;
			else if (acept)
				ff <= 1'b0;
		end
	end

	assign ready_n = ~ff;
	assign pc_in   = {adc_eoc, busy, ff, 1'b1};

	always_ff @(posedge clk) begin
		if (reset)
			data <= 8'hFF;
		else if (pa_ddr == 8'hFF)
			data <= pa_out;
	end

	hd6805 u_cpu (
		.clk       (clk),
		.reset     (reset),
		.ce        (ce),
		.rom_we    (rom_we),
		.rom_a     (rom_a),
		.rom_d     (rom_d),
		.opt_div   (3'd6),             // mask options: /64,
		.opt_ext   (1'b1),             // TIMER pin edges
		.pa_in     (pa_in),
		.pa_out    (pa_out),
		.pa_ddr    (pa_ddr),
		.pb_in     (8'hFF),
		.pb_out    (pb_out),
		.pb_ddr    (pb_ddr),
		.pc_in     (pc_in),
		.pc_out    (pc_out),
		.pc_ddr    (pc_ddr),
		.int_n     (1'b1),
		.tmr       (net250),
		.dbg_pc    (),
		.dbg_fetch ()
	);
endmodule
