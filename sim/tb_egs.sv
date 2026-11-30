// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Testbench for the envelope part of rtl/sound/dx7_egs.sv: plays a
// stimulus file (see sim/egs_model.py) and prints one line per sample,
// "n ec0..ec95 f0..f95". Slots advance on ce as in the OPS, and each EC is read
// at the end of its slot's window, where the OPS would latch it. Windows
// are 6 clocks, near the pipeline's minimum (the core gives it 10-11).
// A sample starts with the ce that moves slot 95 to 0, so writes between
// samples come before slot 0's pass, as in the model.
`timescale 1ns/1ps
module tb_egs;
	logic clk = 0, reset = 1, ce = 0;
	logic we = 0;
	logic [7:0] addr = 0, data = 0;
	logic [6:0] slot = 7'd95;
	logic [13:0] f;
	logic [11:0] ec;
	logic        kon;
	int ecs [96], fs [96];

	always #10 clk = ~clk;

	dx7_egs dut (
		.clk(clk), .reset(reset), .ce(ce),
		.we(we), .addr(addr), .data(data), .slot(slot),
		.f(f), .ec(ec), .kon(kon)
	);

	always @(posedge clk)
		if (ce) slot <= slot == 7'd95 ? 7'd0 : slot + 7'd1;

	task automatic run_sample();
		for (int s = 0; s < 96; s++) begin
			@(posedge clk) ce <= 1;
			@(posedge clk) ce <= 0;
			repeat (4) @(posedge clk);
			ecs[s] = int'(ec);
			fs[s] = int'(f);
		end
	endtask

	initial begin
		string fn, cmd, line;
		int fh, a, b, n, cnt;
		if (!$value$plusargs("stim=%s", fn)) $fatal(1, "need +stim=");
		fh = $fopen(fn, "r");
		if (fh == 0) $fatal(1, "cannot open %s", fn);
		repeat (4) @(posedge clk);
		reset <= 0;
		repeat (100) @(posedge clk);   // clear sweep
		n = 0;
		while (!$feof(fh)) begin
			if ($fgets(line, fh) == 0) break;
			if (line.len() < 2 || line[0] == "#") continue;
			cnt = $sscanf(line, "%s %h %h", cmd, a, b);
			if (cmd == "R") cnt = $sscanf(line, "%s %d", cmd, a);
			if (cmd == "W") begin
				@(posedge clk) begin we <= 1; addr <= a[7:0]; data <= b[7:0]; end
				@(posedge clk) we <= 0;
			end else if (cmd == "R") begin
				for (int i = 0; i < a; i++) begin
					string s;
					run_sample();
					s = $sformatf("%0d", n);
					for (int j = 0; j < 96; j++) s = {s, $sformatf(" %0d", ecs[j])};
					for (int j = 0; j < 96; j++) s = {s, $sformatf(" %0d", fs[j])};
					$display("%s", s);
					n++;
				end
			end
		end
		$fclose(fh);
		$finish;
	end
endmodule
