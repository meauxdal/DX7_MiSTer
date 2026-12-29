// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_editor.sv - the on-screen voice editor's computer (docs/UI_EDITOR_PLAN.md):
// a second HD6303 running our own program (sw/editor.asm, assembled into
// rtl/mem/editor.hex by tools/build_editor.sh). It plays the part of the
// MSX in Yamaha's YRM-103 set-up: it reads the DX7's RAM and draws the
// 40 x 26 cell screen that dx7_video.sv shows.
//
// Editor CPU memory map:
//   $0000-$00FF  on-chip registers and RAM (inside hd6303.sv)
//   $0800-$0FFF  work RAM, 2 KB (stack)
//   $1000-$27FF  the DX7's RAM, read only (second port on dx7_main's RAM,
//                same addresses as the firmware sees)
//   $3000-$307F  copy of the firmware CPU's on-chip RAM $80-$FF, read only
//   $4000-$4FFF  screen: cell n at $4000 + 2n (character, then attribute:
//                foreground colour << 4 | background colour, MSX palette)
//   $5000        read: bit 0 vertical blank, bit 1 firmware loaded,
//                bit 2 the PC keyboard drives the editor (not the panel),
//                bit 3 a cartridge is in the slot, bit 4 bank rejected,
//                bit 5 internal bank available, bit 6 manual import
//                write: border colour (low 4 bits)
//   $5001/$5002  read: the left / right LED digit segments (active low,
//                bit 0 = a ... bit 6 = g, bit 7 = dp)
//   $5003        read: last PC key (PS/2 set 2 code) or joypad code
//                (dx7_pad.sv)
//   $5004        read: bit 0 extended (E0) code, bit 1 pressed (0 =
//                released), bit 2 Shift, bit 7 a key event is waiting
//                write: anything clears bit 7
//   $5005        write: bit 0 reference card open
//   $5006        write: press (bit 7 = 1) or release (bit 7 = 0) panel
//                switch n (bits 5-0, as dx7_panel_kbd: code $50 + n)
//   $5007        read/write: panel data entry slider (ADC channel 0)
//   $5008        write: bit 0 name entry, bit 1 monitor, bit 2 piano
//   $6000-$6FFF  the cartridge, read only
//   $8000-$9FFF  write: graphics laid over the screen. Pixel row p (0-7)
//                of cell n (0-1023) at $8000 + 8n + p, bit 5 = left
//                column. Set pixels show in the cell's foreground colour.
//   $A000-$FFFF  program ROM, 24 KB (vectors at the top)
//
// Timing: ce as for hd6303.sv; it must be at least 4 clk apart, because a
// read here is a registered block RAM read (address one clk after ce,
// data the clk after that).

module dx7_editor #(
	parameter ROM = "rtl/mem/editor.hex"
) (
	input  logic        clk,
	input  logic        reset,
	input  logic        ce,

	// the DX7's RAM, read only ($1000 -> 0)
	output logic [12:0] dx_a,
	input  logic [7:0]  dx_q,

	// the cartridge, read only, data the clk after the address
	input  logic        cart_in,
	output logic [11:0] cart_a,
	input  logic [7:0]  cart_q,

	input  logic        vblank,
	input  logic        rom_ok, bank_error,
	input  logic [7:0]  led_l,
	input  logic [7:0]  led_r,

	// PC keyboard (hps_io ps2_key) while key_en, and the panel switches
	// the editor presses (ORed with dx7_panel_kbd's)
	input  logic [10:0] key,
	input  logic        key_en, consume, shifted, bank_present, bank_loaded,
	output logic        naming, voices, piano,
	output logic [47:0] sw_inj,
	output logic        card_open,
	input  logic [7:0]  slider,
	output logic        slider_wr,
	output logic [7:0]  slider_data,

	// joypad key presses, waiting until taken; independent of key_en
	input  logic        pad_valid,
	input  logic [8:0]  pad_code,
	output logic        pad_take,

	// screen read port for the video (cell index, data the clk after)
	input  logic [10:0] scr_a,
	output logic [7:0]  scr_ch,
	output logic [7:0]  scr_at,
	output logic [3:0]  border,

	// graphics read port: cell * 8 + pixel row, data the clk after
	input  logic [12:0] bmp_a,
	output logic [5:0]  bmp_q
);
	logic [15:0] addr;
	logic [7:0]  dout, din;
	logic        rw, ext;

	hd6303 u_cpu (
		.clk(clk), .reset(reset), .ce(ce),
		.addr(addr), .rw(rw), .dout(dout), .din(din), .ext(ext),
		.irq1(1'b0), .nmi(1'b0),
		.p1_in(8'hFF), .p1_out(), .p1_ddr(),
		.p2_in(5'h1F), .p2_out(), .p2_ddr(),
		.ram_override(1'b0), .ram_value(8'd0), .dbg_a(), .dbg_pc(), .dbg_fetch()
	);

	// --------------------------------------------------------- decode
	wire wr      = ce & ext & ~rw;
	wire sel_wrk = addr[15:11] == 5'b00001;           // $0800-$0FFF
	wire sel_dx  = addr >= 16'h1000 && addr < 16'h2800;
	wire sel_fw  = addr[15:7] == 9'h060;               // $3000-$307F
	wire sel_scr = addr[15:12] == 4'h4;                // $4000-$4FFF
	wire sel_io  = addr[15:12] == 4'h5;                // $5000-$5FFF
	wire sel_bmp = addr[15:13] == 3'b100;              // $8000-$9FFF
	wire sel_crt = addr[15:12] == 4'h6;                // $6000-$6FFF
	wire sel_rom = addr >= 16'hA000;

	assign cart_a = addr[11:0];

	assign dx_a = sel_fw ? {6'h3F, addr[6:0]} : addr[12:0] - 13'h1000;

	// ----------------------------------------------------- memories
	(* ramstyle = "M10K" *) logic [7:0] rom [24576];
	(* ramstyle = "M10K" *) logic [7:0] wrk [2048];
	(* ramstyle = "M10K" *) logic [7:0] chr [2048];
	(* ramstyle = "M10K" *) logic [7:0] atr [2048];
	(* ramstyle = "M10K" *) logic [5:0] bmp [8192];
	initial $readmemh(ROM, rom);

	// The screen starts blank in the simulator too (the program clears it
	// anyway); see dx7_main.sv on why only the simulator runs this loop.
	// synthesis translate_off
	initial for (int i = 0; i < 2048; i++) begin
		chr[i] = 8'h00;
		atr[i] = 8'h00;
		wrk[i] = 8'h00;
	end
	initial for (int i = 0; i < 8192; i++) bmp[i] = 6'h00;
	// synthesis translate_on

	logic [7:0] rom_q, wrk_q, chr_q, atr_q;
	wire  [10:0] cell_a = addr[11:1];
	wire  [14:0] rom_a = addr[14:0] - 15'h2000;        // $A000 -> 0

	always_ff @(posedge clk) rom_q <= rom[rom_a];

	always @(posedge clk) begin
		if (wr && sel_wrk) wrk[addr[10:0]] <= dout;
		wrk_q <= wrk[addr[10:0]];
	end

	// port A: the CPU (byte 0 of a cell = character, byte 1 = attribute)
	always @(posedge clk) begin
		if (wr && sel_scr && !addr[0]) chr[cell_a] <= dout;
		chr_q <= chr[cell_a];
	end
	always @(posedge clk) begin
		if (wr && sel_scr && addr[0]) atr[cell_a] <= dout;
		atr_q <= atr[cell_a];
	end

	// port B: the video
	always_ff @(posedge clk) begin
		scr_ch <= chr[scr_a];
		scr_at <= atr[scr_a];
	end

	always @(posedge clk) begin
		if (wr && sel_bmp) bmp[addr[12:0]] <= dout[5:0];
		bmp_q <= bmp[bmp_a];
	end

	// ----------------------------------------------------------- I/O
	always_ff @(posedge clk)
		if (reset)
			border <= 4'd1;
		else if (wr && sel_io && addr[3:0] == 4'd0)
			border <= dout[3:0];

	// key event latch: the program polls it often enough for typing
	logic       key_t, kev_v;
	logic [10:0] kev;
	// Esc reaches either owner. Ignore typematic and keep a short tap
	// latched across the longer screen redraws.
	logic       esc_down;
	wire        esc = key[8:0] == 9'h076;
	wire        key_new = key_t != key[10] &&
	                      (esc ? key[9] && !esc_down : key_en && !card_open && !consume && key[9]);
	wire        key_ack = wr && sel_io && addr[3:0] == 4'd4;
	assign pad_take = pad_valid && !kev_v && !key_new && !key_ack && !reset;
	always_ff @(posedge clk) begin
		key_t <= key[10];
		if (reset) esc_down <= 0;
		else if (key_t != key[10] && esc) esc_down <= key[9];
		if (reset)
			kev_v <= 1'b0;
		else if (key_new) begin
			kev   <= {shifted, key[9:0]};
			kev_v <= 1'b1;
		end else if (key_ack)
			kev_v <= 1'b0;
		else if (pad_take) begin
			kev   <= {2'b01, pad_code};
			kev_v <= 1'b1;
		end
	end

	always_ff @(posedge clk)
		if (reset)
			sw_inj <= '0;
		else if (wr && sel_io && addr[3:0] == 4'd6 && dout[5:0] < 6'd48)
			sw_inj[dout[5:0]] <= dout[7];

	assign slider_wr = wr && sel_io && addr[3:0] == 4'd7;
	assign slider_data = dout;
	always_ff @(posedge clk)
		if (reset) {piano, voices, naming, card_open} <= 0;
		else if (wr && sel_io && addr[3:0] == 4'd8)
			{piano, voices, naming} <= dout[2:0];
		else if (wr && sel_io && addr[3:0] == 4'd5) card_open <= dout[0];

	logic [7:0] io_q;
	always_comb
		case (addr[3:0])
			4'd0:    io_q = {1'b0, bank_loaded, bank_present, bank_error, cart_in, key_en, rom_ok, vblank};
			4'd1:    io_q = led_l;
			4'd2:    io_q = led_r;
			4'd7:    io_q = slider;
			4'd3:    io_q = kev[7:0];
			4'd4:    io_q = {kev_v, 4'd0, kev[10], kev[9], kev[8]};
			default: io_q = 8'hFF;
		endcase

	// read mux: memories are registered (settled by the next ce), I/O is
	// combinational
	always_comb begin
		if (sel_rom)       din = rom_q;
		else if (sel_wrk)  din = wrk_q;
		else if (sel_dx || sel_fw) din = dx_q;
		else if (sel_scr)  din = addr[0] ? atr_q : chr_q;
		else if (sel_crt)  din = cart_in ? cart_q : 8'hFF;
		else if (sel_io)   din = io_q;
		else               din = 8'hFF;
	end
endmodule
