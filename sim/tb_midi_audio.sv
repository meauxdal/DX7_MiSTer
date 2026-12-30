// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Run the MiSTer core with the real firmware and send notes on UART_RXD.
// Use sim/stubs/stubs.sv for the MiSTer PLL and HPS file interface.
`timescale 1ns/1ps

module tb_system;
	logic clk = 0;
	always #10 clk = ~clk;

	logic [127:0] status = '0;
	logic [10:0] ps2_key = '0;
	logic ioctl_download = 0, ioctl_wr = 0;
	logic [15:0] ioctl_index = '0;
	logic [26:0] ioctl_addr = '0;
	logic [7:0] ioctl_dout = '0;
	logic midi_rx = 1, reset = 1;
	logic use_user_io = 0;
	wire [6:0] user_out;
	wire uart_tx;
	logic signed [15:0] audio_l, audio_r;
	logic signed [21:0] boost_sample;

	emu dut (
		.CLK_50M(clk), .RESET(reset), .UART_RXD(use_user_io ? 1'b1 : midi_rx),
		.USER_IN({6'h3F, use_user_io ? midi_rx : 1'b1}), .USER_OUT(user_out),
		.UART_TXD(uart_tx), .OSD_STATUS(1'b0),
		.AUDIO_L(audio_l), .AUDIO_R(audio_r)
	);

	logic [7:0] firmware [16384];
	logic [7:0] sub_rom [2048];
	logic [7:0] bank [4104];

	task automatic load_rom(input logic sub);
		ioctl_index = sub ? 16'd64 : 16'd0;
		ioctl_download = 1;
		ioctl_wr = 1;
		for (int i = 0; i < (sub ? 2048 : 16384); i++) begin
			ioctl_addr = 27'(i);
			ioctl_dout = sub ? sub_rom[i] : firmware[i];
			@(negedge clk);
		end
		ioctl_wr = 0;
		ioctl_download = 0;
		repeat (4) @(negedge clk);
	endtask

	task automatic send_bank(input int length, input int corrupt_at = -1);
		@(negedge clk);
		ioctl_index = 16'd2;
		ioctl_download = 1;
		for (int i = 0; i < length; i++) begin
			@(negedge clk);
			ioctl_wr = 1;
			ioctl_addr = 27'(i);
			ioctl_dout = i == 4104 ? 8'h00 : bank[i];
			if (i == corrupt_at) ioctl_dout ^= 8'h01;
			if (dut.bank_busy) $fatal(1, "Import started before end of file");
		end
		@(negedge clk);
		ioctl_wr = 0;
		ioctl_download = 0;
		@(negedge clk);
	endtask

	task automatic check_midi_file;
		int fd, value, offset;
		fd = $fopen("sim/out/midi-file/tx7_level.mid", "rb");
		if (fd == 0) $fatal(1, "Generate the TX7 fixtures with sim/run_midi_file.sh first");
		// Enable Yamaha SysEx to let the fixture load its SINE X1 voice.
		@(negedge clk);
		dut.board.u_cpu.ram[8] &= 8'hBF;
		dut.board.u_cpu.ram[120] = 1;
		ioctl_index = 16'd3;
		ioctl_download = 1;
		offset = 0;
		while (!$feof(fd)) begin
			value = $fgetc(fd);
			if (value >= 0) begin
				ioctl_wr = 1;
				ioctl_addr = 27'(offset);
				ioctl_dout = 8'(value);
				offset++;
				@(negedge clk);
			end
		end
		$fclose(fd);
		ioctl_wr = 0;
		ioctl_download = 0;
		#1100ms;
		if ({dut.board.ram['h1091], dut.board.ram['h1092], dut.board.ram['h1093],
		     dut.board.ram['h1094], dut.board.ram['h1095], dut.board.ram['h1096],
		     dut.board.ram['h1097]} != "SINE X1")
			$fatal(1, "TX7 level file did not load its voice over SysEx");
		if (dut.gates !== 16'hFFFF) $fatal(1, "Expected 16 held voices, got %h", dut.gates);
		$display("PASS: TX7 level file autoplay loaded SINE X1 and played 16 voices");
		@(negedge clk);
		status[21] = 1;
		repeat (8) @(negedge clk);
		status[21] = 0;
		#50ms;
		if (dut.song_busy || dut.gates != 0) $fatal(1, "Stop left voices held");
		check_silence("MIDI file stop");
		$display("PASS: OSD Stop released all file voices and audio returned to silence");
	endtask

	// a raw dump; an 8192-byte one has the bank in its second half
	task automatic send_raw(input int length, input int corrupt_at = -1);
		@(negedge clk);
		ioctl_index = 16'h42;
		ioctl_download = 1;
		for (int i = 0; i < length; i++) begin
			@(negedge clk);
			ioctl_wr = 1;
			ioctl_addr = 27'(i);
			ioctl_dout = length == 8192 && i < 4096 ? 8'h55 : bank[6 + i % 4096];
			if (i == corrupt_at) ioctl_dout[7] = 1;
			if (dut.bank_busy) $fatal(1, "Import started before end of file");
		end
		@(negedge clk);
		ioctl_wr = 0;
		ioctl_download = 0;
		@(negedge clk);
	endtask

	// the bank goes in now, with the CPU in reset; clear = undo it
	task automatic expect_import(input string what, input logic clear);
		repeat (4) @(negedge clk);
		if (dut.bank_error) $fatal(1, "Stale rejection after valid import");
		if (!dut.bank_busy) $fatal(1, "%s was rejected", what);
		repeat (4110) begin
			@(negedge clk);
			if (!dut.reset) $fatal(1, "%s: CPU not held in reset", what);
		end
		if (dut.bank_busy) $fatal(1, "%s: import did not finish", what);
		for (int i = 0; i < 4096; i++) begin
			if (dut.board.ram[i] !== bank[6 + i])
				$fatal(1, "%s: voice RAM mismatch at %0d", what, i);
			if (clear) dut.board.ram[i] = 8'h00;
		end
	endtask

	task automatic expect_no_import(input bit rejected = 0);
		repeat (4) @(negedge clk);
		if (dut.bank_error !== rejected) $fatal(1, "Wrong bank rejection message");
		if (dut.bank_busy || dut.bank_we) $fatal(1, "Unexpected import");
		for (int i = 0; i < 4096; i++)
			if (dut.board.ram[i] !== 8'h00) $fatal(1, "Unexpected RAM write at %0d", i);
	endtask

	always @(posedge clk)
		if (dut.bank_we && !dut.reset) $fatal(1, "Voice RAM write with CPU running");

	task automatic check_volume_boost();
		const int gains_q7 [8] = '{128, 181, 256, 362, 512, 724, 1024, 1448};
		const int samples [9] = '{0, 1, -1, 181, -181, 4096, -4096, 32767, -32768};
		foreach (gains_q7[step]) begin
			status[15:13] = 3'(step);
			foreach (samples[i]) begin
				int expected;
				boost_sample = 22'(samples[i] * 16);
				force dut.dac_out = boost_sample;
				expected = (((samples[i] * 16 * gains_q7[step]) >>> 7) + 8) >>> 4;
				if (expected > 32767) expected = 32767;
				if (expected < -32768) expected = -32768;
				@(negedge clk);
				if (audio_l !== 16'(expected) || audio_r !== 16'(expected))
					$fatal(1, "%0d dB, sample %0d: expected %0d, got %0d / %0d",
						3 * step, samples[i], expected, audio_l, audio_r);
				release dut.dac_out;
			end
		end
		$display("PASS: all eight volume steps, signed samples and stereo clipping");
	endtask

	// Peak of the DAC output over about 11 ms, in sixteenths.
	task automatic dac_peak(output int peak);
		peak = 0;
		repeat (512) begin
			@(negedge clk);
			while (!dut.ops.sample_stb) @(negedge clk);
			if (32'(dut.dac_out) > peak) peak = 32'(dut.dac_out);
		end
	endtask

	// MIDI volume through the firmware, against the IC46 ladder. The gain
	// needs about 100 ms to settle (150K * 0.1 uF).
	task automatic check_dac();
		const int  steps [5] = '{6, 4, 3, 1, 0};
		const int  gains [5] = '{35436, 9714, 5199, 1368, 0};   // / 65536
		int full, peak;
		real gain, want;
		send_note(8'h90, 69, 100); // hold the single-operator sine through the sweep
		#5ms;
		dac_peak(full);
		if (full <= 0) $fatal(1, "No DAC output from MIDI A4");
		$display("full level: peak %0.1f", full / 16.0);
		status[18] = 1;
		#5ms;
		dac_peak(peak);
		$display("filter off: peak %0.1f", peak / 16.0);
		if (peak > full * 1.01 || peak < full * 0.99)
			$fatal(1, "Filter option changes the level");
		status[18] = 0;
		foreach (steps[i]) begin
			send_note(8'hB0, 7, 8'(steps[i] * 16 + 8));
			#110ms;
			dac_peak(peak);
			gain = real'(peak) / real'(full);
			want = real'(gains[i]) / 65536.0;
			$display("volume step %0d: peak %0.1f, gain %0.4f, expected %0.4f",
				steps[i], peak / 16.0, gain, want);
			if (gain > want * 1.02 + 0.001 || gain < want * 0.98 - 0.001)
				$fatal(1, "Wrong volume");
		end
		$display("PASS: MIDI volume steps and output filter option");
	endtask

	task automatic send_byte(input logic [7:0] value);
		logic [9:0] frame;
		frame = {1'b1, value, 1'b0};
		for (int i = 0; i < 10; i++) begin
			midi_rx = frame[i];
			#32us;
		end
	endtask

	task automatic send_note(input logic [7:0] command, note, velocity);
		@(negedge clk);
		send_byte(command);
		send_byte(note);
		send_byte(velocity);
	endtask

	task automatic check_silence(input string stage);
		repeat (128) begin
			@(negedge clk);
			while (!dut.ops.sample_stb) @(negedge clk);
			if (audio_l !== 16'sd0 || audio_r !== 16'sd0)
				$fatal(1, "%s: expected silence, got %0d / %0d", stage, audio_l, audio_r);
		end
	endtask

	task automatic check_pitch(input string stage, input real expected);
		int last_sample, first_edge, last_edge, edges, peak;
		real hz;
		last_sample = 0;
		first_edge = 0;
		last_edge = 0;
		edges = 0;
		peak = 0;
		for (int i = 0; i < 4096; i++) begin
			@(negedge clk);
			while (!dut.ops.sample_stb) @(negedge clk);
			if (audio_l !== audio_r) $fatal(1, "%s: stereo outputs differ", stage);
			if (32'(audio_l) > peak) peak = 32'(audio_l);
		if (i != 0 && last_sample <= 0 && audio_l > 0) begin
				if (edges == 0) first_edge = i;
				last_edge = i;
				edges++;
			end
			last_sample = 32'(audio_l);
		end
	if (edges < 10 || peak < 50)
		$fatal(1, "%s: no sustained audio (%0d edges, peak %0d, gate %h, last SCI byte %h)",
			stage, edges, peak, dut.egs.gate, dut.board.u_cpu.rdr);
		hz = (edges - 1) * (4713250.0 / 96.0) / (last_edge - first_edge);
		if (hz < expected - 2.0 || hz > expected + 2.0)
			$fatal(1, "%s: expected %0.0f Hz, measured %0.2f Hz (gate %h, voice pitches %p, operator pitch %0d, pitch mod %0d, %0d crossings from %0d to %0d)",
				stage, expected, hz, dut.egs.gate, dut.egs.voice_pitch,
				dut.egs.op_pitch[5], dut.egs.pitch_mod, edges, first_edge, last_edge);
		$display("%s: %0.2f Hz (peak %0d)", stage, hz, peak);
	endtask

	task automatic bend(input logic [13:0] value, input logic [3:0] channel = 0);
		@(negedge clk);
		send_byte({4'hE, channel});
		send_byte({1'b0, value[6:0]});
		send_byte({1'b0, value[13:7]});
		#15ms;
	endtask

	task automatic controller(input int offset, input logic [7:0] value);
		case (offset)
			0: send_note(8'hB0, 1, value);
			2: send_note(8'hB0, 4, value);
			4: send_note(8'hB0, 2, value);
			6: begin send_byte(8'hD0); send_byte(value); end
			default: $fatal(1, "Unexpected controller");
		endcase
		#20ms;
	endtask

	// Compare peaks over windows longer than one A4 cycle.
	task automatic levels(input int windows, output int lo, hi);
		int peak;
		lo = 32767; hi = 0;
		repeat (windows) begin
			peak = 0;
			repeat (256) begin
				@(negedge clk);
				while (!dut.ops.sample_stb) @(negedge clk);
				if (32'(audio_l) > peak) peak = 32'(audio_l);
			end
			if (peak < lo) lo = peak;
			if (peak > hi) hi = peak;
		end
	endtask

	task automatic check_levels(input int offset);
		int lo, hi, quiet, loud;
		// Fixture settings only. The editor regression checks actual button edits.
		dut.board.ram['h1336+offset] = 50;
		dut.board.ram['h132e+offset] = 2;
		controller(offset, 127);
		levels(56, lo, hi);
		$display("Controller +%0d amplitude peaks %0d..%0d", offset, lo, hi);
		if (hi - lo < 10) $fatal(1, "No amplitude modulation");
		dut.board.ram['h132e+offset] = 4;
		controller(offset, 0);
		levels(6, lo, quiet);
		controller(offset, 127);
		levels(6, loud, hi);
		$display("Controller +%0d EG bias peaks %0d to %0d", offset, quiet, loud);
		if (loud - quiet < 10) $fatal(1, "No EG bias response");
		dut.board.ram['h132e+offset] = 0;
		controller(offset, 0);
	endtask

	task automatic vibrato(input int offset, input logic [7:0] value, input bit moving);
		int lo, hi, prev, last_edge, shortest, longest, cycles;
		controller(offset, value);
		lo = 2048; hi = -2048;
		// Average over 12 periods to resolve shallow vibrato despite sample rounding.
		prev = 0; cycles = 0; last_edge = -1; shortest = 9999; longest = 0;
		for (int i = 0; i < 7600; i++) begin
			@(negedge clk);
			while (!dut.ops.sample_stb) @(negedge clk);
			if (32'(dut.egs.pitch_mod) < lo) lo = 32'(dut.egs.pitch_mod);
			if (32'(dut.egs.pitch_mod) > hi) hi = 32'(dut.egs.pitch_mod);
			if (i != 0 && prev <= 0 && audio_l > 0) begin
				cycles++;
				if (cycles == 1) last_edge = i;
				if (cycles == 13) begin
					if (i-last_edge < shortest) shortest = i-last_edge;
					if (i-last_edge > longest) longest = i-last_edge;
					cycles = 1;
					last_edge = i;
				end
			end
			prev = 32'(audio_l);
		end
		$display("Controller +%0d value %0d raw %0d range %0d flags %0d pitch %0d..%0d periods %0d..%0d",
			offset, value, dut.board.ram['h1337+offset], dut.board.ram['h1336+offset], dut.board.ram['h132e+offset],
			lo, hi, shortest, longest);
		if (dut.board.ram['h1337+offset] != value << 1 || (hi-lo > 2) != moving ||
		    (longest-shortest > 2) != moving || longest == 0) $fatal(1, "Controller pitch response");
	endtask

	task automatic check_bend();
		bend(16383, 1);
		check_pitch("Other channel", 440.0);
		bend(16383);
		check_pitch("Bend up", 493.88);
		bend(0);
		check_pitch("Bend down", 392.0);
		bend(8192);
		check_pitch("Bend centered", 440.0);
		// Yamaha v1.8 Function range at $2328, with step zero.
		dut.board.ram['h1328] = 12;
		bend(16383);
		check_pitch("Octave up", 880.0);
		bend(0);
		check_pitch("Octave down", 220.0);
		dut.board.ram['h1328] = 0;
		bend(16383);
		check_pitch("Bend disabled", 440.0);
		send_note(8'h80, 69, 64);
		#15ms;
		check_silence("Bend release");
		$display("PASS: MIDI pitch bend");
	endtask

	task automatic play_key(input logic [9:0] event_code);
		@(negedge clk);
		ps2_key = {~ps2_key[10], event_code};
		#1us;
	endtask

	task automatic capture_play(input string path);
		int fd, pixels;
		@(posedge dut.vs);
		fd = $fopen(path, "wb");
		$fwrite(fd, "P6\n640 480\n255\n");
		pixels = 0;
		while (pixels < 640 * 480) begin
			@(posedge clk);
			if (dut.ce_pix && dut.de) begin
				$fwrite(fd, "%c%c%c", dut.VGA_R, dut.VGA_G, dut.VGA_B);
				pixels++;
			end
		end
		$fclose(fd);
	endtask

	// Decode the firmware's outgoing frames on the always-connected UART.
	// Check the physical pin against it in both OSD modes.
	logic monitor_tx = 0;
	logic [23:0] tx_bytes = 0;
	always begin
		logic [7:0] data;
		@(negedge uart_tx);
		if (monitor_tx) begin
			#16us;
			if (uart_tx) $fatal(1, "Missing MIDI start bit");
			for (int i = 0; i < 8; i++) begin
				#32us;
				data[i] = uart_tx;
			end
			#32us;
			if (!uart_tx) $fatal(1, "Missing MIDI stop bit");
			if (data < 8'hF8) tx_bytes = {tx_bytes[15:0], data};
			$display("MIDI TX %02h, User I/O disabled=%b", data, status[24]);
		end
	end

	always @(negedge clk) if (monitor_tx) begin
		if (user_out !== {5'h1F, status[24] || uart_tx, 1'b1})
			$fatal(1, "Wrong User I/O drive: %b", user_out);
	end

	task automatic check_user_io();
		use_user_io = 1;
		// A three-clock spike must never reach the serial receiver.
		@(negedge clk);
		midi_rx = 0;
		for (int i = 0; i < 12; i++) begin
			@(negedge clk);
			if (!dut.midi_rx) $fatal(1, "User I/O glitch passed");
			if (i == 2) midi_rx = 1;
		end
		send_note(8'h90, 69, 100);
		#5ms;
		check_pitch("User I/O MIDI A4 by default", 440.0);
		send_note(8'h80, 69, 64);
		#15ms;
		check_silence("User I/O MIDI release");

		monitor_tx = 1;
		for (int disabled = 0; disabled <= 1; disabled++) begin
			status[24] = disabled[0];
			play_key(10'h235); // Y = A4
			#20ms;
			if (tx_bytes[23:8] != 16'h9045 || tx_bytes[7:0] == 0)
				$fatal(1, "Expected A4 Note On, got %h", tx_bytes);
			play_key(10'h035);
			#25ms;
			check_silence("Local release");
		end
		monitor_tx = 0;
		send_note(8'h90, 69, 100);
		#5ms;
		check_silence("User I/O MIDI disabled");
		use_user_io = 0;
		status[24] = 0;
		send_note(8'h90, 81, 100);
		#5ms;
		check_pitch("UART with User I/O enabled", 880.0);
		$display("PASS: User I/O MIDI filter, RX, TX, disable and UART");
	endtask

	task automatic check_play();
		status[17] = 1;
		#20ms;
		if (!dut.kbd_ed || (|dut.velocity) || dut.board.locks != 2 || !dut.board.sys_info)
			$fatal(1, "Editor defaults");
		status[23] = 1;
		#1us;
		if (dut.board.locks != 3) $fatal(1, "OSD protect");
		status[23] = 0;
		play_key(10'h235);
		#20ms;
		check_pitch("Editor Y", 440.0);
		if (!(|dut.velocity)) $fatal(1, "No local velocity");
		play_key(10'h25B);
		play_key(10'h25B);
		play_key(10'h05B);
		play_key(10'h235);
		play_key(10'h276);
		play_key(10'h276);
		play_key(10'h076);
		#50ms;
		if (!dut.piano || dut.octave != 1 || !dut.pressed[21]) $fatal(1, "Card/octave");
		play_key(10'h035);
		#25ms;
		check_silence("release on card");
		play_key(10'h235);
		#20ms;
		check_pitch("Editor Y octave", 880.0);
		play_key(10'h035);
		play_key(10'h276);
		play_key(10'h076);
		#50ms;
		if (dut.piano) $fatal(1, "Esc return");
		send_note(8'h90,69,101);
		#15ms;
		play_key(10'h229);
		#30ms;
		if (!dut.sustain || dut.velocity != 101) $fatal(1, "Space or MIDI velocity %d", dut.velocity);
		send_note(8'hB0,64,127);
		send_note(8'h90,69,0);
		#20ms;
		play_key(10'h029);
		#30ms;
		if (!dut.sustain || !(|dut.gates) || dut.velocity != 101) $fatal(1, "MIDI pedal lost");
		play_key(10'h229);
		#30ms;
		send_note(8'hB0,64,0);
		#15ms;
		if (!dut.sustain || !(|dut.gates)) $fatal(1, "Space lost");
		play_key(10'h029);
		#40ms;
		if (dut.sustain || (|dut.gates)) $fatal(1, "Pedal stuck");
		play_key(10'h235);
		#20ms;
		status[22] = 1;
		#30ms;
		check_silence("Panel releases notes");
		play_key(10'h035);
		tap(9'h006);
		tap(9'h055);
		if (!dut.board.locks[0]) $fatal(1, "Panel protect");
		tap(9'h04E);
		if (dut.board.locks[0]) $fatal(1, "Panel unprotect");
		$display("PASS: Editor keyboard, velocity, both sustain orders, Panel and protection");
	endtask

	task automatic tap(input logic [8:0] key);
		play_key({1'b1, key});
		#60ms;
		play_key({1'b0, key});
		#100ms;
	endtask

	task automatic check_name();
		int failures;
		logic [7:0] param_before;
		failures = 0;
		tap('h05); // F1 Edit
		for (int i = 0; i < 2; i++) begin
			bit esc;
			esc = i == 1;
			tap('h03); // F5 Name
			#380ms;
			if (!dut.naming || !dut.sw_ed[36] || !dut.lcd_blink)
				$fatal(1, "Name did not open");
			play_key(esc ? 10'h221 : 10'h232); // C or B
			#25ms;
			play_key(esc ? 10'h021 : 10'h032);
			tap(esc ? 'h76 : 'h5a); // Esc or Enter while typing drains
			#300ms;
			param_before = dut.board.ram['h10a3];
			$display("Name exit %s naming=%b switches=%h blink=%b parameter=%0d name=%c",
				esc ? "Esc" : "Enter", dut.naming, dut.sw_ed, dut.lcd_blink,
				param_before, dut.board.ram['h1091]);
			if (dut.naming || dut.card_open || |dut.sw_ed || dut.lcd_blink ||
			    dut.board.ram['h10a1] != 1 || param_before == 31 ||
			    dut.board.ram['h10a4] == 3 || dut.board.ram['h10ae] != 0 ||
			    dut.board.iram['h19] != 0 ||
			    dut.board.ram['h1091] != (esc ? "C" : "B") || dut.board.ram[118] != "A")
				failures++;
			tap('h174); // right
			#220ms;
			if (dut.board.ram['h10a3] == param_before || dut.lcd_blink)
				$fatal(1, "No parameter navigation after Name");
			play_key(10'h235); // Y
			#40ms;
			if (dut.egs.gate == 0) $fatal(1, "No note after Name");
			play_key(10'h035);
			#50ms;
			if (|dut.egs.gate) $fatal(1, "Stuck note after Name");
		end
		if (failures != 0) $fatal(1, "%0d Name exits failed", failures);
		$display("PASS: Name Enter and Esc, navigation and notes");
	endtask

	// Battery memory and cartridge through DX7.sv: both files are there
	// from the start, with a remembered startup bank that must win over
	// the voices in the battery memory.
	task automatic check_memory();
		logic [7:0] rom3 [4104];
		int fd, n;
		for (int i = 0; i < 8192; i++)
			if (dut.board.ram[i] !== dut.nvram.mem[i])
				$fatal(1, "RAM and its copy start differently at %0d", i);
		fd = $fopen("rom/DX7-ROM3A.syx", "rb");
		n = $fread(rom3, fd);
		$fclose(fd);
		if (n != 4104) $fatal(1, "ROM3A: %0d bytes", n);
		for (int i = 0; i < 8192; i++) dut.hps_io.files.data[0][i] = 8'h00;
		for (int i = 0; i < 4096; i++) dut.hps_io.files.data[0][i] = 8'h41;
		dut.hps_io.files.data[0]['h109D] = 8'd4;         // voice 5
		dut.hps_io.files.data[0]['h1328] = 8'd7;         // bend range
		dut.hps_io.files.data[0]['h1573] = 8'd3;         // MIDI channel 4
		for (int i = 0; i < 9; i++)
			dut.hps_io.files.data[0][6144 + i] =
				8'(72'h44_58_37_4E_56_52_41_4D_01 >> (8 * (8 - i)));
		for (int i = 0; i < 4104; i++) dut.hps_io.files.data[1][i] = rom3[i];
		if (dut.hps_io.status_menumask != 16'd3) $fatal(1, "Cartridge switches not greyed out");
		status[0] = 1;                       // as MiSTer does at launch
		reset = 0;
		send_bank(4104);                     // FC2 precedes the SC0 battery mount
		fork
			begin
				dut.hps_io.files.mount(0, 8192);
				dut.hps_io.files.mount(1, 4104);
			end
		join_none
		repeat (60) @(negedge clk);
		if (!dut.nv_busy || !dut.reset) $fatal(1, "CPU not held in reset");
		load_rom(0);
		load_rom(1);
		#1ms;
		status[12] = 1;                      // the saved options come late
		status[0] = 0;
		repeat (4) @(negedge clk);
		wait (!dut.nv_busy && !dut.bank_busy);
		#10us;
		if (dut.reset || !dut.cart_in) $fatal(1, "Not running, or no cartridge");
		if (dut.hps_io.status_menumask != 16'd2) $fatal(1, "Write protect greyed out, or A/B not");
		for (int i = 0; i < 4096; i++)
			if (dut.board.ram[i] !== bank[6 + i] ||
			    dut.nvram.mem[i] !== bank[6 + i])
				$fatal(1, "Startup bank lost at %0d", i);
		if ($test$plusargs("bank_only")) begin
			if (dut.board.ram['h109D] != 4 || dut.board.ram['h1328] != 7)
				$fatal(1, "Battery settings lost during bank restore");
			$display("PASS: bank before battery mount preserves settings and restores Last bank");
			return;
		end
		#1900ms;
		if (dut.board.ram['h109D] != 4 || dut.board.ram['h1328] != 7 ||
		    dut.board.ram['h1573] != 3 || dut.board.ram['h1091] != bank[6+4*128+118])
			$fatal(1, "Battery memory not used: voice %0d, bend %0d, channel %0d",
				dut.board.ram['h109D], dut.board.ram['h1328], dut.board.ram['h1573]);
		if (!dut.cart_prot || dut.board.locks != 2 || !dut.board.sys_info) $fatal(1, "Default locks/SysEx");
		status[22] = 1;
		tap(9'h083);                         // F7 = MEMORY SELECT CARTRIDGE
		tap(9'h01E);                         // 2
		if (dut.board.ram['h10AF] == 0 || dut.board.ram['h109D] != 1 ||
		    dut.board.ram['h1091] != rom3[6 + 128 + 118])
			$fatal(1, "Cartridge voice 2 did not load");
		// Store it as cartridge voice 3: protected first, then not
		if (!dut.cart_prot) $fatal(1, "Not protected");
		status[19] = 1;
		#1us;
		if (dut.cart_prot || dut.board.locks != 0) $fatal(1, "OSD cartridge unlock failed");
		tap(9'h083);
		tap(9'h01E);
		play_key(10'h205);                   // hold F1 = STORE
		#60ms;
		tap(9'h026);                         // 3
		play_key(10'h005);
		#300ms;
		for (int i = 0; i < 128; i++)
			if (dut.cart.mem[256 + i] !== rom3[6 + 128 + i])
				$fatal(1, "Cartridge voice 3 not stored at %0d", i);
		#1100ms;
		for (int i = 0; i < 128; i++)
			if (dut.hps_io.files.data[1][6 + 256 + i] !== rom3[6 + 128 + i])
				$fatal(1, "Cartridge file not saved at %0d", i);
		if (dut.hps_io.files.data[0]['h109D] != 4 && dut.hps_io.files.writes[0] == 0)
			$fatal(1, "Battery memory file not saved");
		for (int i = 0; i < 4096; i++)
			if (dut.hps_io.files.data[0][i] !== bank[6 + i])
				$fatal(1, "Battery memory file: voice byte %0d", i);
		$display("PASS: battery memory, startup bank and cartridge through DX7.sv");
	endtask

	initial begin
		int fd, n;
		if ($test$plusargs("volume_boost")) begin
			check_volume_boost();
			$finish;
		end
		fd = $fopen("rom/DX7-V1-8/DX7-V1-8.OBJ", "rb");
		n = $fread(firmware, fd);
		$fclose(fd);
		if (n != 16384) $fatal(1, "main firmware: expected 16384 bytes, got %0d", n);
		fd = $fopen("rom/dx7/hd6805s1p-a33.ic13", "rb");
		n = $fread(sub_rom, fd);
		$fclose(fd);
		if (n != 2048) $fatal(1, "sub firmware: expected 2048 bytes, got %0d", n);
		fd = $fopen("rom/DX7-ROM1A.syx", "rb");
		n = $fread(bank, fd);
		$fclose(fd);
		if (n != 4104) $fatal(1, "ROM1A: expected 4104 bytes, got %0d", n);

		@(negedge clk);
		if ($test$plusargs("memory")) begin
			check_memory();
			$finish;
		end
		if ($test$plusargs("startup_bank")) status[0] = 1;
		reset = 0;
		if (!$test$plusargs("startup_bank")) begin
			load_rom(0);
			load_rom(1);
		end
		if ($test$plusargs("startup_bank")) begin
			// At launch MiSTer sets the reset bit, sends the last bank, loads
			// the saved options, sends the ROMs and then releases the reset.
			send_bank(4104);
			expect_no_import();
			status[0] = 0;              // Autoload = Battery
			expect_no_import();
			status[12] = 1;
			expect_no_import();         // changing it does not bring the bank back
			status[12] = 0;
			// A rejected startup file matters only with Last bank selected.
			status[0] = 1;
			send_bank(4103);
			expect_no_import();
			status[0] = 0;
			expect_no_import();
			status[0] = 1;
			send_bank(4103);
			status[12] = 1;
			status[0] = 0;
			expect_no_import(1);
			status[12] = 0;
			send_bank(4104);
			expect_import("Clear startup warning", 1);
			// Files picked in the OSD load regardless of Autoload
			send_bank(4103);             // truncated
			expect_no_import(1);
			send_bank(4105);             // trailing byte
			expect_no_import(1);
			send_bank(4104, 6);          // bad checksum
			expect_no_import(1);
			send_bank(4104, 3);          // wrong format
			expect_no_import(1);
			send_raw(4095);
			expect_no_import(1);
			send_raw(5000);
			expect_no_import(1);
			send_raw(4096, 100);         // not voice data
			expect_no_import(1);
			send_bank(4104);
			expect_import("Picked .syx", 1);
			send_raw(4096);
			expect_import("Picked raw dump", 1);
			send_raw(8192);
			expect_import("Picked two-bank dump", 1);
			$display("PASS: picked banks load at once, bad files change nothing");
			status = 128'd1;             // launch, with Autoload = Last bank
			send_bank(4104);
			expect_no_import();
			status[12] = 1;
			expect_no_import();
			load_rom(0);
			load_rom(1);
			expect_no_import();
			status[0] = 0;
			expect_import("Bank sent at launch", 0);
			$display("PASS: the last bank goes in when MiSTer releases the reset");
			if ($test$plusargs("bank_only")) $finish;
			#1800ms;
			if (dut.ops.areg[0] != 8'hAF)
				$fatal(1, "Firmware did not activate BRASS 1 from the startup bank");
			$display("PASS: Yamaha firmware booted with BRASS 1 active");
			$finish;
		end
		for (int i = 0; i < 4096; i++) dut.board.ram[i] = bank[i + 6];
		for (int i = 0; i < 128; i++) begin
			// Keep ROM1A BRASS 2 for the wheel test.
			if (!$test$plusargs("wheel")) dut.board.ram[i + 128] = bank[i + 6];
			dut.board.ram[i] = 0;
		end
		// Slot 1: algorithm 32, only operator 1 audible, 1.00 ratio.
		for (int i = 0; i < 6; i++) begin
			for (int j = 0; j < 4; j++) dut.board.ram[i * 17 + j] = 99;
			for (int j = 4; j < 7; j++) dut.board.ram[i * 17 + j] = 99;
			dut.board.ram[i * 17 + 12] = 8'd56; // detune 7, rate scaling 0
			dut.board.ram[i * 17 + 15] = 8'd2;  // coarse 1, ratio mode
		end
		dut.board.ram[5 * 17 + 14] = 99;
		for (int i = 102; i < 106; i++) dut.board.ram[i] = 99;
		for (int i = 106; i < 110; i++) dut.board.ram[i] = 50;
		dut.board.ram[110] = 31;
		dut.board.ram[111] = 8'd8; // oscillator key sync
		if ($test$plusargs("levels")) dut.board.ram[5 * 17 + 13] = 3; // AMS
		if ($test$plusargs("wheel") || $test$plusargs("levels")) begin
			// Use ROM1A BRASS 2 LFO settings on the single audible sine.
			for (int i = 112; i <= 116; i++) dut.board.ram[i] = bank[6+128+i];
		end
		dut.board.ram[117] = 24;   // no transpose
		for (int i = 118; i < 128; i++) dut.board.ram[i] = " ";
		dut.board.ram[118] = "A";
		dut.board.ram[119] = "4";
		if ($test$plusargs("picked_bank"))
			for (int i = 0; i < 128; i++) dut.board.ram[128+i] = dut.board.ram[i];
		#1750ms;
	if (dut.ops.areg[0] != 8'hF8 || !dut.midi_rx)
		$fatal(1, "Firmware did not activate the test patch or MIDI RX is low");
		$display("Firmware booted with the test patch");
		if ($test$plusargs("name")) begin
			check_name();
			$finish;
		end
		if ($test$plusargs("picked_bank")) begin
			// Start on slot 02 of a different bank. No keyboard input.
			send_byte(8'hC0);
			send_byte(1);
			#50ms;
			if (dut.board.ram['h109D] != 1 || dut.ops.areg[0] != 8'hF8)
				$fatal(1, "Program change failed");
			send_bank(4103);
			#1ms;
			if (!dut.bank_error || dut.board.ram['h109D] != 1) $fatal(1, "Rejected bank changed selection");
			send_bank(4104);
			expect_import("Manual import", 0);
			#1800ms;
			if (dut.board.ram['h109D] != 0 || dut.board.ram['h10AF] != 0 || dut.ops.areg[0] != 8'hAF)
				$fatal(1, "Slot 01 not active");
			for (int i = 0; i < 10; i++)
				if (dut.board.ram['h1091+i] != bank[124+i]) $fatal(1, "Wrong edit buffer");
			if (dut.editor.atr[120] != 8'h33 || dut.editor.atr[122] != 8'h13)
				$fatal(1, "Missing loaded marker or cursor");
			send_note(8'h90, 60, 101);
			#40ms;
			if (!(|dut.egs.gate) || audio_l == 0 || dut.velocity != 101) $fatal(1, "First MIDI note silent");
			$display("PASS: first MIDI note uses new internal slot 01");
			$finish;
		end
		if ($test$plusargs("midi_file")) begin
			check_midi_file();
			$finish;
		end
		if ($test$plusargs("play")) begin
			check_play();
			$finish;
		end

		check_silence("idle");
		if ($test$plusargs("user_io")) begin
			check_user_io();
			$finish;
		end
		if ($test$plusargs("dac")) begin
			check_dac();
			$finish;
		end
		send_note(8'h91, 69, 100);
		#5ms;
		check_silence("other MIDI channel");
		send_note(8'h90, 69, 100);
		#5ms;
		check_pitch("MIDI A4", 440.0);
		if ($test$plusargs("levels")) begin
			check_levels(2);
			check_levels(6);
			check_levels(4);
			send_note(8'h80, 69, 0);
			#20ms;
			check_silence("Controller release");
			$display("PASS: foot, pressure and breath amplitude and EG bias");
			$finish;
		end
		if ($test$plusargs("wheel")) begin
			send_note(8'hB1, 1, 127);
			#10ms;
			if (dut.board.ram['h1337] != 0) $fatal(1, "Accepted channel 2 CC1");
			vibrato(0, 127, 1);
			vibrato(0, 0, 0);
			vibrato(2, 127, 1);
			vibrato(2, 0, 0);
			status[17] = 1;
			status[16] = 1; // capture one 480p frame
			send_note(8'hB0, 4, 9);
			send_note(8'hB0, 2, 73);
			send_byte(8'hD0);
			send_byte(105);
			vibrato(0, 100, 1);
			if (dut.play_display.bend != 64 || dut.play_display.wheel != 100 ||
			    dut.play_display.foot != 9 || dut.play_display.breath != 73 ||
			    dut.play_display.pressure != 105) $fatal(1, "Play controller readouts");
			send_note(8'hB0, 4, 0);
			send_note(8'hB0, 1, 0);
			vibrato(6, 127, 1);
			vibrato(6, 0, 0);
			send_note(8'hB0, 64, 127);
			#10ms;
			send_note(8'h80, 69, 0);
			#20ms;
			if (!dut.play_display.sustain || dut.egs.gate == 0) $fatal(1, "CC64 hold");
			check_pitch("Sustained A4", 440.0);
			send_note(8'hB0, 64, 0);
			#20ms;
			if (dut.play_display.sustain || dut.egs.gate != 0) $fatal(1, "CC64 release");
			check_silence("Pedal up");
			send_note(8'h90, 69, 100);
			#10ms;
			send_note(8'h80, 69, 0);
			#15ms;
			check_silence("Normal release");
			send_byte(8'hC0);
			send_byte(1);
			#40ms;
			send_note(8'h90, 69, 100);
			#50ms;
			if (dut.board.ram['h109D] != 1 || dut.egs.gate == 0 || dut.egs.pitch_mod != 0)
				$fatal(1, "Expected BRASS 2 with no automatic vibrato");
			send_note(8'hB0, 1, 127);
			#20ms;
			capture_play("sim/out/midi/play.ppm");
			begin
				int lo, hi;
				lo = 2048; hi = -2048;
				repeat (250) begin
					#1ms;
					if (32'(dut.egs.pitch_mod) < lo) lo = 32'(dut.egs.pitch_mod);
					if (32'(dut.egs.pitch_mod) > hi) hi = 32'(dut.egs.pitch_mod);
				end
				$display("BRASS 2 CC1 127 pitch %0d..%0d", lo, hi);
				if (lo >= 0 || hi <= 0) $fatal(1, "No BRASS 2 vibrato");
			end
			$display("PASS: MIDI wheel, foot, channel pressure and sustain");
			$finish;
		end
		if ($test$plusargs("bend")) begin
			check_bend();
			$finish;
		end
		send_note(8'h80, 69, 64);
		#15ms;
		check_silence("MIDI Note Off");
		send_note(8'h90, 81, 100);
		#5ms;
		check_pitch("MIDI A5", 880.0);
		send_note(8'h90, 81, 0);
		#15ms;
		check_silence("MIDI Note On at zero velocity");

		@(negedge clk);
		send_byte(8'hC0);
		send_byte(1);
		#40ms;
	if (dut.ops.areg[0] != 8'hAF) $fatal(1, "MIDI did not select BRASS 1");
		send_note(8'h90, 60, 100);
		#5ms;
		for (int i = 0; i < 128; i++) begin
			@(negedge clk);
			while (!dut.ops.sample_stb) @(negedge clk);
			if (audio_l != 0) break;
			if (i == 127) $fatal(1, "BRASS 1 produced no audio");
		end
		send_note(8'h80, 60, 64);
		#15ms;
		// BRASS 1's own release (R4 about 70) is still under way here.
		for (int i = 0; i < 128; i++) begin
			@(negedge clk);
			while (!dut.ops.sample_stb) @(negedge clk);
			if (audio_l != 0) break;
			if (i == 127) $fatal(1, "BRASS 1 release ended too soon");
		end
		#600ms;
		check_silence("BRASS 1 release");

		// Voice 3: the test patch with operator 1 at a fixed 1000 Hz
		// (coarse 3, fine 0), whatever the key.
		for (int i = 0; i < 128; i++) dut.board.ram[i + 256] = dut.board.ram[i];
		dut.board.ram[256 + 5 * 17 + 15] = 8'd7;
		@(negedge clk);
		send_byte(8'hC0);
		send_byte(2);
		#40ms;
		send_note(8'h90, 50, 100);
		#5ms;
		check_pitch("Fixed 1000 Hz", 1000.24);
		send_note(8'h80, 50, 64);
		#15ms;
		check_silence("Fixed 1000 Hz release");
		$display("MIDI audio: pitch, release, channel filter, BRASS 1 and fixed frequency passed");
		$finish;
	end

	initial begin
		if ($test$plusargs("name")) #2s;
		if ($test$plusargs("wheel")) #1s;
		if ($test$plusargs("memory")) #3s;
		#4s;
		$fatal(1, "MIDI audio test timed out");
	end
endmodule
