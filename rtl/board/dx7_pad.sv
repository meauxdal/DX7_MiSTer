// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_pad.sv - a MiSTer joypad for the on-screen editor. Each button press
// becomes one key press for dx7_editor.sv. The d-pad and +1 / -1 repeat
// while held, no faster than the editor can press the DX7's buttons.
//
// joy follows CONF_STR's J1 line: 0-3 right, left, down, up, then
//   4 A       load the voice (Directory) or +1     $91, editor.asm decides
//   5 B       -1                                   - key
//   6 X       next view of the page                $92, editor.asm decides
//   7 Y       LFO / Pitch EG                       F2
//   8 L       -10                                  Page Down
//   9 R       +10                                  Page Up
//   10 Select Function                             Tab
//   11 Start  Directory / Edit                     F1
//
// valid stays up until the editor answers with take; code may change
// before that and belongs to the clock with take.

module dx7_pad #(
	parameter MS = 50000                     // clk per millisecond
) (
	input  logic        clk,
	input  logic        reset,
	input  logic [11:0] joy,
	output logic        valid,
	output logic [8:0]  code,                // bit 8 = E0 code, PS/2 set 2
	input  logic        take
);
	localparam [11:0] REPEAT = 12'h03F;
	localparam DELAY = 400, RATE = 110;      // ms

	logic [11:0] joy_q = '0, pend = '0;
	logic [$clog2(MS)-1:0] div = '0;
	logic [8:0]  wait_ms = '0;
	logic [3:0]  n;

	always_comb begin
		n = 4'd0;
		for (int i = 11; i >= 0; i--) if (pend[i]) n = 4'(i);
		case (n)
			4'd0:    code = 9'h174;
			4'd1:    code = 9'h16B;
			4'd2:    code = 9'h172;
			4'd3:    code = 9'h175;
			4'd4:    code = 9'h091;
			4'd5:    code = 9'h04E;
			4'd6:    code = 9'h092;
			4'd7:    code = 9'h006;
			4'd8:    code = 9'h17A;
			4'd9:    code = 9'h17D;
			4'd10:   code = 9'h00D;
			default: code = 9'h005;
		endcase
	end
	assign valid = |pend;

	wire        tick   = div == MS - 1;
	wire        change = (joy & REPEAT) != (joy_q & REPEAT);
	wire        again  = tick && wait_ms == 9'd1 && !change;
	wire [11:0] taken  = take && valid ? 12'd1 << n : 12'd0;

	always_ff @(posedge clk) begin
		joy_q <= joy;                        // a button held through reset
		div   <= tick || change ? '0 : div + 1'd1;      // does not count
		if (change)                wait_ms <= 9'(DELAY);
		else if (again)            wait_ms <= 9'(RATE);
		else if (tick && wait_ms != 0) wait_ms <= wait_ms - 1'd1;
		if (reset) pend <= '0;
		else       pend <= (pend & ~taken) | (joy & ~joy_q) |
		                   (again ? joy & REPEAT : 12'd0);
	end
endmodule
