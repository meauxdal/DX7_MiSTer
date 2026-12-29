// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
// Performance strip and reference piano. The three pixel stages match
// dx7_video, including the doubled logical scanlines in 15 kHz mode.
module dx7_play_display (
	input logic clk, ce, voices, piano, midi_act, sustain,
	input logic [9:0] x, y,
	input logic [15:0] gate,
	input logic [24:0] pressed,
	input logic [6:0] velocity,
	input logic signed [2:0] octave,
	input logic ram_we,
	input logic [12:0] ram_a,
	input logic [7:0] ram_d,
	output logic overlay,
	output logic [23:0] rgb
);
	// Observe both firmware and restore writes without stealing the
	// Editor's read port. v1.8 stores controller values doubled.
	logic [4:0] algorithm;
	logic [2:0] feedback;
	logic [6:0] bend, wheel, foot, breath, pressure;
	always_ff @(posedge clk) if (ram_we) case (ram_a)
		13'h1086: algorithm <= ram_d[4:0];
		13'h1087: feedback <= ram_d[2:0];
		13'h132A: bend <= ram_d[7:1];
		13'h1337: wheel <= ram_d[7:1];
		13'h1339: foot <= ram_d[7:1];
		13'h133B: breath <= ram_d[7:1];
		13'h133D: pressure <= ram_d[7:1];
		default: ;
	endcase

	localparam [23:0] BLACK=0, WHITE=24'hFFFFFF, GREEN=24'h00BF92,
		AMBER=24'hF6B938, NAVY=24'h101030, DIM=24'h42466B, CYAN=24'h42EBF5;
	wire [7:0] u = 8'((x - 10'd80) >> 1);
	wire [7:0] v = 8'((y - 10'd32) >> 1);
	wire grid = x >= 80 && x < 560 && y >= 32 && y < 448;
	wire [5:0] col = 6'(u / 6);
	wire [7:0] alg = {3'd0,algorithm} + 8'd1;
	wire [7:0] vel = {1'b0,velocity};
	wire [7:0] oct = octave < 0 ? "1" : "0" + {5'd0,octave};
	wire [15:0] octave_text = {octave < 0 ? 8'h2D : 8'h2B, oct};
	wire [23:0] vel_text = velocity == 0 ? "---" :
		{8'd48 + vel/8'd100,8'd48 + vel/8'd10%8'd10,8'd48 + vel%8'd10};
	logic [319:0] line_text;
	logic [7:0] ch, dy;
	logic [2:0] px;
	logic [23:0] fg, bg;
	logic show;
	wire [7:0] gate_x = u - 48;
	wire [7:0] meter_x = u >= 132 ? u - 174 : u - 48;
	wire [6:0] level = v < 182 ? (u >= 132 ? foot : wheel) : (u >= 132 ? pressure : breath);
	wire [7:0] bend_x = 8'((bend * 3)/4);
	wire [7:0] key_x = u - 8;
	wire [3:0] white = 4'(key_x / 15);
	wire [3:0] offset = 4'(key_x % 15);
	wire [3:0] boundary = white + (offset >= 10 ? 4'd1 : 4'd0);
	localparam [119:0] WHITES = "ZXCVBNM,WERTYUI"; // shared C is drawn separately
	localparam [127:0] BLACKS = " SD GHJ 23 567  ";
	function automatic [4:0] pitch(input logic [3:0] n);
		case (n)
			0: return 0; 1: return 2; 2: return 4; 3: return 5;
			4: return 7; 5: return 9; 6: return 11; 7: return 12;
			8: return 14; 9: return 16; 10: return 17; 11: return 19;
			12: return 21; 13: return 23; default: return 24;
		endcase
	endfunction
	wire [7:0] black_label = BLACKS[(15-boundary)*8 +: 8];
	wire black_key = (offset < 4 || offset >= 10) && black_label != " " && v < 190;

	always_comb begin
		show = 0;
		fg = WHITE;
		bg = BLACK;
		line_text = '0;
		px = 3'(u % 6);
		dy = 255;
		ch = 0;
		if (grid && voices && v >= 152) begin
			show = 1;
			if (v < 163) begin
				dy = v - 154;
				line_text = {" Algorithm ",8'd48+alg/8'd10,8'd48+alg%8'd10,
				             "  Feedback ",8'(48+feedback),"     Octave ",octave_text," "};
				if (col < 11 || (col >= 15 && col < 23) || (col >= 30 && col < 37)) fg = GREEN;
			end else begin
				bg = NAVY;
				if (v < 175) begin
					dy = v - 166;
					line_text = {" Voices               Vel ",vel_text,"   Sustain "};
					if (col >= 26) fg = col < 30 || sustain ? AMBER : DIM;
					if (gate_x < 80 && gate_x % 5 != 4 && dy >= 1 && dy <= 5)
						bg = gate[4'(gate_x/5)] ? AMBER : DIM;
				end else if (v < 196) begin
					dy = v < 185 ? v - 176 : v - 186;
					line_text = v < 185 ? " Mod                  Foot              " :
					                         " Breath               Touch             ";
					if (meter_x < 60 && meter_x % 6 != 5 && dy >= 1 && dy <= 5)
						bg = meter_x * 128 < level * 60 ? CYAN : DIM;
				end else begin
					dy = v - 197;
					line_text = " Bend                    [Esc] Controls ";
					if (col >= 25) fg = GREEN;
					if (gate_x < 95 && dy >= 2 && dy <= 4)
						bg = ((gate_x < 47) != (gate_x < bend_x)) ? CYAN : DIM;
					if (gate_x == 47 && dy < 7) bg = WHITE;
				end
			end
			ch = line_text[(39-col)*8 +: 8];
		end else if (grid && voices && u >= 164 && u < 170 && v >= 17 && v < 22) begin
			show = 1;
			bg = midi_act ? 24'h5EDC78 : DIM;
		end else if (grid && piano && v >= 157) begin
			show = 1;
			if (v < 170) begin
				dy = v - 160;
				line_text = {" [ / ] Octave ",octave_text,"         Space Sustain  "};
				fg = col == 14 || col == 15 ? WHITE : (col >= 24 && sustain ? AMBER : GREEN);
				ch = line_text[(39-col)*8 +: 8];
			end else if (key_x < 225 && v >= 171 && v < 204) begin
				if (black_key) begin
					bg = pressed[pitch(boundary)-1] ? AMBER : BLACK;
					fg = bg == AMBER ? BLACK : WHITE;
					dy = v - 179;
					px = 3'(offset >= 10 ? offset - 4'd12 : offset + 4'd3);
					if (offset >= 12 || offset < 3) ch = black_label;
				end else if (offset < 14) begin
					bg = pressed[pitch(white)] ? AMBER : WHITE;
					fg = BLACK;
					dy = v - 193;
					if (white == 7) begin
						px = 3'(offset >= 7 ? offset - 4'd7 : offset - 4'd1);
						if (offset >= 1 && offset < 13) ch = offset < 7 ? "," : "Q";
					end else begin
						px = 3'(offset - 4);
						if (offset >= 4 && offset < 10) ch = WHITES[(14-white)*8 +: 8];
					end
				end
			end
		end
	end

	logic [5:0] font [2048];
	initial $readmemh("rtl/mem/ed_font.hex", font);
	logic [10:0] font_a;
	logic [5:0] glyph, glyph2;
	logic [2:0] px1, px2;
	logic [23:0] fg1, fg2, bg1, bg2;
	logic show1, show2;
	always_ff @(posedge clk) glyph <= font[font_a];
	always_ff @(posedge clk) if (ce) begin
		font_a <= {ch,dy[2:0]};
		{show1,px1,fg1,bg1} <= {show,px,dy < 8 && ch != 0 && px < 6 ? fg : bg,bg};
		{show2,px2,fg2,bg2} <= {show1,px1,fg1,bg1};
		glyph2 <= glyph;
		overlay <= show2;
		rgb <= glyph2[5-px2] ? fg2 : bg2;
	end
endmodule
