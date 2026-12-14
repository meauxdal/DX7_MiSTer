// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
// Tracker layout from the original MiSTer port, now driving the 6805 matrix.
module dx7_play_keys (
	input logic clk, reset, en,
	input logic [10:0] ps2_key,
	input logic [4:0] program_no,
	input logic need_int,
	output logic signed [2:0] octave,
	output logic [60:0] brk, mk,
	output logic [47:0] sw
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

	// Each switch press and release lasts 40 ms. Return to internal
	// memory first if the panel was left in Edit or Function.
	typedef enum logic [2:0] {IDLE, INT_KEY, GAP, NUMBER, RELEASE_KEY} phase_t;
	phase_t phase;
	logic [20:0] timer;
	logic [4:0] target;
	logic toggle;
	always_comb begin
		sw = 0;
		if (phase == INT_KEY) sw[37] = 1;
		if (phase == NUMBER) sw[{1'b0,target}] = 1;
	end

	always_ff @(posedge clk) begin
		toggle <= ps2_key[10];
		if (reset || !en) begin
			for (int i = 0; i < 4; i++) held[i] <= 0;
			octave <= 0;
			phase <= IDLE;
			timer <= 0;
		end else begin
			if (phase != IDLE) begin
				if (timer == 1999999) begin
					timer <= 0;
					case (phase)
						INT_KEY: phase <= GAP;
						GAP: phase <= NUMBER;
						NUMBER: phase <= RELEASE_KEY;
						default: phase <= IDLE;
					endcase
				end else timer <= timer + 1'b1;
			end
			if (toggle != ps2_key[10]) begin
				if (kb_id < 26) begin
					if (!ps2_key[9]) begin
						for (int i = 0; i < 4; i++) held[i][kb_id] <= 0;
					end else if (!(held[0][kb_id] || held[1][kb_id] ||
					               held[2][kb_id] || held[3][kb_id]))
						held[octave[1:0] + 2'd1][kb_id] <= 1;
				end else if (ps2_key[9] && ps2_key[8]) begin
					case (ps2_key[7:0])
						8'h75: if (octave < 2) octave <= octave + 3'sd1;
						8'h72: if (octave > -1) octave <= octave - 3'sd1;
						8'h6B, 8'h74: if (phase == IDLE) begin
							target <= ps2_key[7:0] == 8'h74 ? program_no + 5'd1 : program_no - 5'd1;
							phase <= need_int ? INT_KEY : NUMBER;
						end
						default: ;
					endcase
				end
			end
		end
	end
endmodule
