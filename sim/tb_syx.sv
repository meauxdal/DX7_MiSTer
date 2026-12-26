// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_syx.sv - rtl/board/syx_stream.sv: load a raw 4096-byte dump (bytes
// i & $7F), decode the serial output (8N1, 8 clk per bit here) and check
// the bulk dump framing: F0 43 00 09 20 00, the data, checksum, F7. Then
// replay the complete framed bank and a short .syx unchanged.

`timescale 1ns/1ps

module tb_syx;
	logic clk = 0;
	always #5 clk = ~clk;

	logic        reset = 1, dl = 0, raw = 0, wr = 0;
	logic        hold = 0;
	logic [13:0] addr = 0;
	logic [7:0]  data = 0;
	logic        tx, busy;

	syx_stream #(.CLK_HZ(31250 * 8)) dut (.*);

	logic [7:0] got [5000];
	int ngot = 0, errs = 0;

	// receiver: sample mid-bit
	initial forever begin
		logic [7:0] b;
		@(negedge tx);
		repeat (12) @(posedge clk);              // middle of bit 0
		for (int i = 0; i < 8; i++) begin
			b[i] = tx;
			repeat (8) @(posedge clk);
		end
		if (!tx) begin errs++; $display("framing error at byte %0d", ngot); end
		got[ngot++] = b;
	end

	task automatic load(input int n, input logic is_raw,
	                    input logic [7:0] bytes []);
		raw <= is_raw;
		dl  <= 1;
		@(posedge clk);
		for (int i = 0; i < n; i++) begin
			addr <= 14'(i);
			data <= bytes[i];
			wr   <= 1;
			@(posedge clk);
			wr   <= 0;
			@(posedge clk);
		end
		dl <= 0;
		repeat (4) @(posedge clk);
		if (busy) wait (!busy);
		repeat (40) @(posedge clk);
	endtask

	initial begin
		logic [7:0] d [];
		logic [6:0] sum;
		repeat (4) @(posedge clk);
		reset <= 0;

		d = new[4096];
		sum = 0;
		for (int i = 0; i < 4096; i++) begin
			d[i] = 8'(i & 8'h7F);
			sum += 7'(d[i]);
		end
		load(4096, 1, d);
		if (ngot != 4104) begin errs++; $display("raw: %0d bytes", ngot); end
		if ({got[0], got[1], got[2], got[3], got[4], got[5]} !== 48'hF04300092000) begin
			errs++; $display("raw: bad header");
		end
		for (int i = 0; i < 4096; i++)
			if (got[6 + i] !== d[i]) begin
				errs++;
				if (errs < 5) $display("raw: byte %0d got %02h", i, got[6 + i]);
			end
		if (got[4102] !== {1'b0, 7'(-sum)}) begin
			errs++; $display("raw: checksum %02h", got[4102]);
		end
		if (got[4103] !== 8'hF7) begin errs++; $display("raw: no F7"); end

		d = new[4104];
		for (int i = 0; i < 4104; i++) d[i] = got[i];
		ngot = 0;
		load(4104, 0, d);
		if (ngot != 4104) begin
			errs++; $display("syx bank: %0d bytes", ngot);
		end else begin
			for (int i = 0; i < 4104; i++)
				if (got[i] !== d[i]) begin
					errs++;
					if (errs < 5) $display("syx bank: byte %0d got %02h", i, got[i]);
				end
		end

		ngot = 0;
		d = new[5];
		d[0] = 8'hF0; d[1] = 8'h43; d[2] = 8'h10; d[3] = 8'h7F; d[4] = 8'hF7;
		@(negedge clk);
		hold = 1;
		fork
			load(5, 0, d);
			begin
				wait (busy);
				repeat (100) @(negedge clk);
				if (!tx || ngot != 0) begin errs++; $display("syx sent while held"); end
				hold = 0;
			end
		join
		if (ngot != 5) begin errs++; $display("syx: %0d bytes", ngot); end
		for (int i = 0; i < 5; i++)
			if (got[i] !== d[i]) begin errs++; $display("syx: byte %0d", i); end

		ngot = 0;
		d = new[100];
		for (int i = 0; i < 100; i++) d[i] = 8'h00;
		load(100, 1, d);                      // wrong size: must not send
		if (ngot != 0) begin errs++; $display("short raw sent"); end

		$display("tb_syx: %0d errors", errs);
		if (errs != 0) $fatal(1, "SysEx stream checks failed");
		$finish;
	end
endmodule
