// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_cart.sv - the voice cartridge at $4000-$4FFF, 32 packed voices, from
// an image file (hps_io SD slot, 512-byte sectors). What the DX7 writes to
// it goes back to the file.
//
//   4104 bytes   a 32-voice bulk dump (.syx). It stays a valid one: the
//                checksum is worked out again when it is saved.
//   4096 bytes   the memory as it is
//   8192 bytes   a ROM cartridge with an A/B switch. Its dump has bank B
//                first (seen in one of Yamaha's Voice ROM 2).
//
// Any other size, or a .syx that does not start like a bulk dump, counts as
// no cartridge. While a file is read the cartridge is out of its slot, so
// the firmware sees the same as with a real one.
//
// protect is the switch on a RAM cartridge; a read-only file is always
// protected. The firmware reads both signals through the PPI. Real RAM
// cartridges are EEPROMs that need some time per byte; the firmware waits
// for each byte to read back, which here it does at once.

module dx7_cart #(
	parameter MS = 50000,                    // clk per millisecond
	parameter DELAY = 1000                   // ms from a write to saving
) (
	input  logic        clk,

	input  logic        img_mounted,
	input  logic        img_readonly,
	input  logic [63:0] img_size,
	output logic [31:0] sd_lba,
	output logic        sd_rd = 1'b0,
	output logic        sd_wr = 1'b0,
	input  logic        sd_ack,
	input  logic [8:0]  sd_buff_addr,
	input  logic [7:0]  sd_buff_dout,
	output logic [7:0]  sd_buff_din,
	input  logic        sd_buff_wr,

	input  logic        flush,               // save now (the OSD opening)
	input  logic        protect,
	input  logic        bank_b,

	output logic        inserted = 1'b0,
	output logic        protected_o,
	output logic        has_protect,         // the switches do something:
	output logic        has_ab,              // for the OSD

	// CPU; data the clk after the address
	input  logic [11:0] a,
	input  logic        we,
	input  logic [7:0]  d,
	output logic [7:0]  q,

	// second read port for the on-screen editor
	input  logic [11:0] ed_a,
	output logic [7:0]  ed_q
);
	typedef enum logic [1:0] {IDLE, LOAD, SUM, SAVE} state_t;
	state_t state = IDLE;
	logic        mounted = 0, readonly = 0, syx = 0, dual = 0, bad = 0;
	logic        mount_q = 0, flush_q = 0, ack_q = 0, asked = 0, bank = 0;
	logic [8:0]  dirty = '0;                 // changed since the last save
	logic [8:0]  todo = '0;                  // sectors of this save
	logic [3:0]  sector = '0;
	logic [3:0]  channel = '0;               // from the dump's header
	logic [$clog2(MS)-1:0] div = '0;
	logic [13:0] left = '0;
	logic        due = 0;
	logic [12:0] count = '0;
	logic [6:0]  sum = '0;

	assign protected_o = protect | readonly;
	assign has_protect = mounted && !readonly;
	assign has_ab      = mounted && dual;
	// the second half of a dual dump is bank A
	assign sd_lba = 32'(sector) + (dual && !bank ? 32'd8 : 32'd0);

	// -------------------------------------------------------- memory
	// place of a file byte in the memory: six bytes of header in a .syx
	wire [12:0] pos  = {sector, sd_buff_addr};
	wire [12:0] body = syx ? pos - 13'd6 : pos;
	wire        in_body = body < 13'd4096;

	wire ld_we  = state == LOAD && sd_ack && sd_buff_wr && in_body;
	wire cpu_we = we && inserted && !protected_o;
	wire        mem_we = ld_we | cpu_we;
	wire [11:0] mem_a  = ld_we ? body[11:0] : a;
	wire [7:0]  mem_d  = ld_we ? sd_buff_dout : d;

	(* ramstyle = "M10K" *) logic [7:0] mem [4096];      // CPU
	(* ramstyle = "M10K" *) logic [7:0] mem_ed [4096];   // editor
	(* ramstyle = "M10K" *) logic [7:0] mem_sd [4096];   // saving
	// synthesis translate_off
	initial for (int i = 0; i < 4096; i++) begin
		mem[i] = 8'h00;
		mem_ed[i] = 8'h00;
		mem_sd[i] = 8'h00;
	end
	// synthesis translate_on
	logic [7:0] sd_q;
	always @(posedge clk) begin
		if (mem_we) mem[mem_a] <= mem_d;
		q <= mem[a];
	end
	always @(posedge clk) begin
		if (mem_we) mem_ed[mem_a] <= mem_d;
		ed_q <= mem_ed[ed_a];
	end
	always @(posedge clk) begin
		if (mem_we) mem_sd[mem_a] <= mem_d;
		sd_q <= mem_sd[state == SUM ? count[11:0] : body[11:0]];
	end

	// --------------------------------------------- file bytes to save
	logic [12:0] pos_q;
	logic [7:0]  frame;
	always_ff @(posedge clk) pos_q <= pos;
	always_comb
		case (pos_q)
			13'd0:    frame = 8'hF0;
			13'd1:    frame = 8'h43;
			13'd2:    frame = {4'd0, channel};
			13'd3:    frame = 8'h09;
			13'd4:    frame = 8'h20;
			13'd5:    frame = 8'h00;
			13'd4102: frame = {1'b0, 7'd0 - sum};
			13'd4103: frame = 8'hF7;
			default:  frame = {1'b0, sd_q[6:0]};
		endcase
	assign sd_buff_din = syx ? frame : sd_q;

	// ------------------------------------------------------ sequence
	wire tick  = div == MS - 1;
	wire start = !mount_q && img_mounted;
	wire done  = ack_q && !sd_ack;
	wire size_syx  = img_size == 64'd4104;
	wire size_dual = img_size == 64'd8192;
	wire usable    = size_syx || size_dual || img_size == 64'd4096;
	wire [3:0]  last  = syx ? 4'd8 : 4'd7;
	wire        change = cpu_we && d != q;
	wire [12:0] at = {1'b0, a} + (syx ? 13'd6 : 13'd0);

	logic [3:0] next;
	always_comb begin
		next = 4'd0;
		for (int i = 8; i >= 0; i--) if (todo[i]) next = 4'(i);
	end

	always_ff @(posedge clk) begin
		mount_q <= img_mounted;
		flush_q <= flush;
		ack_q   <= sd_ack;
		div     <= tick ? '0 : div + 1'd1;

		if (tick && left != 0) begin
			left <= left - 1'd1;
			if (left == 14'd1) due <= 1'b1;
		end
		if (flush && !flush_q && dirty != 0) due <= 1'b1;

		if (sd_ack) begin
			sd_rd <= 1'b0;
			sd_wr <= 1'b0;
		end

		case (state)
			IDLE: begin
				count <= '0;
				sum   <= '0;
				if (due) begin
					due   <= 1'b0;
					left  <= '0;
					todo  <= dirty;
					dirty <= '0;
					state <= dirty != 0 ? SUM : IDLE;
				end else if (mounted && dual && bank != bank_b) begin
					// the switch: whatever is not saved yet goes first
					if (dirty != 0) due <= 1'b1;
					else begin
						bank     <= bank_b;
						inserted <= 1'b0;
						sector   <= '0;
						sd_rd    <= 1'b1;
						state    <= LOAD;
					end
				end
			end

			// sum of the voice bytes; sd_q belongs to the last count
			SUM: begin
				count <= count + 1'd1;
				if (count != 0) sum <= sum + sd_q[6:0];
				if (count == 13'd4096) state <= SAVE;
			end

			SAVE: if (!asked) begin
				if (todo == 0) state <= IDLE;
				else begin
					sector <= next;
					todo[next] <= 1'b0;
					sd_wr <= 1'b1;
					asked <= 1'b1;
				end
			end else if (done) asked <= 1'b0;

			LOAD: begin
				if (sd_ack && sd_buff_wr && syx) case (pos)
					13'd0: if (sd_buff_dout != 8'hF0) bad <= 1'b1;
					13'd1: if (sd_buff_dout != 8'h43) bad <= 1'b1;
					13'd2: begin
						channel <= sd_buff_dout[3:0];
						if (sd_buff_dout[7:4] != 0) bad <= 1'b1;
					end
					13'd3: if (sd_buff_dout != 8'h09) bad <= 1'b1;
					13'd4: if (sd_buff_dout != 8'h20) bad <= 1'b1;
					13'd5: if (sd_buff_dout != 8'h00) bad <= 1'b1;
					default: ;
				endcase
				if (done) begin
					if (sector == last) begin
						inserted <= !bad;
						mounted  <= !bad;
						state    <= IDLE;
					end else begin
						sector <= sector + 1'd1;
						sd_rd  <= 1'b1;
					end
				end
			end
		endcase

		// Last, so that no write is lost. One during a save leads to another
		// save, with a new checksum.
		if (change) begin
			dirty[at[12:9]] <= 1'b1;
			if (syx) dirty[8] <= 1'b1;           // the checksum
			if (left == 0) left <= 14'(DELAY);
		end

		// another file, or none: see dx7_nvram.sv
		if (start) begin
			mounted  <= usable;
			inserted <= 1'b0;
			readonly <= img_readonly;
			syx      <= size_syx;
			dual     <= size_dual;
			bank     <= bank_b;
			bad      <= 1'b0;
			asked    <= 1'b0;
			dirty    <= '0;
			due      <= 1'b0;
			left     <= '0;
			sector   <= '0;
			sd_wr    <= 1'b0;
			sd_rd    <= usable;
			state    <= usable ? LOAD : IDLE;
		end
	end
endmodule
