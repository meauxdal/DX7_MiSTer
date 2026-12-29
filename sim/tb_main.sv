// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_main.sv - the DX7 main board (rtl/board/dx7_main.sv) running the real
// firmware and sub-CPU ROM, with a voice bank in RAM, as in
// sim/main_board_ref.py: boot, print the LCD and LEDs, tap member button 5
// twice (the firmware ignores the first press after boot), print them
// again. Time runs in E cycles; one E cycle is 4 clk here
// (ce_e on clk 0, ce_sub on clk 2 when the 1 MHz sub-CPU is due: 8 sub
// cycles per 9.4265 E cycles, as in dx7_board.py). The 250 kHz net
// toggles at 500 kHz in E-cycle steps, as P22 in dx7_board.py.
//
// vsim ... +fw=<16 KB> +sub=<2 KB> +bank=<.syx> [+tap= +gap= +hold= +end=]

`timescale 1ns/1ps

module tb_main;
	logic clk = 0, reset = 1, ce_e = 0, ce_sub = 0, net250 = 0;
	always #5 clk = ~clk;

	logic        rom_we = 0, rom_sel = 0;
	logic [13:0] rom_a = 0;
	logic [7:0]  rom_d = 0;
	logic [47:0] sw = '0;
	logic [7:0]  adc [7];
	logic        midi_out;
	logic [7:0]  led_l, led_r;
	logic [15:0] pc;

	dx7_main u (
		.clk(clk), .reset(reset), .sub_ok(1'b1),
		.ce_e(ce_e), .ce_sub(ce_sub), .net250(net250),
		.rom_we(rom_we), .rom_sel(rom_sel), .rom_a(rom_a), .rom_d(rom_d),
		.ld_we(1'b0), .ld_a(13'd0), .ld_d(8'd0),
		.ram_we(), .ram_changed(), .ram_wa(), .ram_wd(),
		.cart_in(1'b0), .cart_prot(1'b1), .cart_a(), .cart_we(), .cart_d(),
		.cart_q(8'h00),
		.kbd_brk({61{1'b1}}), .kbd_mk(61'd0), .sw(sw), .adc(adc),
		.protect(2'b0), .pedal_n(2'b11), .midi_in(1'b1), .midi_out(midi_out),
		.lcd_dd_a(7'd0), .lcd_dd_q(), .lcd_cg_a(6'd0), .lcd_cg_q(),
		.lcd_on(), .lcd_cursor(), .lcd_blink(), .lcd_cursor_idx(),
		.led_r(led_r), .led_l(led_l),
		.ed_a(13'd0), .ed_q(),
		.egs_we(), .ops_we(), .snd_a(), .snd_d(), .volume(),
		.dbg_pc(pc)
	);

	logic [7:0] fw [16384];
	logic [7:0] subrom [2048];
	logic [7:0] syx [4104];
	longint k, tap, gap, hold, endk, subn, sclk;
	int fd, n;

	task automatic show();
		string l1, l2;
		byte c;
		l1 = ""; l2 = "";
		for (int i = 0; i < 16; i++) begin
			c = u.u_lcd.ddram[i];
			l1 = {l1, (c >= 32 && c < 127) ? string'(c) : "."};
			c = u.u_lcd.ddram[40 + i];
			l2 = {l2, (c >= 32 && c < 127) ? string'(c) : "."};
		end
		$display("LCD1 |%s|", l1);
		$display("LCD2 |%s|", l2);
		l1 = $sformatf("%02h %02h", led_l, led_r);
		$display("LED %s", l1.toupper());
	endtask

	initial begin
		string f_fw, f_sub, f_bank;
		if (!$value$plusargs("fw=%s", f_fw)) f_fw = "rom/DX7-V1-8/DX7-V1-8.OBJ";
		if (!$value$plusargs("sub=%s", f_sub)) f_sub = "rom/dx7/hd6805s1p-a33.ic13";
		if (!$value$plusargs("bank=%s", f_bank))
			f_bank = "rom/DX7-ROM1A.syx";
		// E cycles, as main_board_ref.py (E = 1178312.5 Hz)
		if (!$value$plusargs("tap=%d", tap)) tap = 64'd1885300;
		if (!$value$plusargs("hold=%d", hold)) hold = 64'd176746;
		if (!$value$plusargs("gap=%d", gap)) gap = 64'd353493;
		if (!$value$plusargs("end=%d", endk)) endk = 64'd2827950;
		for (int c = 0; c < 7; c++) adc[c] = 8'h00;
		adc[1] = 8'h80;
		adc[6] = 8'hA0;

		fd = $fopen(f_fw, "rb");  n = $fread(fw, fd);  $fclose(fd);
		if (n != 16384) begin $display("firmware: %0d bytes", n); $finish; end
		fd = $fopen(f_sub, "rb"); n = $fread(subrom, fd); $fclose(fd);
		if (n != 2048) begin $display("sub ROM: %0d bytes", n); $finish; end
		fd = $fopen(f_bank, "rb"); n = $fread(syx, fd); $fclose(fd);

		for (int i = 0; i < 16384 + 2048; i++) begin
			rom_sel <= i >= 16384;
			rom_a   <= i >= 16384 ? 14'(i - 16384) : 14'(i);
			rom_d   <= i >= 16384 ? subrom[i - 16384] : fw[i];
			rom_we  <= 1;
			@(posedge clk);
		end
		rom_we <= 0;
		for (int i = 0; i < 4096; i++) u.ram[i] = syx[6 + i];
		repeat (8) @(posedge clk);
		reset <= 0;

		subn = 0; sclk = 0;
		for (k = 0; k < endk; k++) begin
			if (k == tap) show();
			if (k == tap || k == tap + gap) sw[4] <= 1'b1;
			if (k == tap + hold || k == tap + gap + hold) sw[4] <= 1'b0;
			// 250 kHz net: toggle at 500 kHz (dx7_board.py hook)
			sclk += 1000000;
			if (sclk >= 2356625) begin
				sclk -= 2356625;
				net250 <= ~net250;
			end
			ce_e <= 1;
			@(posedge clk);
			ce_e <= 0;
			@(posedge clk);
			if (subn < ((k + 1) * 8000000) / 9426500) begin
				subn++;
				ce_sub <= 1;
			end
			@(posedge clk);
			ce_sub <= 0;
			@(posedge clk);
		end
		show();
		$display("E cycles %0d, pc %04h", k, pc);
		$finish;
	end
endmodule
