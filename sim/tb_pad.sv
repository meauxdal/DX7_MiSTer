// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_pad.sv - joypad to editor: rtl/board/dx7_pad.sv with dx7_editor.sv
// running rtl/mem/editor.hex on a RAM image without firmware. The keys
// taken are compared with the expected list, and the Directory's cursor on
// the screen must have followed them. Run by sim/run_pad.sh.
`timescale 1ns/1ps
module tb_pad;
	localparam MS = 1000;              // a short "millisecond"
	logic clk = 0, reset = 1, vblank = 0;
	always #10 clk = ~clk;

	logic [1:0] div = 0;
	logic ce = 0;
	always_ff @(posedge clk) begin
		div <= div + 2'd1;
		ce  <= div == 2'd0;
	end
	// about 4 ms frames: 5000 E cycles of blanking in 50000
	always begin
		repeat (180000) @(posedge clk);
		vblank = 1;
		repeat (20000) @(posedge clk);
		vblank = 0;
	end

	logic [7:0] ram [8192];
	logic [12:0] a;
	logic [7:0] q, ch, at;
	always_ff @(posedge clk) q <= ram[a];

	logic [11:0] joy = 0;
	logic [10:0] key = 0, scr_a = 0;
	logic        key_en = 0, valid, take;
	logic [8:0]  code;
	logic [47:0] sw, sw_seen = 0;
	dx7_pad #(.MS(MS)) pad (.clk(clk), .reset(reset), .joy(joy),
		.valid(valid), .code(code), .take(take));
	dx7_editor ed (.clk(clk), .reset(reset), .ce(ce), .dx_a(a), .dx_q(q),
		.bank_error(1'b0), .cart_in(1'b0), .cart_a(), .cart_q(8'h00),
		.vblank(vblank), .rom_ok(1'b1), .led_l(8'hFF), .led_r(8'hFF),
		.key(key), .key_en(key_en), .sw_inj(sw),
		.pad_valid(valid), .pad_code(code), .pad_take(take),
		.scr_a(scr_a), .scr_ch(ch), .scr_at(at), .border(),
		.bmp_a(13'd0), .bmp_q());

	logic [8:0] got [$];
	always @(posedge clk) begin
		if (take) got.push_back(code);
		sw_seen <= sw_seen | sw;
	end

	int errors = 0;
	task automatic ms(int n); repeat (n * MS) @(posedge clk); endtask
	task automatic tap(logic [11:0] b);
		joy = b; ms(100); joy = 0; ms(1000);
	endtask
	task automatic expect_keys(string what, logic [8:0] want [$]);
		if (got != want) begin
			$display("ERROR %s: got %p, want %p", what, got, want);
			errors++;
		end
		got = {};
	endtask
	// Directory cursor: the only number in attribute 1B, or F8 when it is
	// on the voice that plays (voice 1 here)
	task automatic expect_cursor(string what, int voice);
		scr_a = (3 + voice % 16) * 40 + 1 + voice / 16 * 13;
		repeat (4) @(posedge clk);
		if (at != (voice == 0 ? 8'hF8 : 8'h1B)) begin
			$display("ERROR %s: voice %0d has attribute %h", what,
			         voice + 1, at);
			errors++;
		end
	endtask

	initial begin
		for (int i = 0; i < 8192; i++) ram[i] = i < 4096 ? 8'h41 : 8'h00;
		joy = 12'h004;                 // held through reset: no key
		repeat (40) @(posedge clk);
		reset = 0;
		ms(1000);
		joy = 0;
		ms(200);
		got = {};
		reset = 1; repeat (40) @(posedge clk); reset = 0;
		ms(1500);

		tap(12'h004); expect_keys("down", '{9'h172});
		expect_cursor("down", 1);
		tap(12'h001); expect_keys("right", '{9'h174});
		expect_cursor("right", 17);
		tap(12'h002); tap(12'h008);
		expect_keys("left up", '{9'h16B, 9'h175});
		expect_cursor("left up", 0);
		tap(12'h005);                  // diagonal: both, one at a time
		expect_keys("diagonal", '{9'h174, 9'h172});
		expect_cursor("diagonal", 17);

		joy = 12'h004; ms(400 + 2 * 110 + 50); joy = 0; ms(300);
		expect_keys("repeat", '{9'h172, 9'h172, 9'h172, 9'h172});
		expect_cursor("repeat", 21);
		joy = 12'hFC0; ms(900); joy = 0; ms(300);   // these do not repeat
		expect_keys("others", '{9'h092, 9'h006, 9'h17A, 9'h17D, 9'h00D,
		                        9'h005});
		reset = 1; repeat (40) @(posedge clk); reset = 0;
		ms(1500);

		// The keyboard keeps working beside the pad when it has the editor
		key_en = 1;
		@(posedge clk);
		joy = 12'h004;
		key = {~key[10], 2'b11, 8'h74};
		ms(300); joy = 0; ms(300);
		expect_keys("with keyboard", '{9'h172});
		expect_cursor("with keyboard", 17);
		key_en = 0;
		key = {~key[10], 2'b11, 8'h74};
		ms(300);
		expect_cursor("keyboard on panel", 17);

		if (sw_seen != 0) begin
			$display("ERROR: browsing pressed %h", sw_seen);
			errors++;
		end
		tap(12'h010); expect_keys("A", '{9'h091});
		if (sw_seen == 0) begin
			$display("ERROR: A pressed nothing");
			errors++;
		end
		tap(12'h020); expect_keys("B", '{9'h04E});
		$display("tb_pad: %s", errors ? "FAIL" : "PASS");
		$finish;
	end
endmodule
