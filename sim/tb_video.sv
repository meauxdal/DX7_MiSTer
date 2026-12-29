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
		dx_q <= dx_a[12:7] == 6'h3F ? dxram[13'd6144 + {6'd0,dx_a[6:0]}]
		      : dxram[dx_a < 6144 ? dx_a : 0];
	end

	wire [9:0] px, py;
	wire voices, piano, overlay;
	wire [23:0] rgb;
	wire [23:0] pixel = overlay ? rgb : {r,g,b};
	logic active;
	logic [10:0] key = 0;
	wire consume, shifted, space, naming;
	wire [24:0] pressed;
	wire [60:0] mk, brk;
	wire signed [2:0] octave;
	dx7_play_keys keys (
		.clk(clk), .reset(reset), .en(key_en), .naming(naming), .ps2_key(key),
		.consume(consume), .shifted(shifted), .pressed(pressed), .sustain(space),
		.mk(mk), .brk(brk), .octave(octave)
	);
	task automatic event_key(input logic [9:0] event_code);
		@(negedge clk);
		key = {~key[10],event_code};
		@(negedge clk);
	endtask
	task automatic navigate(input logic [7:0] code);
		event_key({2'b10,code});
		event_key({2'b00,code});
		repeat (2) @(negedge vs);
		if (!mk[24] || !mk[28] || !space) $fatal(1, "Chord dropped at %h",code);
	endtask
	task automatic check_keys();
		repeat (3) @(negedge vs);
		event_key('h241); // comma + Q
		event_key('h215);
		event_key('h224); // E
		event_key('h229);
		event_key('h041);
		navigate('h06); // Store
		navigate('h76);
		navigate('h0C); // Recall
		navigate('h76);
		navigate('h05); // Edit
		navigate('h04); // scaling
		navigate('h0C); // graphs
		navigate('h76);
		if (!piano) $fatal(1, "Edit card missing");
		navigate('h76);
		navigate('h0D); // Function
		navigate('h0B); // wheel
		navigate('h0D); // Edit
		event_key('h21E); // 2 then Shift
		event_key('h212);
		event_key('h21E); // repeat
		if (brk[25] || ed.kev_v) $fatal(1, "Shift after note");
		event_key('h01E);
		event_key('h21E); // Shift then 2
		event_key('h012);
		event_key('h21E);
		if (!brk[25] || !ed.kev[10]) $fatal(1, "Lost Shift or repeated note");
		event_key('h01E);
		event_key('h015);
		if (!brk[24]) $fatal(1, "Shared C stuck");
		event_key('h203);
		event_key('h003);
		repeat (2) @(negedge vs);
		if (!naming || |mk || space) $fatal(1, "Name did not release keys");
		event_key('h224);
		if (|pressed) $fatal(1, "Name played a note");
		event_key('h276);
		event_key('h076);
		repeat (36) @(negedge vs);
		if (naming || |pressed || space) $fatal(1, "Name exit");
		$display("PASS: Editor chords, comma/Q, modal keys, Shift order and Name");
	endtask
	// Feed sample v1.8 writes into the same taps as the core.
	logic [12:0] meter_addr;
	logic [7:0] meter_data;
	task automatic meter(input logic [12:0] a, input logic [7:0] d);
		@(negedge clk);
		meter_addr = a;
		meter_data = d;
	endtask
	dx7_play_display monitor (
		.clk(clk), .ce(ce_pix), .x(px), .y(py), .gate(active ? 16'h8113 : 16'd0),
		.voices(voices), .piano(piano), .midi_act(active), .octave(3'sd0),
		.pressed(active ? 25'h101011 : 25'd0), .sustain(active), .velocity(active ? 7'd104 : 7'd0),
		.ram_we(reset), .ram_a(meter_addr), .ram_d(meter_data), .overlay(overlay), .rgb(rgb)
	);

	dx7_editor ed (
		.clk(clk), .reset(reset), .ce(ce_ed),
		.dx_a(dx_a), .dx_q(dx_q),
		.bank_error(1'b0), .cart_in(1'b0), .cart_a(), .cart_q(8'h00),
		.vblank(vblank), .rom_ok(rom_ok),
		.led_l(led_l), .led_r(led_r),
		.voices(voices), .piano(piano), .bank_present(!$test$plusargs("empty")),
		.consume(consume), .shifted(shifted), .naming(naming), .bank_loaded(1'b0), .key(key), .key_en(key_en), .sw_inj(),
		.pad_valid(pad_valid), .pad_code(pad_code), .pad_take(pad_take),
		.scr_a(scr_a), .scr_ch(scr_ch), .scr_at(scr_at), .border(border),
		.bmp_a(bmp_a), .bmp_q(bmp_q)
	);

	dx7_video dut (
		.piano(piano),
		.clk(clk), .x(px), .y(py), .tv15k(tv15k), .ce_pix(ce_pix), .hs(hs), .vs(vs), .de(de),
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
		active = $test$plusargs("active");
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
		dxram[13'h109D] = 8'd4;
		dxram[13'h10AF] = 8'd0;
		dxram[13'h1573] = 8'd0;
		if ($value$plusargs("ram=%s", fram)) $readmemh(fram, dxram);

		if ($test$plusargs("edit")) dxram['h10A1] = 1;
		if ($test$plusargs("func")) dxram['h10A1] = 2;
		l1 = "INT 5 E.PIANO 1 ";
		l2 = "MEMORY SELECT  \000";
		for (int i = 0; i < 80; i++) dd[i] = 8'h20;
		for (int i = 0; i < 16; i++) begin
			dd[i] = l1[i];
			dd[40 + i] = l2[i];
		end
		// CGRAM char 0: a checkerboard
		for (int i = 0; i < 64; i++) cg[i] = i[0] ? 5'h0A : 5'h15;

		meter('h1086, 21);
		meter('h1087, 7);
		meter('h132A, active ? 170 : 128);
		meter('h1337, active ? 176 : 0);
		meter('h1339, active ? 86 : 0);
		meter('h133B, active ? 48 : 0);
		meter('h133D, active ? 134 : 0);
		repeat (40) @(posedge clk);
		reset = 0;
		if ($test$plusargs("keys")) begin
			check_keys();
			$finish;
		end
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
				$fwrite(fd, "%c%c%c", pixel[23:16], pixel[15:8], pixel[7:0]);
				x++;
				if (x == 640) begin x = 0; lines++; end
			end
		end
		$fclose(fd);
		$display("tb_video: wrote %s", fn);
		$finish;
	end
endmodule
