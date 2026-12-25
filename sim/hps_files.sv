// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// hps_files.sv - MiSTer's side of two SD slots, for simulation: files in
// memory, the byte timing of sys/hps_io.sv and Main_MiSTer's rules. A file
// never grows: writes past its end are cut off.

module hps_files (
	input  logic        clk,
	output logic [1:0]  img_mounted = '0,
	output logic        img_readonly = 0,
	output logic [63:0] img_size = '0,
	input  logic [31:0] sd_lba [2],
	input  logic [1:0]  sd_rd,
	input  logic [1:0]  sd_wr,
	output logic [1:0]  sd_ack = '0,
	output logic [13:0] sd_buff_addr = '0,
	output logic [7:0]  sd_buff_dout = '0,
	input  logic [7:0]  sd_buff_din [2],
	output logic        sd_buff_wr = 0
);
	logic [7:0] data [2][16384];
	int size [2] = '{0, 0};
	int reads [2] = '{0, 0};
	int writes [2] = '{0, 0};
	int touched [2] = '{0, 0};       // bit n = sector n was written
	logic paused = 0;                // MiSTer is busy with something else

	task automatic mount(input int slot, input int bytes,
	                     input logic ro = 0);
		wait (sd_ack == 0);
		@(posedge clk);
		size[slot] = bytes;
		img_size <= 64'(bytes);
		img_readonly <= ro;
		repeat (20) @(posedge clk);
		img_mounted[slot] <= 1;
		repeat (20) @(posedge clk);
		img_mounted <= '0;
		repeat (20) @(posedge clk);
	endtask

	always begin
		@(posedge clk);
		for (int s = 0; s < 2; s++) if (!paused && (sd_rd[s] || sd_wr[s])) begin
			logic wr;
			int   at;
			repeat (30) @(posedge clk);
			// the request may have gone while MiSTer was mounting
			if (!(sd_rd[s] || sd_wr[s])) continue;
			wr = sd_wr[s];
			at = int'(sd_lba[s]) * 512;
			sd_buff_addr <= '0;
			sd_ack[s] <= 1;
			repeat (4) @(posedge clk);
			for (int i = 0; i < 512; i++) begin
				if (wr) begin
					// the byte is taken on the strobe that moves the address
					if (at + i < size[s]) data[s][at + i] = sd_buff_din[s];
					sd_buff_addr <= sd_buff_addr + 1'd1;
				end else begin
					sd_buff_dout <= at + i < size[s] ? data[s][at + i] : 8'h00;
					@(posedge clk);
					sd_buff_wr <= 1;
					@(posedge clk);
					sd_buff_wr <= 0;
					@(posedge clk);
					sd_buff_addr <= sd_buff_addr + 1'd1;
				end
				repeat (3) @(posedge clk);
			end
			sd_ack[s] <= 0;
			if (wr) begin
				writes[s]++;
				touched[s] |= 1 << sd_lba[s];
			end else reads[s]++;
			repeat (4) @(posedge clk);
		end
	end
endmodule
