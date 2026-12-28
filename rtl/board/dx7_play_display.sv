// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
// Adapted from the original port's dx7_display. Share the editor raster
// and use its synchronous read-only RAM port while the editor is reset.
module dx7_play_display (
	input logic clk, ce,
	input logic [9:0] x, y,
	input logic [15:0] gate,
	input logic midi_act, rom_ok, bank_error, card,
	input logic signed [2:0] octave,
	output logic [12:0] addr,
	input logic [7:0] q,
	output logic [4:0] cur_prog,
	output logic need_int,
	output logic [23:0] rgb
);
	wire [5:0] col = x[9:4];
	wire [4:0] row = y[8:4];
	wire [2:0] px = x[3:1], py = y[3:1];

	// Read the v1.8 edit buffer and status bytes in horizontal blank.
	// Outside blank the port serves one name character per pixel.
	logic [4:0] algorithm;
	logic [2:0] feedback;
	logic [3:0] channel;
	logic [6:0] bend, wheel, foot, breath, pressure;
	logic sustain, editing, cartridge;
	assign need_int = editing || cartridge;
	logic [12:0] name_addr0;
	always_ff @(posedge clk) if (ce) begin
		addr <= name_addr0;
		case (x)
			640: addr <= 13'h109D;
			641: begin cur_prog <= q[4:0]; addr <= 13'h1086; end
			642: begin algorithm <= q[4:0]; addr <= 13'h1087; end
			643: begin feedback <= q[2:0]; addr <= 13'h1573; end
			644: begin channel <= q[3:0]; addr <= 13'h1F83; end
			645: begin sustain <= q[0]; addr <= 13'h10A1; end
			646: begin editing <= |q; addr <= 13'h10AF; end
			// v1.8 doubles incoming MIDI values before storing them.
			647: begin cartridge <= |q; addr <= 13'h132A; end
			648: begin bend <= q[7:1]; addr <= 13'h1337; end
			649: begin wheel <= q[7:1]; addr <= 13'h1339; end
			650: begin foot <= q[7:1]; addr <= 13'h133B; end
			651: begin breath <= q[7:1]; addr <= 13'h133D; end
			652: pressure <= q[7:1];
			default: ;
		endcase
	end

	// ------------------------------------------------------- text helpers
	function automatic logic [7:0] dig(input logic [3:0] d);
		return 8'h30 + {4'd0, d};
	endfunction

	function automatic logic [15:0] dec2(input logic [6:0] n);
		logic [3:0] t;
		t = (n >= 90) ? 9 : (n >= 80) ? 8 : (n >= 70) ? 7 : (n >= 60) ? 6 :
		    (n >= 50) ? 5 : (n >= 40) ? 4 : (n >= 30) ? 3 : (n >= 20) ? 2 :
		    (n >= 10) ? 1 : 0;
		return {dig(t), dig(4'(n - 7'(t) * 7'd10))};
	endfunction

	// 40-character row strings; col 0 is the leftmost character
	function automatic logic [7:0] sat(input logic [319:0] s, input logic [5:0] c);
		return s[8 * (39 - c) +: 8];
	endfunction

	localparam logic [319:0] ROW1  = "  DX7 FM SYNTHESIZER                    ";
	localparam logic [319:0] ROW3  = "  VOICE    :                            ";
	localparam logic [319:0] ROW4  = "  ALGORITHM    FEEDBACK    MIDI CH      ";
	localparam logic [319:0] ROW23 = "  VOICES                                ";
	localparam logic [319:0] ROW24 = "  PB     MW     FC     BC     AT        ";
	localparam logic [319:0] ROW25 = "  MIDI      SUSTAIN      OCTAVE         ";
	localparam logic [319:0] ROW28 = "  LEFT/RIGHT VOICE    UP/DOWN OCTAVE    ";
	localparam logic [319:0] ROW29 = "  F11 PANEL/EDITOR          ESC HELP    ";

	localparam logic [319:0] REJECTED = "  BANK REJECTED - VOICES UNCHANGED      ";
	localparam logic [319:0] READY = "  BANK  INTERNAL                        ";
	localparam logic [319:0] MISSING = "  CHECK BOOT0.ROM AND BOOT1.ROM         ";

	// ---------------------------------------------------------- stage P0
	logic [7:0] ch0;
	logic       name0, hi0, dim0, title0;
	logic [4:0] lv;          // bank-list voice for this cell
	logic [5:0] lc;          // column within the list entry
	logic [15:0] d_lv, d_prog, d_alg, d_ch;
	logic [6:0] controller;
	logic [23:0] digits;

	always_comb begin
		ch0    = 8'h20;
		name0  = 1'b0;
		hi0    = 1'b0;
		dim0   = 1'b0;
		title0 = 1'b0;
		lv     = 5'd0;
		lc     = 6'd0;
		name_addr0 = '0;
		d_prog   = dec2(7'(cur_prog) + 7'd1);
		d_alg    = dec2(7'(algorithm) + 7'd1);
		d_ch     = dec2(7'(channel) + 7'd1);
		d_lv     = 16'h2020;
		controller = col < 12 ? bend : col < 19 ? wheel : col < 26 ? foot :
		             col < 33 ? breath : pressure;
		digits = controller >= 100 ? {"1", dec2(controller - 7'd100)} :
		                             {"0", dec2(controller)};

		// Leave voice, gates and live controller readouts visible.
		if (card && ((row >= 6 && row <= 21) || row >= 28)) begin
			title0 = row == 6 || row == 8 || row == 15 || row == 19 || row == 29;
			case (row)
				5'd6: ch0 = sat("  PLAY   /   CONTROLS                   ", col);
				5'd8: ch0 = sat("  MUSICAL KEYBOARD                      ", col);
				5'd9: ch0 = sat("  Z S X D C V G B H N J M ,   LOWER     ", col);
				5'd10: ch0 = sat("  Q 2 W 3 E R 5 T 6 Y 7 U I   UPPER     ", col);
				5'd12: ch0 = sat("  COMMA AND Q SHARE MIDDLE C AT +0      ", col);
				5'd13: ch0 = sat("  UP / DOWN      SHIFT OCTAVE           ", col);
				5'd15: ch0 = sat("  INTERNAL VOICES                       ", col);
				5'd16: ch0 = sat("  LEFT / RIGHT   PREVIOUS / NEXT        ", col);
				5'd17: ch0 = sat("  CHANGING VOICE LOSES UNSAVED EDITS    ", col);
				5'd19: ch0 = sat("  MIDI CONTROLLERS                      ", col);
				5'd20: ch0 = sat("  PB PITCH BEND    MW MOD WHEEL         ", col);
				5'd21: ch0 = sat("  FC FOOT   BC BREATH   AT AFTERTOUCH   ", col);
				5'd28: ch0 = sat("  F11 PANEL / EDITOR                    ", col);
				5'd29: ch0 = sat("  ESC RETURN TO PLAY                    ", col);
				default: ;
			endcase
		end else
		// bank list: rows 6..21, entries at cols 2..14 and 21..33
		if (row >= 5'd6 && row <= 5'd21 && ((col >= 6'd2 && col < 6'd15) || (col >= 6'd21 && col < 6'd34))) begin
			lv = {col >= 6'd21, 4'(row - 5'd6)};
			lc = (col >= 6'd21) ? col - 6'd21 : col - 6'd2;
			hi0 = rom_ok && !cartridge && (lv == cur_prog);
			d_lv = dec2(7'(lv) + 7'd1);
			if (lc < 6'd2) ch0 = d_lv[8 * (1 - lc) +: 8];
			else if (lc >= 6'd3) begin
				name0 = 1'b1;
				name_addr0 = {1'b0, lv, 7'(7'd118 + 7'(lc - 6'd3))};
			end
		end else begin
			case (row)
				5'd1: begin ch0 = sat(ROW1, col); title0 = 1'b1; end
				5'd3: begin
					ch0 = sat(ROW3, col);
					if (col == 6'd9 || col == 6'd10) ch0 = d_prog[8 * (10 - col) +: 8];
					if (col >= 6'd13 && col < 6'd23) begin
						name0 = 1;
						name_addr0 = 13'h1091 + 13'(col) - 13'd13;
					end
				end
				5'd4: begin
					ch0 = sat(ROW4, col);
					if (col == 6'd12 || col == 6'd13) ch0 = d_alg[8 * (13 - col) +: 8];
					if (col == 6'd24) ch0 = dig({1'b0, feedback});
					if (col == 37 || col == 38) ch0 = d_ch[8 * (38 - col) +: 8];
				end
				5'd23: begin
					ch0 = sat(ROW23, col);
					if (col >= 6'd10 && col < 6'd26) begin
						ch0  = gate[4'(col - 6'd10)] ? 8'h23 : 8'h2E;
						dim0 = !gate[4'(col - 6'd10)];
					end
				end
				5'd24: begin
					case (col)
						5, 12, 19, 26, 33: ch0 = digits[23:16];
						6, 13, 20, 27, 34: ch0 = digits[15:8];
						7, 14, 21, 28, 35: ch0 = digits[7:0];
						default: ch0 = sat(ROW24, col);
					endcase
				end
				5'd25: begin
					ch0 = sat(ROW25, col);
					if (col == 6'd7)  ch0 = midi_act ? 8'h2A : 8'h2D;
					if (col == 6'd20) ch0 = sustain ? 8'h2A : 8'h2D;
					if (col == 6'd32) ch0 = (octave < 0) ? 8'h2D : 8'h2B;
					if (col == 6'd33) ch0 = dig((octave < 0) ? 4'(-octave) : 4'(octave));
				end
				5'd26: ch0 = sat(bank_error ? REJECTED : rom_ok ? READY : MISSING, col);
				5'd28: begin ch0 = sat(ROW28, col); dim0 = 1'b1; end
				5'd29: begin ch0 = sat(ROW29, col); dim0 = 1'b1; end
				default: ;
			endcase
		end
	end

	// ---------------------------------------------------------- stages P1-P3
	logic [7:0] ch1;
	logic       name1, hi1, dim1, title1;
	logic [2:0] px1, px2, py1;
	logic       hi2, dim2, title2;
	logic [5:0] font [2048];
	initial $readmemh("rtl/mem/ed_font.hex", font);
	logic [5:0] font_q;
	wire [7:0] code = name1 ? {1'b0,q[6:0]} : ch1;
	always_ff @(posedge clk) if (ce) font_q <= font[{code, py1}];

	always_ff @(posedge clk) begin
		if (ce) begin
			// P1
			ch1 <= ch0; name1 <= name0; hi1 <= hi0; dim1 <= dim0; title1 <= title0;
			px1 <= px; py1 <= py;
			// P2
			px2 <= px1; hi2 <= hi1; dim2 <= dim1; title2 <= title1;
			// P3: output
			begin : pixel
				logic on;
				on = px2 >= 1 && px2 <= 6 && font_q[3'd6 - px2];
				if (hi2)  rgb <= on ? 24'h101030 : 24'hF0B030;
				else if (on)   rgb <= title2 ? 24'hF0B030 : dim2 ? 24'h8090B0 : 24'hF0F0F0;
				else           rgb <= 24'h101030;
			end
		end
	end

endmodule
