// SPDX-License-Identifier: GPL-2.0-or-later
`timescale 1ns/1ps

module tb_midi_file;
	localparam int BIT_CYCLES = 4;
	logic clk = 0;
	always #5 clk = ~clk;

	logic reset = 1, dl = 0, wr = 0, stop = 0, blocked = 0;
	logic rx_full = 0;
	logic [26:0] addr;
	logic [7:0] data;
	logic [63:0] now_us = 0;
	logic accelerate = 1;
	wire tx, busy;
	midi_file #(.CLK_HZ(31250 * BIT_CYCLES)) dut (.*);

	// Skip idle spans in the file, retaining real-time-equivalent spacing
	// on the simulated UART. The trace supplies an independent deadline.
	always @(posedge clk) begin
		if (accelerate && dut.state.name() == "WAIT_EVENT" && dut.ready &&
		    dut.deadline > now_us + 64)
			now_us <= dut.deadline - 64;
		else now_us <= now_us + 8;
	end

	localparam string DIR = "sim/out/midi-file/";
	int reference = 0, received = 0;
	logic [63:0] epoch;
	always @(negedge clk)
		if (dut.state.name() == "DELTA" && dut.pos == 22) epoch = dut.deadline;

	initial forever begin
		logic [7:0] actual;
		logic [63:0] start_us, expected_us;
		int expected, check_time;
		@(negedge tx);
		start_us = now_us;
		repeat (BIT_CYCLES + BIT_CYCLES / 2) @(posedge clk);
		for (int i = 0; i < 8; i++) begin
			actual[i] = tx;
			repeat (BIT_CYCLES) @(posedge clk);
		end
		if (!tx) $fatal(1, "Bad stop bit");
		if (reference == 0) $fatal(1, "Unexpected MIDI byte %02x", actual);
		if ($fscanf(reference, "%d %d %d", expected, expected_us, check_time) != 3)
			$fatal(1, "Extra MIDI byte %02x after byte %0d", actual, received);
		if (actual != 8'(expected))
			$fatal(1, "Byte %0d got %02x expected %02x", received, actual, expected);
		if (start_us < epoch + expected_us ||
		    (check_time != 0 && start_us > epoch + expected_us + 300))
			$fatal(1, "Byte %0d arrived at %0d us, expected %0d us",
			       received, start_us - epoch, expected_us);
		received++;
	end

	task automatic load(input string name);
		int fd, value, offset;
		fd = $fopen({DIR, name, ".mid"}, "rb");
		if (fd == 0) $fatal(1, "Missing input %s", name);
		@(negedge clk);
		dl = 1;
		@(negedge clk);
		offset = 0;
		while ((value = $fgetc(fd)) >= 0) begin
			wr = 1;
			addr = 27'(offset);
			data = 8'(value);
			offset++;
			@(negedge clk);
			if (busy) $fatal(1, "New playback started during download");
		end
		$fclose(fd);
		wr = 0;
		dl = 0;
	endtask

	task automatic check_song(input string name, input bit stop_early = 0, input bit wait_for_syx = 0);
		int ignored;
		received = 0;
		reference = $fopen({DIR, name, ".trace"}, "r");
		if (reference == 0) $fatal(1, "Missing trace %s", name);
		accelerate = !stop_early;
		blocked = wait_for_syx;
		load(name);
		if (wait_for_syx) begin
			repeat (100) @(negedge clk);
			if (busy || received != 0) $fatal(1, "Song started while SysEx owned MIDI in");
			blocked = 0;
		end
		wait (busy);
		if (name == "timing") begin
			@(negedge tx);
			@(negedge clk);
			rx_full = 1;
			wait (dut.ready);
			repeat (20) begin
				@(negedge clk);
				if (!tx || received != 1) $fatal(1, "UART sent while its receiver was full");
			end
			rx_full = 0;
		end
		if (stop_early) begin
			wait (received == 14 && tx == 0); // 15th byte is in flight
			@(negedge clk);
			stop = 1;
			@(negedge clk);
			stop = 0;
		end
		wait (!busy);
		if ($fscanf(reference, "%d", ignored) == 1)
			$fatal(1, "%s stopped before byte %0d", name, received);
		$fclose(reference);
		reference = 0;
		$display("PASS: %s (%0d UART bytes)", name, received);
	endtask

	initial begin
		@(negedge clk);
		reset = 0;
		repeat (2050) @(negedge clk);
		check_song("tx7_test");
		check_song("tx7_env");
		check_song("tx7_env2");
		check_song("tx7_env3");
		check_song("tx7_env4");
		check_song("tx7_env5");
		// The continuous env6 is for external players. Each part fits here.
		check_song("tx7_env6_1");
		check_song("tx7_env6_2");
		check_song("tx7_env6_3");
		check_song("tx7_env6_4");
		check_song("tx7_env6_5");
		check_song("tx7_env6_6");
		check_song("tx7_env6_7");
		check_song("tx7_env6_8");
		check_song("tx7_level");
		check_song("timing");
		check_song("smpte", 0, 1);
		check_song("stop", 1);
		load("type1");
		repeat (100) @(negedge clk);
		load("truncated");
		repeat (100) @(negedge clk);
		load("oversize");
		repeat (100) @(negedge clk);
		if (busy) $fatal(1, "Invalid download left the player busy");
		$display("PASS: rejected Type 1, truncated and oversized inputs");
		$finish;
	end

	initial begin
		// The eight env6 parts alone transmit over 97 ms of UART data.
		#200ms;
		$fatal(1, "MIDI file regression timed out");
	end
endmodule
