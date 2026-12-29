// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_hd6303.sv - replay a bus-cycle trace from sim/hd6303.py through the
// RTL CPU and compare every cycle.
//
// Trace line per E cycle (sim/dx7_board.py ... <trace>):
//   addr rw data ext irq1 p1_in p2_in     (data XX on dummy cycles)
// Pins are applied at the start of the cycle, external read data is driven
// from the trace, and address, direction, write data and internal read
// data are checked before ce.
//
// vsim ... +trace=<file> [+max=<cycles>]

`timescale 1ns/1ps

module tb_hd6303;
	logic clk = 0, reset = 1, ce = 0;
	always #5 clk = ~clk;

	logic [15:0] addr;
	logic        rw, ext;
	logic [7:0]  dout, din = 8'hFF;
	logic        irq1 = 0;
	logic [7:0]  p1_in = 8'hFF;
	logic [4:0]  p2_in = 5'h1F;
	logic [7:0]  p1_out, p1_ddr;
	logic [4:0]  p2_out, p2_ddr;
	logic [15:0] dbg_pc;
	logic        dbg_fetch;

	hd6303 #(.UCODE("rtl/cpu/hd6303_ucode.hex")) dut (
		.clk, .reset, .ce, .addr, .rw, .dout, .din, .ext,
		.irq1, .nmi(1'b0), .p1_in, .p1_out, .p1_ddr, .p2_in, .p2_out,
		.p2_ddr, .ram_override(1'b0), .ram_value(8'd0), .dbg_a(), .dbg_pc, .dbg_fetch);

	integer fd, n, errs, maxc, r;
	logic [15:0] t_a;
	integer t_rw, t_ext, t_irq;
	logic [7:0] t_d, t_p1, t_p2;
	string ds;

	initial begin
		string fn;
		if (!$value$plusargs("trace=%s", fn)) fn = "sim/out/cpu_trace.txt";
		if (!$value$plusargs("max=%d", maxc)) maxc = 32'h7FFFFFFF;
		fd = $fopen(fn, "r");
		if (fd == 0) begin
			$display("cannot open %s", fn);
			$finish;
		end
		repeat (4) @(posedge clk);
		reset <= 0;
		repeat (2) @(posedge clk);
		n = 0; errs = 0;
		while (n < maxc) begin
			string line;
			if (!$fgets(line, fd)) break;
			if (line[0] == "R") begin
				// new episode: reset the CPU (internal RAM keeps its contents)
				irq1 <= 0;
				reset <= 1;
				repeat (2) @(posedge clk);
				reset <= 0;
				repeat (2) @(posedge clk);
				continue;
			end
			r = $sscanf(line, "%h %d %s %d %d %h %h",
			            t_a, t_rw, ds, t_ext, t_irq, t_p1, t_p2);
			if (r != 7) break;
			irq1  <= t_irq[0];
			p1_in <= t_p1;
			p2_in <= t_p2[4:0];
			if (ds != "XX") void'($sscanf(ds, "%h", t_d));
			din <= (t_rw == 1 && ds != "XX") ? t_d : 8'hFF;
			repeat (3) @(posedge clk);
			#1;
			if (addr !== t_a || rw !== t_rw[0] ||
			    (t_rw == 0 && dout !== t_d) ||
			    (t_rw == 1 && ds != "XX" && dut.d !== t_d)) begin
				errs++;
				$display("cycle %0d: expect %04X %s %s  got %04X %s %02X (d %02X)  pc %04X ir %02X st %0d page %0d",
				         n, t_a, t_rw ? "r" : "w", ds, addr, rw ? "r" : "w",
				         dout, dut.d, dut.opc, dut.ir, dut.st, dut.page);
				if (errs >= 10) break;
			end
			ce <= 1;
			@(posedge clk);
			ce <= 0;
			n++;
		end
		$display("tb_hd6303: %0d cycles, %0d mismatches", n, errs);
		$finish;
	end
endmodule
