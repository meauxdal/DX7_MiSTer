// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_sub.sv - the sub-CPU board (rtl/board/dx7_sub.sv) with a stub main
// CPU, replaying the pin events written by sim/sub_board_ref.py and
// printing the messages the sub-CPU sends, in the reference's format.
//
// Like the reference, events and ACEPT are applied at instruction
// boundaries, the first one at or after their time, and ACEPT comes
// ACK_US after the start of the instruction that raised the request.
// The TIMER / A/D clock net falls on cycles k with (k + 1) % 4 == 0, as
// in sim/hd6805.py. BUSY stays high (main ready).
//
// vsim ... +rom=<hd6805s1p-a33.ic13> +ev=<events> +out=<messages> [+ms=300]

`timescale 1ns/1ps

module tb_sub;
	logic clk = 0, reset = 1, ce = 0, net250 = 1;
	always #5 clk = ~clk;

	logic        rom_we = 0;
	logic [10:0] rom_a = 0;
	logic [7:0]  rom_d = 0;
	logic [60:0] kbd_brk = '1, kbd_mk = '0;
	logic [47:0] sw = '0;
	logic [7:0]  adc [7];
	logic [7:0]  data;
	logic        ready_n, acept = 0;

	dx7_sub dut (
		.clk(clk), .reset(reset), .ce(ce), .net250(net250),
		.rom_we(rom_we), .rom_a(rom_a), .rom_d(rom_d),
		.kbd_brk(kbd_brk), .kbd_mk(kbd_mk), .sw(sw), .adc(adc),
		.data(data), .ready_n(ready_n), .busy(1'b1), .acept(acept)
	);

	localparam int MAXEV = 4096;
	longint ev_t [MAXEV];
	int     ev_ty [MAXEV], ev_i [MAXEV], ev_v [MAXEV];
	int     nev, ei, ack_us;
	longint k, step_k, fall_k, end_k, b0_k;
	logic   pending;
	logic [7:0] rom [2048];
	int     fd, fo, fp, r, nbytes, ms, pc_k;
	logic [7:0] b0;
	logic   have_b0 = 0;
	logic   ready_q = 1;
	string  msg;

	// Record each byte when the request flip-flop sets
	always @(posedge clk) begin
		ready_q <= ready_n;
		if (ready_q && !ready_n) begin
			fall_k  = step_k;
			pending = 1;
			nbytes++;
			if (!have_b0) begin
				b0 = data;
				b0_k = step_k;
				have_b0 = 1;
			end else begin
				msg = $sformatf("%02h %02h", b0, data);
				$fdisplay(fo, "%0d %s", b0_k, msg.toupper());
				have_b0 = 0;
			end
		end
	end

	initial begin
		string fn_rom, fn_ev, fn_out, fn_pcs;
		pc_k = 0;
		if (!$value$plusargs("rom=%s", fn_rom))
			fn_rom = "rom/dx7/hd6805s1p-a33.ic13";
		if (!$value$plusargs("ev=%s", fn_ev)) fn_ev = "sim/out/sub_ev.txt";
		if (!$value$plusargs("out=%s", fn_out))
			fn_out = "sim/out/sub_rtl_msgs.txt";
		if (!$value$plusargs("ms=%d", ms)) ms = 300;
		for (int c = 0; c < 7; c++) adc[c] = 8'h00;

		fd = $fopen(fn_rom, "rb");
		if (fd == 0) begin $display("cannot open %s", fn_rom); $finish; end
		r = $fread(rom, fd);
		$fclose(fd);
		if (r != 2048) begin $display("ROM: read %0d bytes", r); $finish; end

		fd = $fopen(fn_ev, "r");
		if (fd == 0) begin $display("cannot open %s", fn_ev); $finish; end
		r = $fscanf(fd, "%d\n", ack_us);
		nev = 0;
		while (nev < MAXEV &&
		       $fscanf(fd, "%d %d %d %d\n", ev_t[nev], ev_ty[nev], ev_i[nev],
		               ev_v[nev]) == 4)
			nev++;
		$fclose(fd);
		fo = $fopen(fn_out, "w");
		// +pcs=<file> +pck=<us>: PC at each step start up to pck, to find
		// where a run leaves the model's (debug)
		if ($value$plusargs("pcs=%s", fn_pcs)) begin
			fp = $fopen(fn_pcs, "w");
			if (!$value$plusargs("pck=%d", pc_k)) pc_k = 5000;
		end

		reset <= 1;
		for (int i = 0; i < 2048; i++) begin
			rom_a  <= i[10:0];
			rom_d  <= rom[i];
			rom_we <= 1;
			@(posedge clk);
		end
		rom_we <= 0;
		repeat (4) @(posedge clk);
		reset <= 0;
		@(posedge clk);

		k = 0; ei = 0; step_k = 0; pending = 0; nbytes = 0;
		end_k = longint'(ms) * 1000;
		while (k < end_k) begin
			if (dut.u_cpu.state == 0 && dut.u_cpu.t == 0) begin
				step_k = k;
				if (k < pc_k) $fdisplay(fp, "%0d %03X", k, dut.u_cpu.pc);
				while (ei < nev && ev_t[ei] <= k) begin
					case (ev_ty[ei])
						0: kbd_brk[ev_i[ei]] = ev_v[ei][0];
						1: kbd_mk[ev_i[ei]]  = ev_v[ei][0];
						2: sw[ev_i[ei]]      = ev_v[ei][0];
						3: adc[ev_i[ei]]     = ev_v[ei][7:0];
					endcase
					ei++;
				end
				if (pending && !ready_n && k >= fall_k + ack_us) begin
					pending = 0;
					acept <= 1;
					@(posedge clk);
					acept <= 0;
				end
			end
			net250 <= ((k + 1) % 4) == 0 ? 1'b0 : 1'b1;
			@(posedge clk);
			ce <= 1;
			@(posedge clk);
			ce <= 0;
			@(posedge clk);
			k++;
		end
		$fclose(fo);
		$display("tb_sub: %0d us, %0d events, %0d bytes sent", k, ei, nbytes);
		$finish;
	end
endmodule
