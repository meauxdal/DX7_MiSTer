// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// m58990.sv - Mitsubishi M58990P-1 8-bit A/D converter (DX7 IC11).
//
// 8-channel multiplexer, successive approximation register, tri-state
// output latch. Behaviour per the data sheet (refs/_img/adc_*.png) as far
// as the DX7 sub-CPU can see it:
//
//   ALE rising     latches the channel address
//   START high     holds the SAR in reset (a running conversion stops)
//   START falling  starts a conversion; EOC drops EOC_DLY clocks later
//                  (1-8 on the chip, we take 4) and rises again when the
//                  result is latched, 64 compare clocks + EOC_DLY + 1
//                  latch clock after START fell
//   OE high        drives the output latch onto the data pins; the latch
//                  keeps the previous result while a conversion runs
//
// The inputs are already digital here: the result is the selected input
// sampled at the end of the conversion, the moment the last SAR bit would
// be decided. On the DX7 START and ALE are tied together (both sub-CPU B7
// through an inverter) and CLK is the 250 kHz net.
//
// All control pins are sampled on clk; clk_en marks a rising edge of the
// converter's own CLK.

module m58990 #(
	parameter int EOC_DLY = 4
) (
	input  logic       clk,
	input  logic       reset,
	input  logic       clk_en,        // rising edge of the A/D CLK

	input  logic [7:0] in [8],        // IN0-IN7, 8-bit values
	input  logic [2:0] addr,          // channel address A, B, C
	input  logic       ale,
	input  logic       start,
	input  logic       oe,

	output logic [7:0] d,             // output latch
	output logic       d_en,          // = OE: latch is on the pins
	output logic       eoc
);
	localparam int DONE = 64 + EOC_DLY + 1;

	logic [2:0] ch;
	logic       ale_q, start_q, busy;
	logic [6:0] n;                    // CLK edges since START fell

	assign d_en = oe;

	always_ff @(posedge clk) begin
		if (reset) begin
			ch      <= 3'd0;
			d       <= 8'h00;
			eoc     <= 1'b1;
			busy    <= 1'b0;
			n       <= 7'd0;
			ale_q   <= 1'b0;
			start_q <= 1'b0;
		end else begin
			ale_q   <= ale;
			start_q <= start;
			if (ale & ~ale_q)
				ch <= addr;
			if (start) begin
				busy <= 1'b0;
			end else if (start_q) begin
				busy <= 1'b1;             // START fell: conversion runs
				n    <= 7'd0;
			end else if (busy && clk_en) begin
				n <= n + 7'd1;
				if (n + 7'd1 == EOC_DLY)
					eoc <= 1'b0;
				if (n + 7'd1 == DONE) begin
					d    <= in[ch];
					eoc  <= 1'b1;
					busy <= 1'b0;
				end
			end
		end
	end
endmodule
