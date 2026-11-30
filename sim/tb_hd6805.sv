// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_hd6805.sv - replay a step trace from sim/hd6805.py through the RTL
// sub-CPU and compare the full register state at every step boundary.
//
// Trace lines (sim/hd6805.py trace_rom / trace_reset / trace_step):
//   L <4096 hex digits>         load the 2 KB ROM (reset held)
//   R div ext den base          reset with timer mask options; with ext the
//                               TIMER pin falls on cycles k where
//                               (k - base + 1) % den == 0
//   S cycle n pc a x cc sp tdr tcr pre la lb lc da db dc int pa pb pc tpin op
//                               state at the step start, pins for the step,
//                               then run n cycles
//
// vsim ... +trace=<file> [+max=<steps>]

`timescale 1ns/1ps

module tb_hd6805;
	logic clk = 0, reset = 1, ce = 0;
	always #5 clk = ~clk;

	logic        rom_we = 0;
	logic [10:0] rom_a = 0;
	logic [7:0]  rom_d = 0;
	logic [2:0]  opt_div = 6;
	logic        opt_ext = 1;
	logic [7:0]  pa_in = 8'hFF, pb_in = 8'hFF;
	logic [3:0]  pc_in = 4'hF;
	logic        int_n = 1, tmr = 1;
	logic [7:0]  pa_out, pa_ddr, pb_out, pb_ddr;
	logic [3:0]  pc_out, pc_ddr;
	logic [10:0] dbg_pc;
	logic        dbg_fetch;

	hd6805 dut (.*);

	integer fd, steps, errs, maxs, r, i;
	integer div_i, ext_i, den;
	longint base, cyc, k;
	integer n, e_int, e_tp;
	logic [10:0] e_pc;
	logic [7:0] e_a, e_x, e_cc, e_sp, e_tdr, e_tcr, e_pre;
	logic [7:0] e_la, e_lb, e_lc, e_da, e_db, e_dc, e_pa, e_pb, e_pcp;
	logic [7:0] b;
	logic [6:0] pm;
	string line, ops;

	task automatic check(input string what, input logic [10:0] got,
	                     input logic [10:0] exp);
		if (got !== exp) begin
			errs++;
			$display("step %0d cycle %0d op %s: %s got %03X expect %03X",
			         steps, cyc, ops, what, got, exp);
		end
	endtask

	initial begin
		string fn;
		if (!$value$plusargs("trace=%s", fn)) fn = "sim/out/sub_trace.txt";
		if (!$value$plusargs("max=%d", maxs)) maxs = 32'h7FFFFFFF;
		fd = $fopen(fn, "r");
		if (fd == 0) begin
			$display("cannot open %s", fn);
			$finish;
		end
		steps = 0; errs = 0; den = 4; base = 0;
		while (steps < maxs && errs < 10) begin
			if (!$fgets(line, fd)) break;
			if (line[0] == "L") begin
				reset <= 1;
				for (i = 0; i < 2048; i++) begin
					void'($sscanf(line.substr(2 + 2 * i, 3 + 2 * i), "%h", b));
					rom_a <= i[10:0];
					rom_d <= b;
					rom_we <= 1;
					@(posedge clk);
				end
				rom_we <= 0;
				continue;
			end
			if (line[0] == "R") begin
				void'($sscanf(line, "R %d %d %d %d", div_i, ext_i, den, base));
				opt_div <= div_i[2:0];
				opt_ext <= ext_i[0];
				reset <= 1;
				repeat (4) @(posedge clk);
				reset <= 0;
				@(posedge clk);
				continue;
			end
			r = $sscanf(line,
			            "S %d %d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %d %h %h %h %d %s",
			            cyc, n, e_pc, e_a, e_x, e_cc, e_sp, e_tdr, e_tcr, e_pre,
			            e_la, e_lb, e_lc, e_da, e_db, e_dc, e_int, e_pa, e_pb,
			            e_pcp, e_tp, ops);
			if (r != 22) break;
			pa_in <= e_pa;
			pb_in <= e_pb;
			pc_in <= e_pcp[3:0];
			int_n <= e_int[0];
			if (!opt_ext) tmr <= e_tp[0];
			@(posedge clk);
			#1;
			pm = 7'h7F >> (3'd7 - opt_div);
			if (dut.state !== 0 || dut.t !== 0) begin
				errs++;
				$display("step %0d cycle %0d: not at a step boundary (state %0d t %0d)",
				         steps, cyc, dut.state, dut.t);
			end
			check("pc", dut.pc, e_pc);
			check("a", dut.a, e_a);
			check("x", dut.x, e_x);
			check("cc", {3'b111, dut.cc}, e_cc);
			check("sp", {3'b011, dut.sp}, e_sp);
			check("tdr", dut.tdr, e_tdr);
			check("tcr", dut.tcr, e_tcr);
			check("pre", dut.pre & pm, e_pre[6:0] & pm);
			check("la", dut.la, e_la);
			check("lb", dut.lb, e_lb);
			check("lc", dut.lc, e_lc);
			check("da", dut.da, e_da);
			check("db", dut.db, e_db);
			check("dc", dut.dc, e_dc);
			for (i = 0; i < n; i++) begin
				k = cyc + i;
				if (opt_ext) tmr <= ((k - base + 1) % den) == 0 ? 1'b0 : 1'b1;
				@(posedge clk);
				ce <= 1;
				@(posedge clk);
				ce <= 0;
				@(posedge clk);
			end
			steps++;
		end
		$display("tb_hd6805: %0d steps, %0d mismatches", steps, errs);
		$finish;
	end
endmodule
