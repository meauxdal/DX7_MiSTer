// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later

// Import one Yamaha DX7 32-voice bulk dump. Stage the packed voices so an
// incomplete or corrupt transfer cannot change internal voice RAM.
module dx7_boot_bank (
	input  logic        clk,
	input  logic        enabled,
	input  logic        hold,       // wait with the copy (RAM being loaded)
	input  logic        dl,
	input  logic        wr,
	input  logic [26:0] addr,
	input  logic [7:0]  data,
	output logic        busy,
	output logic        ram_we,
	output logic [11:0] ram_addr,
	output logic [7:0]  ram_data
);
	typedef enum logic [1:0] {IDLE, RECEIVE, PREFETCH, COPY} state_t;
	state_t state = IDLE;
	logic        valid;
	logic [12:0] received;
	logic [6:0]  sum;
	logic [11:0] copy_addr;

	wire payload = received >= 13'd6 && received < 13'd4102;
	wire [11:0] payload_addr = received[11:0] - 12'd6;
	wire [11:0] read_addr = state == COPY ? copy_addr + 12'd1 : 12'd0;
	(* ramstyle = "M10K" *) logic [7:0] bank [4096];

	assign busy = state == PREFETCH || state == COPY;
	assign ram_we = state == COPY;
	assign ram_addr = copy_addr;

	always_ff @(posedge clk) begin
		if (state == RECEIVE && valid && dl && wr && payload)
			bank[payload_addr] <= data;
		ram_data <= bank[read_addr];
	end

	always_ff @(posedge clk) begin
		case (state)
			IDLE: if (dl) begin
				state <= RECEIVE;
				valid <= enabled;
				received <= 0;
				sum <= 0;
			end
			RECEIVE: if (!dl) begin
				state <= valid && enabled && received == 13'd4104 ? PREFETCH : IDLE;
				copy_addr <= 0;
			end else if (wr) begin
				if (addr != {14'd0, received} || received >= 13'd4104)
					valid <= 0;
				else
					received <= received + 13'd1;

				case (received)
					13'd0: if (data != 8'hF0) valid <= 0;
					13'd1: if (data != 8'h43) valid <= 0;
					13'd2: if (data[7:4] != 4'd0) valid <= 0;
					13'd3: if (data != 8'h09) valid <= 0;
					13'd4: if (data != 8'h20) valid <= 0;
					13'd5: if (data != 8'h00) valid <= 0;
					13'd4102: if (data[7] || sum + data[6:0] != 7'd0) valid <= 0;
					13'd4103: if (data != 8'hF7) valid <= 0;
					default: begin
						if (data[7]) valid <= 0;
						sum <= sum + data[6:0];
					end
				endcase
			end
			PREFETCH: if (!hold) state <= COPY;
			COPY: begin
				copy_addr <= copy_addr + 12'd1;
				if (&copy_addr) state <= IDLE;
			end
		endcase
	end
endmodule
