// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Testbench for rtl/sound/dx7_ops.sv: plays a stimulus file (see
// sim/ops_model.py) and prints one line per sample, "n sample out0..out15",
// for comparison with the Python model. ce every 4 clk, the minimum.
`timescale 1ns/1ps
module tb_ops;
	logic clk = 0, reset = 1, ce = 0;
	logic we = 0, ds = 0;
	logic [7:0] d = 0;
	logic [6:0] slot;
	logic [13:0] f_tab [96];
	logic [11:0] ec_tab [96];
	logic        kon_tab [96];
	logic [11:0] da;
	logic [3:0]  sf, da_voice;
	logic        da_stb, sample_stb;
	logic signed [15:0] sample;
	int ob [16];

	always #10 clk = ~clk;

	dx7_ops dut (
		.clk(clk), .reset(reset), .ce(ce),
		.we(we), .ds(ds), .d(d),
		.slot(slot), .f(f_tab[slot]), .ec(ec_tab[slot]), .kon(kon_tab[slot]),
		.da(da), .sf(sf), .da_voice(da_voice), .da_stb(da_stb),
		.sample(sample), .sample_stb(sample_stb)
	);

	always @(posedge clk)
		if (dut.obuf_new)
			ob[dut.obuf_v] <= dut.obuf;

	task automatic run_sample();
		for (int s = 0; s < 96; s++) begin
			@(posedge clk) ce <= 1;
			@(posedge clk) ce <= 0;
			repeat (2) @(posedge clk);
		end
		repeat (6) @(posedge clk);
	endtask

	initial begin
		string fn, cmd, line;
		int fh, a, b, c, n, cnt;
		for (int i = 0; i < 96; i++) begin
			f_tab[i] = 0; ec_tab[i] = 0; kon_tab[i] = 0;
		end
		for (int i = 0; i < 16; i++) ob[i] = 0;
		if (!$value$plusargs("stim=%s", fn)) $fatal(1, "need +stim=");
		fh = $fopen(fn, "r");
		if (fh == 0) $fatal(1, "cannot open %s", fn);
		repeat (4) @(posedge clk);
		reset <= 0;
		repeat (2) @(posedge clk);
		n = 0;
		while (!$feof(fh)) begin
			if ($fgets(line, fh) == 0) break;
			if (line.len() < 2 || line[0] == "#") continue;
			cnt = $sscanf(line, "%s %d %h %h", cmd, a, b, c);
			if (cmd == "W") begin
				@(posedge clk) begin we <= 1; ds <= a[0]; d <= b[7:0]; end
				@(posedge clk) we <= 0;
			end else if (cmd == "P") begin
				f_tab[a] = b[13:0]; ec_tab[a] = c[11:0];
			end else if (cmd == "K") begin
				kon_tab[a] = 1;
			end else if (cmd == "R") begin
				for (int i = 0; i < a; i++) begin
					string s;
					run_sample();
					for (int j = 0; j < 96; j++) kon_tab[j] = 0;
					s = $sformatf("%0d %0d", n, sample);
					for (int j = 0; j < 16; j++)
						s = {s, $sformatf(" %0d", ob[j])};
					$display("%s", s);
					n++;
				end
			end
		end
		$fclose(fh);
		$finish;
	end
endmodule
