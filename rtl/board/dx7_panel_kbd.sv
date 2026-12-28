// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_panel_kbd.sv - a PC keyboard (MiSTer ps2_key) as the DX7's front
// panel: the 32 member buttons, the 8 mode buttons, NO/YES and the data
// entry slider. Outputs feed dx7_sub.sv (sw[n] = switch code $50 + n).
//
//   1-8 / Q-I / A-K / Z-,   buttons 1-8 / 9-16 / 17-24 / 25-32 ($50-$6F)
//   F1-F8                   STORE, M.PROTECT INT, M.PROTECT CRT, OP SELECT,
//                           EDIT, MEMORY INT, MEMORY CRT, FUNCTION ($70-$77)
//   - / =                   NO -1 ($78) / YES +1 ($79), found by trying
//                           them in EDIT mode in sim/dx7_board.py
//   [ / ]                   move the data entry slider down / up while held
//
// The slider is the A/D channel 0 value; holding a key sweeps it end to
// end in about one second. While en is low (the keyboard drives the
// on-screen editor) keys are ignored and everything is released.

module dx7_panel_kbd #(
	parameter int CLK_HZ = 50_000_000
) (
	input  logic        clk,
	input  logic        reset,
	input  logic [10:0] ps2_key,
	input  logic        en,
	output logic [47:0] sw,
	input  logic        slider_wr,
	input  logic [7:0]  slider_data,
	output logic [7:0]  slider
);
	logic       toggle_q;
	logic [5:0] idx;             // switch index, 63 = none
	logic       sl_dn, sl_up;

	always_comb begin
		idx = 6'd63;
		if (!ps2_key[8]) begin
			case (ps2_key[7:0])
				8'h16: idx = 0;  8'h1E: idx = 1;  8'h26: idx = 2;  8'h25: idx = 3;
				8'h2E: idx = 4;  8'h36: idx = 5;  8'h3D: idx = 6;  8'h3E: idx = 7;
				8'h15: idx = 8;  8'h1D: idx = 9;  8'h24: idx = 10; 8'h2D: idx = 11;
				8'h2C: idx = 12; 8'h35: idx = 13; 8'h3C: idx = 14; 8'h43: idx = 15;
				8'h1C: idx = 16; 8'h1B: idx = 17; 8'h23: idx = 18; 8'h2B: idx = 19;
				8'h34: idx = 20; 8'h33: idx = 21; 8'h3B: idx = 22; 8'h42: idx = 23;
				8'h1A: idx = 24; 8'h22: idx = 25; 8'h21: idx = 26; 8'h2A: idx = 27;
				8'h32: idx = 28; 8'h31: idx = 29; 8'h3A: idx = 30; 8'h41: idx = 31;
				8'h05: idx = 32; 8'h06: idx = 33; 8'h04: idx = 34; 8'h0C: idx = 35;
				8'h03: idx = 36; 8'h0B: idx = 37; 8'h83: idx = 38; 8'h0A: idx = 39;
				8'h4E: idx = 40; 8'h55: idx = 41;
				default: ;
			endcase
		end
	end

	// slider: one step every CLK_HZ / 256 clk
	localparam int STEP = CLK_HZ / 256;
	logic [$clog2(STEP)-1:0] div;

	always_ff @(posedge clk) begin
		toggle_q <= ps2_key[10];
		if (reset || !en) begin
			sw     <= '0;
			sl_dn  <= 1'b0;
			sl_up  <= 1'b0;
			div    <= '0;
		end else begin
			if (toggle_q != ps2_key[10]) begin
				if (idx != 6'd63)
					sw[idx] <= ps2_key[9];
				if (!ps2_key[8] && ps2_key[7:0] == 8'h54) sl_dn <= ps2_key[9];
				if (!ps2_key[8] && ps2_key[7:0] == 8'h5B) sl_up <= ps2_key[9];
			end
			div <= div == STEP - 1 ? '0 : div + 1'b1;
		end
		if (reset) slider <= 8'h00;
		else if (slider_wr) slider <= slider_data;
		else if (en && div == 0) begin
			if (sl_up && !sl_dn && slider != 8'hFF) slider <= slider + 8'd1;
			if (sl_dn && !sl_up && slider != 8'h00) slider <= slider - 8'd1;
		end
	end
endmodule
