// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Testbench for rtl/sound/dx7_dac.sv: sends each stimulus line (see
// sim/dac_model.py) as the OPS does, 16 voices on 16 consecutive ce, and
// prints every output. ce every 5 clk, the minimum.
`timescale 1ns/1ps
module tb_dac;
	logic clk = 0, reset = 1, ce = 0;
	logic [11:0] da = 0;
	logic [3:0]  sf = 1, da_voice = 0;
	logic        da_stb = 0, filter = 1, audio_stb;
	logic [2:0]  volume = 0;
	logic signed [21:0] audio;

	always #10 clk = ~clk;

	dx7_dac dut (.*);

	always @(posedge clk) if (audio_stb) $display("%0d", audio);

	initial begin
		string fn;
		int fh, fl, vo;
		logic [15:0] v [16];
		if (!$value$plusargs("stim=%s", fn)) $fatal(1, "need +stim=");
		fh = $fopen(fn, "r");
		if (fh == 0) $fatal(1, "cannot open %s", fn);
		repeat (4) @(posedge clk);
		reset <= 0;
		while ($fscanf(fh, "%d %d", fl, vo) == 2) begin
			for (int i = 0; i < 16; i++) void'($fscanf(fh, "%h", v[i]));
			filter <= fl[0];
			volume <= vo[2:0];
			for (int s = 0; s < 96; s++) begin
				@(posedge clk) ce <= 1;
				@(posedge clk) ce <= 0;
				@(posedge clk);
				@(posedge clk);
				if (s < 16) begin
					{da, sf} <= v[s];
					da_voice <= 4'(s);
					da_stb   <= 1;
				end
				@(posedge clk) da_stb <= 0;
			end
		end
		repeat (50) @(posedge clk);
		$finish;
	end
endmodule
