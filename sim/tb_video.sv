// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_video.sv - the on-screen editor: rtl/board/dx7_editor.sv running
// rtl/mem/editor.hex against a DX7 RAM image (a voice bank in internal
// memory, current voice 5), plus rtl/board/dx7_video.sv with fixed LCD
// contents (incl. a CGRAM character and the cursor) and LED digits " 5".
// After a few frames, one frame is written as a PPM (sim/ppm2png.py turns
// it into a PNG). sim/run_video.sh runs it. +ram= replaces the RAM image
// with one saved by sim/editor_board.py (6 KB DX7 RAM, then the firmware
// CPU's 128 bytes of on-chip RAM), e.g. in edit mode for the Edit page.
//
// vsim ... +bank=<.syx> +out=sim/out/video.ppm [+tv15k=1] [+nofw=1]
//          [+ram=<hex>] [+leds=<left,right latch bytes, hex, active low>] [+panel]

`timescale 1ns/1ps

module tb_video;
	logic clk = 0;
	always #10 clk = ~clk;

	logic       tv15k = 0, rom_ok = 1, reset = 1, key_en = 1;
	logic       ce_pix, hs, vs, de, vblank;
	logic [7:0] r, g, b;
	logic [6:0] dd_a;
	logic [7:0] dd_q;
	logic [5:0] cg_a;
	logic [4:0] cg_q;
	logic [12:0] dx_a;
	logic [7:0]  dx_q;
	logic [10:0] scr_a;
	logic [7:0]  scr_ch, scr_at;
	logic [3:0]  border;
	logic [12:0] bmp_a;
	logic [5:0]  bmp_q;
	logic        pad_valid = 0, pad_take;
	logic [8:0]  pad_code = 0;
	logic [7:0]  led_l = 8'hFF, led_r = ~8'h6D;   // dark, "5"

	// editor CPU E cycle: every 4 clk, as in DX7.sv
	logic [1:0] ed_div = 0;
	logic       ce_ed = 0;
	always_ff @(posedge clk) begin
		ed_div <= ed_div + 2'd1;
		ce_ed  <= ed_div == 2'd0;
	end

	logic [7:0] dd [80];
	logic [4:0] cg [64];
	logic [7:0] dxram [6144 + 128];
	always_ff @(posedge clk) begin
		dd_q <= dd[dd_a < 80 ? dd_a : 0];
		cg_q <= cg[cg_a];
		dx_q <= dx_a[12:7] == 6'h3F ? dxram[6144 + dx_a[6:0]]
		      : dxram[dx_a < 6144 ? dx_a : 0];
	end

	dx7_editor ed (
		.clk(clk), .reset(reset), .ce(ce_ed),
		.dx_a(dx_a), .dx_q(dx_q),
		.bank_error(1'b0), .cart_in(1'b0), .cart_a(), .cart_q(8'h00),
		.vblank(vblank), .rom_ok(rom_ok),
		.led_l(led_l), .led_r(led_r),
		.key(11'd0), .key_en(key_en), .sw_inj(),
		.pad_valid(pad_valid), .pad_code(pad_code), .pad_take(pad_take),
		.scr_a(scr_a), .scr_ch(scr_ch), .scr_at(scr_at), .border(border),
		.bmp_a(bmp_a), .bmp_q(bmp_q)
	);

	dx7_video dut (
		.clk(clk), .tv15k(tv15k), .ce_pix(ce_pix), .hs(hs), .vs(vs), .de(de),
		.r(r), .g(g), .b(b), .vblank(vblank),
		.scr_a(scr_a), .scr_ch(scr_ch), .scr_at(scr_at), .border(border),
		.bmp_a(bmp_a), .bmp_q(bmp_q),
		.dd_a(dd_a), .dd_q(dd_q), .cg_a(cg_a), .cg_q(cg_q),
		.lcd_on(1'b1), .lcd_cursor(1'b1), .lcd_blink(1'b0),
		.lcd_cursor_idx(7'd47),
		.led_l(led_l), .led_r(led_r)
	);

	initial begin
		string l1, l2, fn, fbank, fram;
		logic [15:0] leds;
		int fd, n, x, y, lines, t15, nofw, frames;
		logic [7:0] syx [4104];
		key_en = !$test$plusargs("panel");
		if (!$value$plusargs("out=%s", fn)) fn = "sim/out/video.ppm";
		if (!$value$plusargs("bank=%s", fbank)) fbank = "rom/DX7-ROM1A.syx";
		if ($value$plusargs("tv15k=%d", t15)) tv15k = t15 != 0;
		if ($value$plusargs("nofw=%d", nofw)) rom_ok = nofw == 0;
		if ($value$plusargs("leds=%h", leds)) {led_l, led_r} = leds;

		// DX7 RAM: the bank (bulk dump payload = packed internal memory)
		// at $1000, current voice 5 (index 4), internal, MIDI channel 1
		for (int i = 0; i < 6144 + 128; i++) dxram[i] = 8'h00;
		fd = $fopen(fbank, "rb");
		n = $fread(syx, fd);
		$fclose(fd);
		if (n < 4102) begin $display("bank: %0d bytes", n); $finish; end
		for (int i = 0; i < 4096; i++) dxram[i] = syx[6 + i];
		dxram[16'h209D - 16'h1000] = 8'd4;
		dxram[16'h20AF - 16'h1000] = 8'd0;
		dxram[16'h2573 - 16'h1000] = 8'd0;
		if ($value$plusargs("ram=%s", fram)) $readmemh(fram, dxram);

		l1 = "INT 5 E.PIANO 1 ";
		l2 = "MEMORY SELECT  \000";
		for (int i = 0; i < 80; i++) dd[i] = 8'h20;
		for (int i = 0; i < 16; i++) begin
			dd[i] = l1[i];
			dd[40 + i] = l2[i];
		end
		// CGRAM char 0: a checkerboard
		for (int i = 0; i < 64; i++) cg[i] = (i % 2) ? 5'h0A : 5'h15;

		repeat (40) @(posedge clk);
		reset = 0;
		// one key press if +key=hhh (hex, bit 8 = E0 code) asks for it
		if ($value$plusargs("key=%h", pad_code)) begin
			@(negedge vs);
			pad_valid = 1;
			@(posedge clk);
			while (!pad_take) @(posedge clk);
			#1 pad_valid = 0;
		end
		// let the editor draw two frames (or +frames), then record the
		// next
		if (!$value$plusargs("frames=%d", frames)) frames = 3;
		repeat (frames) begin @(negedge vs); @(posedge vs); end
		fd = $fopen(fn, "wb");
		$fwrite(fd, "P6\n640 %0d\n255\n", tv15k ? 240 : 480);
		lines = 0;
		x = 0;
		while (lines < (tv15k ? 240 : 480)) begin
			@(posedge clk);
			if (ce_pix && de) begin
				$fwrite(fd, "%c%c%c", r, g, b);
				x++;
				if (x == 640) begin x = 0; lines++; end
			end
		end
		$fclose(fd);
		$display("tb_video: wrote %s", fn);
		$finish;
	end
endmodule
