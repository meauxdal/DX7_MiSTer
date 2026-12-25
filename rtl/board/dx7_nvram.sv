// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_nvram.sv - keeps the DX7's battery-backed RAM ($1000-$27FF) in an
// image file (hps_io SD slot, 512-byte sectors).
//
// File: sectors 0-11 are the RAM as the CPU sees it, sector 12 starts with
// MAGIC. The file must have at least those 6656 bytes (MiSTer does not grow
// it). A file without MAGIC is taken as new: the RAM stays as it is and is
// written out. Otherwise the RAM is loaded, with busy holding the CPU in
// reset meanwhile.
//
// Saving: the firmware writes its work area all the time, so only writes
// that change something worth keeping count, and only their sectors are
// written:
//   voices and settings   QUICK ms after the first change
//   edit buffer, voice number, panel state   SLOW ms after it
// flush (the OSD opening) saves at once. A sector that changes while it is
// being saved is saved again.
//
// The RAM itself is in dx7_main.sv. This module follows its writes in a
// copy of its own, so that saving needs no time on the CPU's port. Both
// start with rtl/mem/ram_seed.hex.

module dx7_nvram #(
	parameter MS = 50000,                    // clk per millisecond
	parameter QUICK = 1000,
	parameter SLOW = 10000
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

	input  logic        flush,
	output logic        busy,                // hold the CPU in reset

	// every write to the RAM ($1000 -> 0); changed = to another value
	input  logic        ram_we,
	input  logic        ram_changed,
	input  logic [12:0] ram_a,
	input  logic [7:0]  ram_d,

	// loading the RAM; these writes must come back on ram_we
	output logic        ld_we,
	output logic [12:0] ld_a,
	output logic [7:0]  ld_d
);
	localparam [3:0] LAST = 4'd12;
	localparam [71:0] MAGIC = {"DX7NVRAM", 8'd1};

	typedef enum logic [2:0] {IDLE, CHECK, LOAD, SAVE} state_t;
	state_t state = IDLE;
	logic        mounted = 0, readonly = 0, mount_q = 0, flush_q = 0;
	logic        ack_q = 0, asked = 0, magic_ok = 0;
	logic [12:0] dirty = '0;
	logic [3:0]  sector = '0;
	logic [$clog2(MS)-1:0] div = '0;
	logic [13:0] left = '0;                  // ms until saving, 0 = not set
	logic        due = 0;

	assign busy   = state == CHECK || state == LOAD;
	assign sd_lba = 32'(sector);

	// ------------------------------------------- what is worth saving
	wire quick = ram_a < 13'h1000 ||                         // voices
	             (ram_a >= 13'h10A9 && ram_a <= 13'h10AB) || // mono, porta
	             ram_a == 13'h1311 || ram_a == 13'h1312 ||   // master tune
	             ram_a == 13'h1328 || ram_a == 13'h1329 ||   // pitch bend
	             (ram_a >= 13'h132E && ram_a <= 13'h133C &&
	              !ram_a[0]) ||                              // controllers
	             ram_a == 13'h1573 || ram_a == 13'h157D;     // MIDI ch, time
	wire slow  = (ram_a >= 13'h1000 && ram_a <= 13'h109E) || // edit buffer
	             (ram_a >= 13'h10A1 && ram_a <= 13'h10A8) || // mode, panel
	             ram_a == 13'h10AF;                          // int / cart.
	wire keep  = ram_we && ram_changed && !busy && (quick || slow);

	// ------------------------------------------------------- the copy
	(* ramstyle = "M10K" *) logic [7:0] mem [8192];
	initial $readmemh("rtl/mem/ram_seed.hex", mem);
	logic [7:0] mem_q, tail_q;
	always @(posedge clk) begin
		if (ram_we) mem[ram_a] <= ram_d;
		mem_q <= mem[{sector, sd_buff_addr}];
	end
	always_ff @(posedge clk)
		tail_q <= sd_buff_addr < 9'd9 ?
		          MAGIC[(4'd8 - sd_buff_addr[3:0]) * 8 +: 8] : 8'h00;
	assign sd_buff_din = sector == LAST ? tail_q : mem_q;

	assign ld_we = state == LOAD && sd_ack && sd_buff_wr;
	assign ld_a  = {sector, sd_buff_addr};
	assign ld_d  = sd_buff_dout;

	// ------------------------------------------------------- sequence
	wire tick  = div == MS - 1;
	wire start = !mount_q && img_mounted;
	wire done  = ack_q && !sd_ack;           // transfer finished
	wire usable = img_size >= 64'd6656;

	// the lowest sector to be saved
	logic [3:0] next;
	always_comb begin
		next = 4'd0;
		for (int i = 12; i >= 0; i--) if (dirty[i]) next = 4'(i);
	end

	always_ff @(posedge clk) begin
		mount_q <= img_mounted;
		flush_q <= flush;
		ack_q   <= sd_ack;
		div     <= tick ? '0 : div + 1'd1;

		// first change starts the clock; a quick one can shorten it
		if (keep) begin
			dirty[ram_a[12:9]] <= 1'b1;
			if (quick && (left == 0 || left > 14'(QUICK))) left <= 14'(QUICK);
			else if (left == 0) left <= 14'(SLOW);
		end else if (tick && left != 0) begin
			left <= left - 1'd1;
			if (left == 14'd1) due <= 1'b1;
		end
		if (flush && !flush_q && dirty != 0) due <= 1'b1;

		if (sd_ack) begin
			sd_rd <= 1'b0;
			sd_wr <= 1'b0;
		end

		case (state)
			IDLE: if (due) begin
				due  <= 1'b0;
				left <= '0;
				if (mounted && !readonly && dirty != 0) state <= SAVE;
			end

			SAVE: if (!asked) begin
				if (dirty == 0) state <= IDLE;
				else begin
					sector <= next;
					dirty[next] <= keep && ram_a[12:9] == next;
					sd_wr <= 1'b1;
					asked <= 1'b1;
				end
			end else if (done) asked <= 1'b0;

			CHECK: begin
				if (sd_ack && sd_buff_wr && sd_buff_addr < 9'd9 &&
				    sd_buff_dout != MAGIC[(4'd8 - sd_buff_addr[3:0]) * 8 +: 8])
					magic_ok <= 1'b0;
				if (done) begin
					if (magic_ok) begin
						state  <= LOAD;
						sector <= '0;
						sd_rd  <= 1'b1;
					end else begin
						state <= IDLE;
						dirty <= '1;
						due   <= 1'b1;
					end
				end
			end

			LOAD: if (done) begin
				if (sector == LAST - 1'd1) begin
					state <= IDLE;
					dirty <= '0;
					left  <= '0;
					due   <= 1'b0;
				end else begin
					sector <= sector + 1'd1;
					sd_rd  <= 1'b1;
				end
			end

			default: state <= IDLE;
		endcase

		// Another file, or none. MiSTer does this between transfers, never
		// during one, so a request that was not answered yet is dropped.
		if (start) begin
			mounted  <= usable;
			readonly <= img_readonly;
			magic_ok <= 1'b1;
			asked    <= 1'b0;
			sector   <= LAST;
			sd_wr    <= 1'b0;
			sd_rd    <= usable;
			state    <= usable ? CHECK : IDLE;
		end
	end
endmodule
