// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_save.sv - battery memory (rtl/board/dx7_nvram.sv) and cartridge
// (rtl/board/dx7_cart.sv) against files (sim/hps_files.sv): loading, what
// is saved and when, both file forms, the A/B and protect switches,
// changing files. Run by sim/run_save.sh.
`timescale 1ns/1ps

module tb_save;
	localparam MS = 20;                      // a short "millisecond"
	logic clk = 0;
	always #10 clk = ~clk;

	logic [1:0]  img_mounted, sd_rd, sd_wr, sd_ack;
	logic        img_readonly, sd_buff_wr;
	logic [63:0] img_size;
	logic [31:0] sd_lba [2];
	logic [13:0] sd_buff_addr;
	logic [7:0]  sd_buff_dout, sd_buff_din [2];
	hps_files hps (.*);

	// ---------------------------------------------------- battery memory
	logic        flush = 0, busy, ld_we, cpu_we = 0;
	logic [12:0] ld_a, cpu_a = 0, wa;
	logic [7:0]  ld_d, cpu_d = 0, wd;
	logic [7:0]  ram [8192];                 // as in dx7_main.sv
	assign wa = ld_we ? ld_a : cpu_a;
	assign wd = ld_we ? ld_d : cpu_d;
	always @(posedge clk) if (ld_we || cpu_we) ram[wa] <= wd;
	dx7_nvram #(.MS(MS)) nv (
		.clk(clk), .img_mounted(img_mounted[0]),
		.img_readonly(img_readonly), .img_size(img_size),
		.sd_lba(sd_lba[0]), .sd_rd(sd_rd[0]), .sd_wr(sd_wr[0]),
		.sd_ack(sd_ack[0]), .sd_buff_addr(sd_buff_addr[8:0]),
		.sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din[0]),
		.sd_buff_wr(sd_buff_wr), .flush(flush), .busy(busy),
		.ram_we(ld_we | cpu_we), .ram_changed(ld_we | ram[wa] != wd),
		.ram_a(wa), .ram_d(wd), .ld_we(ld_we), .ld_a(ld_a), .ld_d(ld_d));

	// --------------------------------------------------------- cartridge
	logic        protect = 0, bank_b = 0, inserted, prot, c_we = 0;
	logic        has_protect, has_ab;
	logic [11:0] c_a = 0, e_a = 0;
	logic [7:0]  c_d = 0, c_q, e_q;
	dx7_cart #(.MS(MS)) cart (
		.clk(clk), .img_mounted(img_mounted[1]),
		.img_readonly(img_readonly), .img_size(img_size),
		.sd_lba(sd_lba[1]), .sd_rd(sd_rd[1]), .sd_wr(sd_wr[1]),
		.sd_ack(sd_ack[1]), .sd_buff_addr(sd_buff_addr[8:0]),
		.sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din[1]),
		.sd_buff_wr(sd_buff_wr), .flush(flush), .protect(protect),
		.bank_b(bank_b), .inserted(inserted), .protected_o(prot),
		.has_protect(has_protect), .has_ab(has_ab),
		.a(c_a), .we(c_we), .d(c_d), .q(c_q), .ed_a(e_a), .ed_q(e_q));

	int errors = 0;
	task automatic check(string what, logic ok);
		if (!ok) begin
			$display("ERROR %s", what);
			errors++;
		end
	endtask
	task automatic ms(int n); repeat (n * MS) @(posedge clk); endtask
	task automatic idle();
		// quiet for a while: some steps pass through IDLE
		for (int quiet = 0; quiet < 100; quiet++) begin
			@(posedge clk);
			if (sd_rd != 0 || sd_wr != 0 || sd_ack != 0 || busy ||
			    nv.state != nv.IDLE || cart.state != cart.IDLE)
				quiet = 0;
		end
	endtask
	task automatic poke(int a, int d);       // CPU to RAM, $1000 up
		@(negedge clk);
		cpu_a = 13'(a - 'h1000); cpu_d = 8'(d); cpu_we = 1;
		@(negedge clk);
		cpu_we = 0;
	endtask
	task automatic cpoke(int a, int d);      // CPU to cartridge
		@(negedge clk);
		c_a = 12'(a); c_d = 8'(d);
		repeat (3) @(negedge clk);
		c_we = 1;
		@(negedge clk);
		c_we = 0;
		repeat (2) @(negedge clk);
	endtask
	task automatic open_osd();
		@(negedge clk); flush = 1; ms(2); flush = 0;
	endtask
	task automatic clear_counts();
		hps.reads = '{0, 0}; hps.writes = '{0, 0}; hps.touched = '{0, 0};
	endtask
	function automatic logic file_is_ram();
		file_is_ram = 1;
		for (int i = 0; i < 6144; i++)
			if (hps.data[0][i] !== ram[i]) file_is_ram = 0;
	endfunction
	function automatic logic [7:0] pat(int i, int seed);
		pat = 8'((i * 7 + (i >> 7) * 13 + seed) & 127);
	endfunction
	function automatic logic cart_is(int seed);
		cart_is = 1;
		for (int i = 0; i < 4096; i++)
			if (cart.mem[i] !== pat(i, seed) || cart.mem_ed[i] !== pat(i, seed) ||
			    cart.mem_sd[i] !== pat(i, seed)) cart_is = 0;
	endfunction
	task automatic make_syx(int seed);
		logic [6:0] sum;
		sum = 0;
		hps.data[1][0:5] = '{8'hF0, 8'h43, 8'h03, 8'h09, 8'h20, 8'h00};
		for (int i = 0; i < 4096; i++) begin
			hps.data[1][6 + i] = pat(i, seed);
			sum += 7'(pat(i, seed));
		end
		hps.data[1][4102] = {1'b0, 7'd0 - sum};
		hps.data[1][4103] = 8'hF7;
		for (int i = 4104; i < 16384; i++) hps.data[1][i] = 8'hEE;
	endtask
	function automatic logic syx_ok();
		logic [6:0] sum;
		sum = 0;
		for (int i = 0; i < 4097; i++) sum += 7'(hps.data[1][6 + i]);
		syx_ok = sum == 0 && hps.data[1][0] == 8'hF0 &&
		         hps.data[1][1] == 8'h43 && hps.data[1][2] == 8'h03 &&
		         hps.data[1][3] == 8'h09 && hps.data[1][4] == 8'h20 &&
		         hps.data[1][5] == 8'h00 && hps.data[1][4103] == 8'hF7 &&
		         hps.data[1][4104] == 8'hEE;
	endfunction

	task automatic test_nvram();
		// a blank file at power-up gets the power-up settings
		$readmemh("rtl/mem/ram_seed.hex", ram);
		for (int i = 0; i < 16384; i++) hps.data[0][i] = 8'h00;
		hps.mount(0, 8192);
		idle();
		check("power-up settings", file_is_ram() && ram['h1328] == 2
		      && hps.data[0]['h1328] == 2 && hps.data[0]['h1336] == 50);
		hps.mount(0, 0);
		idle();
		clear_counts();
		// without a file nothing happens
		for (int i = 0; i < 6144; i++) poke('h1000 + i, i * 3 + 1);
		ms(12000);
		check("no file: no request", !sd_rd[0] && !sd_wr[0] && !busy);

		// a blank file is written in full; the RAM stays
		for (int i = 0; i < 16384; i++) hps.data[0][i] = 8'h00;
		hps.mount(0, 8192);
		check("busy while looking", busy);
		idle();
		check("blank file filled", file_is_ram() && hps.touched[0] == 'h1FFF);
		check("RAM kept", ram[100] == 8'(301) && ram[6143] == 8'(6143*3+1));
		check("magic", hps.data[0][6144] == "D" && hps.data[0][6151] == "M"
		      && hps.data[0][6152] == 8'd1 && hps.data[0][6153] == 0);

		// the work area does not count, the same value neither
		clear_counts();
		for (int i = 'h20B0; i < 'h2300; i++) poke(i, ~ram[i - 'h1000]);
		poke('h27F0, ~ram['h17F0]); poke('h209F, ~ram['h109F]);
		poke('h2337, ~ram['h1337]); poke('h1234, ram['h0234]);
		ms(12000);
		check("work area not saved", hps.writes[0] == 0);

		// a voice byte: one sector, a second later
		poke('h1234, 8'h55);
		ms(900);
		check("not before a second", hps.writes[0] == 0);
		ms(200); idle();
		check("one sector", hps.writes[0] == 1 && hps.touched[0] == 2
		      && file_is_ram() == 0 && hps.data[0]['h234] == 8'h55);

		// edit buffer: ten seconds, however often it changes
		clear_counts();
		for (int i = 0; i < 9; i++) begin poke('h2000, i + 40); ms(1000); end
		check("edit buffer waits", hps.writes[0] == 0);
		ms(1200); idle();
		check("edit buffer saved", hps.touched[0] == 'h100
		      && hps.data[0]['h1000] == 8'd48);
		// a setting shortens the wait
		clear_counts();
		poke('h2001, 77); ms(100); poke('h2336, 78); ms(1100); idle();
		check("settings are quick", hps.touched[0] == 'h300
		      && hps.data[0]['h1336] == 78 && hps.data[0]['h1001] == 77);
		// the OSD saves at once
		clear_counts();
		poke('h2002, 33); ms(3); open_osd(); idle();
		check("OSD saves", hps.touched[0] == 'h100
		      && hps.data[0]['h1002] == 33);
		clear_counts(); open_osd(); idle();
		check("nothing to save", hps.writes[0] == 0);

		// changes while saving are not lost
		clear_counts();
		poke('h1000, 1); poke('h1FFF, 2); open_osd();
		wait (sd_ack[0]);
		repeat (1000) @(posedge clk);
		poke('h1000, 3);
		ms(1200); idle();
		check("change while saving", hps.data[0][0] == 3
		      && hps.data[0][4095] == 2);

		// load: another file with the marker replaces the RAM
		for (int i = 0; i < 6144; i++) hps.data[0][i] = 8'(i * 5 + 9);
		clear_counts();
		hps.mount(0, 6656);
		idle();
		check("loaded", file_is_ram() && ram[1] == 14);
		check("13 sectors read, none written", hps.reads[0] == 13
		      && hps.writes[0] == 0);
		ms(12000);
		check("loading is no change", hps.writes[0] == 0);
		// the saver's own copy was loaded too
		poke('h1400, 0); ms(1100); idle();
		check("sector after loading", file_is_ram());

		// read-only, too small, none
		clear_counts();
		hps.mount(0, 8192, 1); idle();
		poke('h1000, 99); ms(1200); open_osd(); idle();
		check("read-only", hps.writes[0] == 0 && ram[0] == 99);
		hps.mount(0, 4096); idle();
		poke('h1000, 98); ms(1200);
		check("too small", !busy && hps.writes[0] == 0);
		hps.mount(0, 0); idle();
		poke('h1000, 97); ms(1200);
		check("no file", !busy && hps.writes[0] == 0 && ram[0] == 97);

		// a file change before MiSTer has answered a save
		hps.mount(0, 8192); idle();
		hps.paused = 1;
		poke('h1000, 55); open_osd(); ms(5);
		check("asking", sd_wr[0]);
		for (int i = 0; i < 6144; i++) hps.data[0][i] = 8'(i * 11);
		hps.mount(0, 8192);
		hps.paused = 0;
		idle(); ms(1200);
		check("new file not overwritten", ram[0] == 0 && ram[3] == 33
		      && file_is_ram());
		$display("tb_save: battery memory done");
	endtask

	task automatic test_cart();
		check("empty slot", !inserted);
		make_syx(5);
		clear_counts();
		hps.mount(1, 4104);
		check("out while reading", !inserted);
		idle();
		check("bulk dump", inserted && cart_is(5) && hps.reads[1] == 9);
		// writing
		for (int i = 0; i < 128; i++) cpoke(3 * 128 + i, i);
		check("readable at once", cart.mem[3 * 128 + 5] == 5);
		check("waits", hps.writes[1] == 0);
		ms(1200); idle();
		check("bulk dump saved", syx_ok() && hps.data[1][6 + 384 + 127] == 127
		      && hps.data[1][6 + 383] == pat(383, 5)
		      && hps.touched[1] == 'h103);
		cpoke(4095, 1); cpoke(0, 2); open_osd();
		wait (sd_ack[1]);
		repeat (300) @(posedge clk);
		cpoke(2000, 3);
		ms(1200); idle();
		check("change while saving", syx_ok() && hps.data[1][4101] == 1
		      && hps.data[1][6] == 2 && hps.data[1][2006] == 3);
		clear_counts();
		cpoke(2000, 3); ms(1200); idle();
		check("same value", hps.writes[1] == 0);
		// protected
		protect = 1;
		cpoke(2000, 9); ms(1200); idle();
		check("protect", prot && cart.mem[2000] == 3 && hps.writes[1] == 0);
		protect = 0;
		hps.mount(1, 4104, 1); idle();
		cpoke(2000, 9); ms(1200); idle();
		check("read-only file", prot && !has_protect && inserted && cart.mem[2000] == 3
		      && hps.writes[1] == 0);
		// not a bulk dump, wrong size, empty
		hps.data[1][3] = 8'h00;
		hps.mount(1, 4104); idle();
		check("bad header", !inserted);
		hps.mount(1, 5000); idle();
		check("bad size", !inserted);

		// raw
		for (int i = 0; i < 4096; i++) hps.data[1][i] = pat(i, 9);
		hps.mount(1, 4096); idle();
		check("raw", inserted && cart_is(9));
		check("raw has no A/B switch", has_protect && !has_ab);
		clear_counts();
		cpoke('hE00, 8'hAA); ms(1200); idle();
		check("raw saved", hps.touched[1] == 'h80
		      && hps.data[1]['hE00] == 8'hAA && hps.data[1]['hE01] == pat('hE01, 9));

		// two banks, B first
		for (int i = 0; i < 4096; i++) begin
			hps.data[1][i] = pat(i, 20);
			hps.data[1][4096 + i] = pat(i, 30);
		end
		hps.mount(1, 8192); idle();
		check("bank A", inserted && cart_is(30));
		check("both switches", has_protect && has_ab);
		cpoke(7, 99);
		bank_b = 1; idle();
		check("bank B", inserted && cart_is(20));
		check("saved before the switch", hps.data[1][4096 + 7] == 99
		      && hps.data[1][7] == pat(7, 20));
		cpoke(8, 98); ms(1200); idle();
		check("bank B saved", hps.data[1][8] == 98
		      && hps.data[1][4096 + 8] == pat(8, 30));
		bank_b = 0; idle();
		hps.mount(1, 0); idle();
		check("taken out", !inserted && !has_protect && !has_ab);
		cpoke(0, 1);
		check("no write without one", cart.mem[0] != 1);
		$display("tb_save: cartridge done");
	endtask

	initial begin
		ms(3);
		test_cart();
		test_nvram();
		$display("tb_save: %s", errors ? "FAIL" : "PASS");
		$finish;
	end
endmodule
