// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// ppi8255.sv - Intel 8255 PPI, mode 0 only (what the DX7 firmware uses:
// control words $80-$9F). Port directions per the control word, bit
// set/reset on port C, and the reset state (all ports input, latches
// cleared, control $9B).
//
// Reads are combinational from a; writes take effect on clk when we is
// high. A port set as output reads back its latch; an input port reads
// its pins.

module ppi8255 (
	input  logic       clk,
	input  logic       reset,
	input  logic [1:0] a,
	input  logic       we,
	input  logic [7:0] d_in,
	output logic [7:0] d_out,

	input  logic [7:0] pa_in,
	output logic [7:0] pa_out,
	output logic       pa_oe,
	input  logic [7:0] pb_in,
	output logic [7:0] pb_out,
	output logic       pb_oe,
	input  logic [7:0] pc_in,
	output logic [7:0] pc_out,
	output logic [7:0] pc_oe
);
	logic [7:0] ctrl;

	assign pa_oe = ~ctrl[4];
	assign pb_oe = ~ctrl[1];
	assign pc_oe = {{4{~ctrl[3]}}, {4{~ctrl[0]}}};

	always_comb begin
		case (a)
			2'd0:    d_out = pa_oe ? pa_out : pa_in;
			2'd1:    d_out = pb_oe ? pb_out : pb_in;
			2'd2:    d_out = (pc_out & pc_oe) | (pc_in & ~pc_oe);
			default: d_out = 8'hFF;        // control port is write only
		endcase
	end

	always_ff @(posedge clk) begin
		if (reset) begin
			ctrl   <= 8'h9B;
			pa_out <= 8'h00;
			pb_out <= 8'h00;
			pc_out <= 8'h00;
		end else if (we) begin
			case (a)
				2'd0: pa_out <= d_in;
				2'd1: pb_out <= d_in;
				2'd2: pc_out <= d_in;
				2'd3:
					if (d_in[7]) begin       // mode set clears the latches
						ctrl   <= d_in;
						pa_out <= 8'h00;
						pb_out <= 8'h00;
						pc_out <= 8'h00;
					end else
						pc_out[d_in[3:1]] <= d_in[0];
			endcase
		end
	end
endmodule
