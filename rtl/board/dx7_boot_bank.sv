// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_boot_bank.sv - loads a file with 32 voices into the internal voice
// RAM:
//
//   4104 bytes   a Yamaha 32-voice bulk dump (.syx) with a good checksum
//   4096 bytes   the packed voices as they are (raw)
//   8192 bytes   raw, a two-bank cartridge: bank A, the second half
//
// The voices are staged, so that an incomplete or corrupt file changes
// nothing. A file that arrives while launch is high waits for its end and
// then counts only if reload is set; any other file goes in at once.
module dx7_boot_bank (
	input  logic        clk,
	input  logic        launch,     // MiSTer is starting the core
	input  logic        reload,     // use the file that came at launch
	input  logic        hold,       // wait with the copy (RAM being loaded)
	input  logic        dl,
	input  logic        raw,
	input  logic        wr,
	input  logic [26:0] addr,
	input  logic [7:0]  data,
	output logic        rejected,
	output logic        busy,
	output logic        ram_we,
	output logic [12:0] ram_addr,
	output logic [7:0]  ram_data
);
	typedef enum logic [2:0] {IDLE, RECEIVE, READY, PREFETCH, COPY, SELECT_FIRST} state_t;
	state_t state = IDLE;
	logic        valid, is_raw, at_launch;
	logic [13:0] received;
	logic [6:0]  sum;
	logic [11:0] copy_addr;
	logic [7:0] bank_q;

	wire [13:0] limit = is_raw ? 14'd8192 : 14'd4104;
	wire complete = received == limit || (is_raw && received == 14'd4096);
	wire payload = is_raw || (received >= 14'd6 && received < 14'd4102);
	// the second half of a raw file overwrites the first
	wire [11:0] payload_addr = received[11:0] - (is_raw ? 12'd0 : 12'd6);
	wire [11:0] read_addr = state == COPY ? copy_addr + 12'd1 : 12'd0;
	(* ramstyle = "M10K" *) logic [7:0] bank [4096];

	// Wait for saved options before reporting a bad startup file.
	assign rejected = state == READY && !dl && !launch && (!at_launch || reload)
	                  && !(valid && complete);
	assign busy = state == PREFETCH || state == COPY || state == SELECT_FIRST;
	assign ram_we = state == COPY || state == SELECT_FIRST;
	assign ram_data = state == COPY ? bank_q : 8'd0;
	// Manual loads only. v1.8 otherwise restores the prior program or
	// modified edit buffer on reset. Preserve Last bank startup selection.
	always_comb begin
		ram_addr = {1'b0, copy_addr};
		if (state == SELECT_FIRST) case (copy_addr[2:0])
			0: ram_addr = 13'h109D; // program
			1: ram_addr = 13'h10A1; // play mode
			2: ram_addr = 13'h10A4; // internal selection
			3: ram_addr = 13'h10A5; // unmodified
			default: ram_addr = 13'h10AF; // internal source
		endcase
	end

	always_ff @(posedge clk) begin
		if (state == RECEIVE && valid && dl && wr && payload)
			bank[payload_addr] <= data;
		bank_q <= bank[read_addr];
	end

	always_ff @(posedge clk) begin
		case (state)
			IDLE, READY: if (dl) begin
				state <= RECEIVE;
				valid <= 1'b1;
				is_raw <= raw;
				at_launch <= launch;
				received <= 0;
				sum <= 0;
			end else if (state == READY && !launch) begin
				state <= valid && complete && (!at_launch || reload) ? PREFETCH : IDLE;
				copy_addr <= 0;
			end
			RECEIVE: if (!dl)
				state <= READY;
			else if (wr) begin
				if (addr != {13'd0, received} || received >= limit)
					valid <= 0;
				else
					received <= received + 14'd1;

				if (is_raw) begin
					if (data[7]) valid <= 0;
				end else case (received)
					14'd0: if (data != 8'hF0) valid <= 0;
					14'd1: if (data != 8'h43) valid <= 0;
					14'd2: if (data[7:4] != 4'd0) valid <= 0;
					14'd3: if (data != 8'h09) valid <= 0;
					14'd4: if (data != 8'h20) valid <= 0;
					14'd5: if (data != 8'h00) valid <= 0;
					14'd4102: if (data[7] || sum + data[6:0] != 7'd0) valid <= 0;
					14'd4103: if (data != 8'hF7) valid <= 0;
					default: begin
						if (data[7]) valid <= 0;
						sum <= sum + data[6:0];
					end
				endcase
			end
			PREFETCH: if (!hold) state <= COPY;
			COPY: begin
				copy_addr <= copy_addr + 12'd1;
				if (&copy_addr) state <= at_launch ? IDLE : SELECT_FIRST;
			end
			SELECT_FIRST: begin
				copy_addr <= copy_addr + 12'd1;
				if (copy_addr == 4) state <= IDLE;
			end
			default: state <= IDLE;
		endcase
	end
endmodule
