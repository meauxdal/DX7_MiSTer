// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_video.sv - the on-screen editor's display (docs/UI_EDITOR_PLAN.md): a
// 40 x 26 grid of character cells from dx7_editor.sv, with the DX7's
// 16 x 2 LCD (HD44780 DDRAM, A00 font + CGRAM, cursor and blink) drawn
// live into cells 12-27 of rows 0 and 1.
//
// Page: 640 x 480. Timing as the old status screen: 480p at clk/2 (800 x
// 525), or with tv15k 240p at clk/4 (795 x 262), which draws page row 2n
// on line n.
//
// Cells are 12 x 16 page pixels: a 6 x 8 glyph (rtl/mem/ed_font.hex) at
// 2x, so 240p loses nothing. The grid is 480 x 416 at (80, 32): in 240p,
// 208 of 240 lines and 75% of the width, inside a CRT's overscan. Around
// it is the border colour. Attribute byte = fg << 4 | bg, MSX palette.
// Each cell also shows 6 x 8 pixels of the editor's graphics memory in its
// foreground colour, on top of the glyph (cells 0-1023 only).
//
// Cells 7-10 of rows 0 and 1 show the DX7's two 7-segment LED digits,
// covering the editor's text there. They are lit straight from the LED
// latches, so any segment pattern shows as the firmware sent it.
//
// The pixel pipeline is three ce deep: coordinates -> screen/DDRAM read ->
// glyph row read -> pixel; syncs and blanking are delayed to match.

module dx7_video (
	input  logic        clk,              // 50 MHz
	input  logic        tv15k, piano,
	output logic        ce_pix,
	output wire [9:0]   x, y,
	output logic        hs, vs, de,
	output logic [7:0]  r, g, b,
	output logic        vblank,           // below the visible page

	// the editor's screen (data the clk after the address)
	output logic [10:0] scr_a,
	input  logic [7:0]  scr_ch,
	input  logic [7:0]  scr_at,
	input  logic [3:0]  border,
	output logic [12:0] bmp_a,
	input  logic [5:0]  bmp_q,

	// the LCD
	output logic [6:0]  dd_a,
	input  logic [7:0]  dd_q,
	output logic [5:0]  cg_a,
	input  logic [4:0]  cg_q,
	input  logic        lcd_on,
	input  logic        lcd_cursor,
	input  logic        lcd_blink,
	input  logic [6:0]  lcd_cursor_idx,

	// the LED digits, active low, bit 0 = a ... bit 6 = g
	input  logic [7:0]  led_l,
	input  logic [7:0]  led_r
);
	// ---------------------------------------------------------------- timing
	logic [1:0] cdiv = '0;
	logic       ce = 1'b0;
	logic [9:0] hc = '0, vc = '0;
	logic [5:0] frame = '0;

	wire [9:0] h_last = tv15k ? 10'd794 : 10'd799;
	wire [9:0] v_last = tv15k ? 10'd261 : 10'd524;

	always_ff @(posedge clk) begin
		cdiv <= cdiv + 2'd1;
		ce   <= tv15k ? (cdiv == 2'd3) : cdiv[0];
		if (ce) begin
			if (hc == h_last) begin
				hc <= '0;
				if (vc == v_last) begin
					vc    <= '0;
					frame <= frame + 6'd1;
				end else
					vc <= vc + 10'd1;
			end else
				hc <= hc + 10'd1;
		end
	end
	assign ce_pix = ce;

	assign y = tv15k ? {vc[8:0], 1'b0} : vc;
	assign x = hc;
	wire vis = (x < 10'd640) && (y < 10'd480);
	assign vblank = tv15k ? vc >= 10'd240 : vc >= 10'd480;

	// ------------------------------------------------------- stage 1: where
	localparam [9:0] GX = 10'd80, GY = 10'd32;     // grid origin
	localparam [5:0] LCD_C0 = 6'd12;               // LCD in cells 12-27

	// The reference card gives its two sections extra leading.
	wire [9:0] gx = x - GX;
	wire [9:0] gy = piano && y >= 80 && y < 88 ? 10'd144 : y - GY - (!piano || y < 80 ? 10'd0 :
	                           y < 184 ? 10'd8 : 10'd4);
	wire in_grid  = x >= GX && gx < 10'd480 && y >= GY && y < 10'd448;
	wire [5:0] col = 6'(gx / 10'd12);              // 0-39
	wire [2:0] gpx = 3'((gx % 10'd12) >> 1);       // glyph column 0-5
	wire [4:0] row = gy[8:4];                      // 0-25
	wire [2:0] gpy = gy[3:1];                      // glyph row 0-7
	wire in_lcd   = in_grid && row < 5'd2 && col >= LCD_C0 &&
	                col < LCD_C0 + 6'd16;

	// ------------------------------------------------------- LED digits
	// Each digit is 17 x 27 with 3-pixel bars and a 1-pixel diagonal gap at
	// every joint, after the proportions of keshikan's DSEG7 Classic Bold.
	// The height is odd so g has a centre line; LY is even so that 240p,
	// which shows the even lines, stays symmetrical too.
	localparam [5:0] LED_C0 = 6'd7;
	localparam [9:0] LX0 = GX + 12 * LED_C0 + 2, LX1 = LX0 + 22, LY = GY + 2;
	localparam [2:0] SEG_NONE = 3'd7;

	// segment (0 = a ... 6 = g) at a pixel of the digit, or SEG_NONE
	function automatic logic [2:0] led_seg(input logic [4:0] dx, dy);
		logic       left, top;
		logic [4:0] ex, ey, d;       // distance to side, top/bottom, centre
		left = dx < 5'd8;
		top  = dy < 5'd13;
		ex   = left ? dx : 5'd16 - dx;
		ey   = top ? dy : 5'd26 - dy;
		d    = 5'd13 - ey;
		if (ey < 5'd3 && ex > ey)
			led_seg = top ? 3'd0 : 3'd3;
		else if (d < 5'd2 && ex > d)
			led_seg = 3'd6;
		else if (ex < 5'd3 && ey > ex && d > ex)
			led_seg = left ? (top ? 3'd5 : 3'd4) : (top ? 3'd1 : 3'd2);
		else
			led_seg = SEG_NONE;
	endfunction

	wire in_led   = in_grid && row < 5'd2 && col >= LED_C0 && col < LED_C0 + 6'd4;
	wire led_dig  = x >= LX1;                      // 0 left, 1 right
	wire [9:0] lx = x - (led_dig ? LX1 : LX0), ly = y - LY;
	wire led_box  = lx < 10'd17 && ly < 10'd27;

	wire vs_on_15 = ((vc > 10'd243) || (vc == 10'd243 && hc >= 10'd659)) &&
	                ((vc < 10'd246) || (vc == 10'd246 && hc < 10'd659));

	logic       s1_vis, s1_hs, s1_vs, s1_grid, s1_lcd, s1_led, s1_dig;
	logic [2:0] s1_seg;
	logic [2:0] s1_px, s1_py;

	always_ff @(posedge clk) if (ce) begin
		s1_vis  <= vis;
		// sync positions as the old status screen (tested on CRT and HDMI)
		s1_hs   <= tv15k ? (hc >= 10'd659 && hc < 10'd718)
		                 : (hc >= 10'd656 && hc < 10'd752);
		s1_vs   <= tv15k ? vs_on_15 : (vc >= 10'd490 && vc < 10'd492);
		s1_grid <= in_grid;
		s1_lcd  <= in_lcd;
		s1_led  <= in_led;
		s1_dig  <= led_dig;
		s1_seg  <= led_box ? led_seg(lx[4:0], ly[4:0]) : SEG_NONE;
		s1_px   <= gpx;
		s1_py   <= gpy;
		scr_a   <= 11'({row, 5'd0}) + 11'({row, 3'd0}) + 11'(col);
		dd_a    <= (row[0] ? 7'd40 : 7'd0) + 7'(col - LCD_C0);
	end

	// -------------------------------------------- stage 2: character code
	// scr_ch/scr_at/dd_q are read on the clk after stage 1, so ready here.
	logic       s2_vis, s2_hs, s2_vs, s2_grid, s2_lcd, s2_cg, s2_atcur;
	logic       s2_curs;
	logic       s2_led, s2_seg, s2_lit;            // LED area, segment, lit
	logic [2:0] s2_px;
	logic [7:0] s2_at;
	logic [5:0] s2_bmp;
	logic [10:0] font_a;

	assign bmp_a = {scr_a[9:0], s1_py};

	wire [7:0] led = s1_dig ? led_r : led_l;
	wire [7:0] code = s1_lcd ? dd_q : scr_ch;

	always_ff @(posedge clk) if (ce) begin
		{s2_vis, s2_hs, s2_vs, s2_grid, s2_lcd} <=
			{s1_vis, s1_hs, s1_vs, s1_grid, s1_lcd};
		s2_px    <= s1_px;
		s2_led   <= s1_led;
		s2_seg   <= s1_seg != SEG_NONE;
		s2_lit   <= !led[s1_seg];
		s2_at    <= scr_at;
		s2_bmp   <= scr_a[10] ? 6'd0 : bmp_q;
		s2_cg    <= s1_lcd && dd_q[7:4] == 4'h0;
		s2_atcur <= dd_a == lcd_cursor_idx;
		s2_curs  <= s1_py == 3'd7;
		font_a   <= {code, s1_py};
		cg_a     <= {dd_q[2:0], s1_py};
	end

	// ------------------------------------------------------- glyph ROM
	// Read on the clk after stage 2's ce, so ready at the next ce.
	logic [5:0] font [2048];
	initial $readmemh("rtl/mem/ed_font.hex", font);

	logic [5:0] font_q;
	always_ff @(posedge clk) font_q <= font[font_a];

	// ------------------------------------------------------- pixel out
	// MSX (TMS9918) palette
	function automatic logic [23:0] msx(input logic [3:0] c);
		case (c)
			4'h0, 4'h1: msx = 24'h000000;   // transparent, black
			4'h2: msx = 24'h00BF92;         // membrane green
			4'h3: msx = 24'hF6B938;         // amber
			4'h4: msx = 24'h5455ED;         // dark blue
			4'h5: msx = 24'h7D76FC;         // light blue
			4'h6: msx = 24'hD4524D;         // dark red
			4'h7: msx = 24'h42EBF5;         // cyan
			4'h8: msx = 24'hFC5554;         // medium red
			4'h9: msx = 24'hFF7978;         // light red
			4'hA: msx = 24'hD4C154;         // dark yellow
			4'hB: msx = 24'hE6CE80;         // light yellow
			4'hC: msx = 24'h21B03B;         // dark green
			4'hD: msx = 24'hC95BBA;         // magenta
			4'hE: msx = 24'hCCCCCC;         // grey
			default: msx = 24'hFFFFFF;      // white
		endcase
	endfunction

	wire [5:0] glyph = s2_cg ? {cg_q, 1'b0} : font_q;
	wire blink_ph = frame[4];                    // ~0.27 s per phase
	wire lcd_dot  = s2_px < 3'd5 && (
	                    (glyph[3'd5 - s2_px] && !s2_curs)
	                 || (lcd_cursor && s2_atcur && s2_curs)
	                 || (lcd_blink && s2_atcur && blink_ph));

	always_ff @(posedge clk) if (ce) begin
		hs <= ~s2_hs;
		vs <= ~s2_vs;
		de <= s2_vis;
		if (!s2_vis)
			{r, g, b} <= 24'h000000;
		else if (s2_lcd)
			{r, g, b} <= lcd_on && lcd_dot ? 24'h1F2A16 : 24'h8FA463;
		else if (s2_led)
			{r, g, b} <= !s2_seg ? 24'h000000 : s2_lit ? 24'hFF281E : 24'h300806;
		else if (s2_grid)
			{r, g, b} <= msx(glyph[3'd5 - s2_px] || s2_bmp[3'd5 - s2_px] ? s2_at[7:4] : s2_at[3:0]);
		else
			{r, g, b} <= msx(border);
	end
endmodule
