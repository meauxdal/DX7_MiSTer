// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
// Tracker layout from the original MiSTer port, now driving the 6805 matrix.
module dx7_play_keys (
	input logic clk, reset, en,
	input logic [10:0] ps2_key,
	input logic naming,
	output logic consume, shifted, sustain,
	output logic [24:0] pressed,
	output logic signed [2:0] octave,
	output logic [60:0] brk, mk
);
	logic [4:0] kb_id;
	always_comb begin
		case (ps2_key[7:0])
			8'h1A: kb_id = 5'd0;  8'h1B: kb_id = 5'd1;  8'h22: kb_id = 5'd2;  8'h23: kb_id = 5'd3;
			8'h21: kb_id = 5'd4;  8'h2A: kb_id = 5'd5;  8'h34: kb_id = 5'd6;  8'h32: kb_id = 5'd7;
			8'h33: kb_id = 5'd8;  8'h31: kb_id = 5'd9;  8'h3B: kb_id = 5'd10; 8'h3A: kb_id = 5'd11;
			8'h41: kb_id = 5'd12;
			8'h15: kb_id = 5'd13; 8'h1E: kb_id = 5'd14; 8'h1D: kb_id = 5'd15; 8'h26: kb_id = 5'd16;
			8'h24: kb_id = 5'd17; 8'h2D: kb_id = 5'd18; 8'h2E: kb_id = 5'd19; 8'h2C: kb_id = 5'd20;
			8'h36: kb_id = 5'd21; 8'h35: kb_id = 5'd22; 8'h3D: kb_id = 5'd23; 8'h3C: kb_id = 5'd24;
			8'h43: kb_id = 5'd25;
			default: kb_id = 5'd31;
		endcase
		if (ps2_key[8]) kb_id = 31;
	end

	// Keep each physical key in the octave where it was pressed. Comma
	// and Q share a pitch, as do notes in overlapping octave ranges.
	logic [25:0] held [4];
	logic [60:0] down;
	always_comb begin
		down = '0;
		for (int i = 0; i < 4; i++) begin
			down[12*i +: 13] |= held[i][12:0];
			down[12*i+12 +: 13] |= held[i][25:13];
		end
	end
	assign brk = ~down;
	logic [60:0] travel;
	logic [16:0] tick;
	// Open break first, then close make after 2-4 ms of key travel.
	always_ff @(posedge clk) begin
		if (reset || !en) begin
			tick <= 0;
			travel <= 0;
			mk <= 0;
		end else if (tick == 99999) begin
			tick <= 0;
			travel <= down;
			mk <= travel & down;
		end else begin
			tick <= tick + 1'b1;
			mk <= mk & down;
		end
	end

	// Remember physical makes even through Name and Panel. A typematic
	// repeat must never change a key's role, octave or Shift ownership.
	logic toggle;
	logic [1:0] shift;
	logic [25:0] physical;
	logic [2:0] controls;
	logic [3:0] other;
	wire [7:0] code = ps2_key[7:0];
	wire make = ps2_key[9];
	wire note = kb_id < 26;
	wire op_note = kb_id == 14 || kb_id == 16 || kb_id == 19 || kb_id == 21;
	wire [1:0] ctl = code == 'h29 ? 0 : code == 'h54 ? 1 : 2;
	wire [1:0] extra = code == 'h16 ? 0 : code == 'h25 ? 1 : code == 'h0B ? 2 : 3;
	assign shifted = |shift;
	wire [25:0] keys = held[0] | held[1] | held[2] | held[3];
	assign pressed = {keys[25:14], |keys[13:12], keys[11:0]};
	always_comb begin
		consume = 0;
		if (!ps2_key[8] && !naming) begin
			if (note) consume = !op_note || !shifted || physical[kb_id];
			else case (code)
				'h16, 'h25: consume = !shifted || other[extra];
				'h0B, 'h83: consume = other[extra];
				'h12, 'h59, 'h29, 'h54, 'h5B: consume = 1;
				default: ;
			endcase
		end
	end

	always_ff @(posedge clk) begin
		toggle <= ps2_key[10];
		if (reset) begin
			physical <= 0;
			controls <= 0;
			other <= 0;
			shift <= 0;
			octave <= 0;
		end
		if (reset || !en || naming) begin
			for (int i = 0; i < 4; i++) held[i] <= 0;
			sustain <= 0;
		end
		if (!reset && toggle != ps2_key[10] && !ps2_key[8]) begin
			if (note) begin
				physical[kb_id] <= make;
				if (!make) begin
					for (int i = 0; i < 4; i++) held[i][kb_id] <= 0;
				end else if (en && !naming && !physical[kb_id] && !(op_note && shifted))
					held[octave[1:0] + 2'd1][kb_id] <= 1;
			end else case (code)
				'h12, 'h59: shift[code == 'h59] <= make;
				'h16, 'h25, 'h0B, 'h83: other[extra] <= make;
				'h29, 'h54, 'h5B: begin
					controls[ctl] <= make;
					if (en && !naming && !controls[ctl] && make) case (ctl)
						0: sustain <= 1;
						1: if (octave > -1) octave <= octave - 3'sd1;
						2: if (octave < 2) octave <= octave + 3'sd1;
						default: ;
					endcase
					if (!make && ctl == 0) sustain <= 0;
				end
				default: ;
			endcase
		end
	end
endmodule
