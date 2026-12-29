// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// dx7_main.sv - the DX7 main board: HD6303R main CPU running the user's
// v1.8 firmware, its memory map, and everything on the bus except the two
// sound chips, which are not written yet (their writes come out on the
// egs_* / ops_* ports).
//
// Memory map (Technical Analysis p.57, MAME ymdx7.cpp, sim/dx7_board.py):
//   $1000-$27FF  RAM (IC19-IC21; battery backed on the real board)
//   $2800-$2803  8255 PPI: PA = LCD data, PB0-2 = LCD RS/RW/E,
//                PC = LCD busy (PC7), cartridge and pedal inputs
//   $2804-$2805  OPS (YM21280) registers, write only
//   $280A        DAC volume (3 bits)
//   $280C        ACEPT: clears the sub-CPU request flip-flop
//   $280E/$280F  LED digits (segment bits, active low: bit 0 = a ...
//                bit 6 = g, bit 7 = dp); $280E is the right digit
//   $3000-$37FF  EGS (YM21290) registers, write only, A0-A7 decoded
//   $4000-$4FFF  cartridge (dx7_cart.sv; reads $FF without one)
//   $C000-$FFFF  firmware EPROM (16 KB, loaded from boot0.rom)
//
// Port 2 goes through the 4053 (dx7_4053.sv): P20 = BUSY to the sub-CPU,
// P21 = READY, P22 = the 250 kHz SCI clock, P23 = MIDI in, P24 = MIDI out.
// Port 1 reads the sub-CPU's data byte. IRQ1 = READY.
//
// Clock enables come from the top level: ce_e = one E cycle (1.1783 MHz
// on the DX7), ce_sub = one sub-CPU cycle (1 MHz), net250 = the 250 kHz
// net (500 kHz oscillator / 2). All three need at least 2 idle clk between
// pulses / edges.
//
// ROM loading: rom_we with rom_sel = 0 writes the firmware (14-bit
// address), rom_sel = 1 the sub-CPU mask ROM (11-bit). Hold reset during
// the load; sub_ok = 0 keeps the sub-CPU in reset (no boot1.rom).

module dx7_main (
	input  logic        clk,
	input  logic        reset,
	input  logic        sub_ok,
	input  logic        ce_e,
	input  logic        ce_sub,
	input  logic        net250,

	input  logic        rom_we,
	input  logic        rom_sel,
	input  logic [13:0] rom_a,
	input  logic [7:0]  rom_d,

	// RAM loading ($1000 -> 0) while the CPU is held in reset: the
	// startup bank and the battery memory
	input  logic        ld_we,
	input  logic [12:0] ld_a,
	input  logic [7:0]  ld_d,

	// every RAM write, for dx7_nvram.sv; changed = to another value
	// (always set while loading)
	output logic        ram_we,
	output logic        ram_changed,
	output logic [12:0] ram_wa,
	output logic [7:0]  ram_wd,

	// cartridge slot (dx7_cart.sv), read data the clk after the address
	input  logic        cart_in,
	input  logic        cart_prot,
	output logic [11:0] cart_a,
	output logic        cart_we,
	output logic [7:0]  cart_d,
	input  logic [7:0]  cart_q,

	// sub-CPU side inputs (see dx7_sub.sv)
	input  logic [60:0] kbd_brk,
	input  logic [60:0] kbd_mk,
	input  logic [47:0] sw,
	input  logic [7:0]  adc [7],
	input  logic [1:0]  pedal_n,     // active-low switches: sustain, portamento

	input  logic        midi_in,
	output logic        midi_out,
	output wire         midi_rx_full,

	// LCD and LEDs for the video renderer
	input  logic [6:0]  lcd_dd_a,
	output logic [7:0]  lcd_dd_q,
	input  logic [5:0]  lcd_cg_a,
	output logic [4:0]  lcd_cg_q,
	output logic        lcd_on,
	output logic        lcd_cursor,
	output logic        lcd_blink,
	output logic [6:0]  lcd_cursor_idx,
	output logic [7:0]  led_r,       // $280E
	output logic [7:0]  led_l,       // $280F

	// second, read-only RAM port for the on-screen editor ($1000 -> 0,
	// data the clk after the address). $1F80-$1FFF, past the end of the
	// RAM, reads a copy of the CPU's on-chip RAM ($80-$FF), where the
	// firmware keeps some edit state (e.g. which EG rate is selected).
	input  logic [12:0] ed_a,
	output logic [7:0]  ed_q,

	// sound chip writes (one clk pulse each)
	output logic        egs_we,
	output logic        ops_we,
	output logic [7:0]  snd_a,
	output logic [7:0]  snd_d,
	output logic [2:0]  volume,

	input  logic [1:0]  protect,
	output logic [6:0]  velocity,
	output logic        sustain,
	output logic [15:0] dbg_pc
);
	// ------------------------------------------------------------ CPU
	logic [15:0] addr;
	logic        rw, ext;
	logic [7:0]  dout, din;
	logic [7:0]  p1_out, p1_ddr;
	logic [4:0]  p2_in, p2_out, p2_ddr;
	logic        ready_n, busy;
	logic [7:0]  sub_data;

	// v1.8 stores CC64 and the physical pedal in the same bit of $83.
	// Track the two handlers separately so neither releases the other.
	logic [7:0] acc, ram_value;
	logic ram_override, midi_hold, local_hold, porta;
	assign sustain = midi_hold || local_hold;

	// Timed contacts use Yamaha's MIDI_TX_NOTE_ON curve.
	function automatic [6:0] local_velocity(input logic [4:0] index);
		if (index < 8) return 7'd127 - 7'(index * 9);
		if (index < 16) return 7'd92 - {index, 2'b00};
		return 7'd47 - {2'd0,index};
	endfunction

	always_ff @(posedge clk) begin
		if (reset) begin
			velocity <= 0;
			midi_hold <= 0;
			local_hold <= 0;
			porta <= 0;
		end else if (ce_e) begin
			// Accepted note-on before quantisation and CC64 before
			// the shared CC64/65 store. Zero note-ons skip EC10.
			if (dbg_pc == 16'hEC10) velocity <= acc[6:0];
			if (dbg_pc == 16'hECA4) midi_hold <= |acc;
			if (!rw && !ext) begin
				if (addr == 16'h0082 && dbg_pc == 16'hC907 && |dout)
					velocity <= local_velocity(dout[6:2]);
				if (addr == 16'h0083) begin
					porta <= dout[1];
					if (dbg_pc == 16'hC88E || dbg_pc == 16'hC895 || dbg_pc == 16'hC706)
						local_hold <= dout[0];
				end
			end
		end
	end

	// Front-panel changes are temporary. Ignore the boot-time RAM clear
	// and default locks, but honour the actual v1.8 settings handlers.
	logic [1:0] locks, last_protect;
	logic sys_info;
	always_ff @(posedge clk) begin
		last_protect <= protect;
		if (reset || last_protect != protect) begin
			locks <= protect;
			sys_info <= 1;
		end else if (ce_e && !rw && !ext) begin
			if (addr == 16'h0088 && dbg_pc == 16'hD27D) locks <= dout[7:6];
			if (addr == 16'h00F8 && (dbg_pc == 16'hD0EF || dbg_pc == 16'hD0F4))
				sys_info <= dout[0];
		end
	end

	always_comb begin
		ram_override = 1;
		case (addr)
			16'h0083: ram_value = {6'b0, porta, sustain};
			16'h0088: ram_value = {locks, 6'b0};
			16'h00F8: ram_value = {7'd0, sys_info};
			default: begin ram_override = 0; ram_value = 0; end
		endcase
	end

	hd6303 u_cpu (
		.clk(clk), .reset(reset), .ce(ce_e),
		.addr(addr), .rw(rw), .dout(dout), .din(din), .ext(ext),
		.irq1(~ready_n), .nmi(1'b0),
		.p1_in(sub_data), .p1_out(p1_out), .p1_ddr(p1_ddr),
		.p2_in(p2_in), .p2_out(p2_out), .p2_ddr(p2_ddr),
		.sci_rx_full(midi_rx_full),
		.ram_override(ram_override), .ram_value(ram_value), .dbg_a(acc),
		.dbg_pc(dbg_pc), .dbg_fetch()
	);

	dx7_4053 u_4053 (
		.reset(reset), .p2_out(p2_out), .p2_ddr(p2_ddr),
		.midi_in({1'b1, midi_in}), .ready_n(ready_n), .net250(net250),
		.p2_pin(p2_in), .busy(busy)
	);

	assign midi_out = p2_ddr[4] ? p2_out[4] : 1'b1;

	// --------------------------------------------------------- decode
	wire wr = ce_e & ext & ~rw;
	wire sel_ram  = addr >= 16'h1000 && addr < 16'h2800;
	wire sel_ppi  = addr[15:2] == 14'h0A00;          // $2800-$2803
	wire sel_cart = addr[15:12] == 4'h4;             // $4000-$4FFF
	wire sel_rom  = addr[15:14] == 2'b11;
	wire sel_egs  = addr[15:11] == 5'b00110;         // $3000-$37FF

	assign egs_we = wr & sel_egs;
	assign ops_we = wr & (addr == 16'h2804 || addr == 16'h2805);
	assign snd_a  = addr[7:0];
	assign snd_d  = dout;
	assign cart_a  = addr[11:0];
	assign cart_we = wr & sel_cart;
	assign cart_d  = dout;

	// ------------------------------------------------- ROM and RAM
	(* ramstyle = "M10K" *) logic [7:0] rom [16384];
	(* ramstyle = "M10K" *) logic [7:0] ram [8192];
	logic [7:0] rom_q, ram_q;
	wire  [12:0] ram_a = addr[12:0] - 13'h1000;      // $1000 -> 0
	assign ram_we      = ld_we | (wr & sel_ram);
	assign ram_wa      = ld_we ? ld_a : ram_a;
	assign ram_wd      = ld_we ? ld_d : dout;
	assign ram_changed = ld_we | ram_wd != ram_q;    // the old byte is there

	// Function settings at power-up. dx7_nvram.sv starts with the same.
	initial $readmemh("rtl/mem/ram_seed.hex", ram);

	always_ff @(posedge clk) begin
		if (rom_we && !rom_sel)
			rom[rom_a] <= rom_d;
		rom_q <= rom[addr[13:0]];
	end

	always @(posedge clk) begin           // not always_ff: initial clears it
		if (ram_we) ram[ram_wa] <= ram_wd;
		ram_q <= ram[ram_wa];
	end

	// the editor's port: RAM, or the on-chip RAM copy (written on the same
	// E cycles as the CPU's internal RAM; RAMCR is not looked at)
	(* ramstyle = "MLAB" *) logic [7:0] iram [128];
	// synthesis translate_off
	initial for (int i = 0; i < 128; i++) iram[i] = 8'h00;
	// synthesis translate_on

	logic [7:0] ed_ram_q, ed_ir_q;
	logic       ed_ir;
	always @(posedge clk)                 // not always_ff: initial clears it
		if (ce_e && !rw && !ext && addr[15:7] == 9'h001)
			iram[addr[6:0]] <= dout;

	always_ff @(posedge clk) begin
		ed_ram_q <= ram[ed_a];
		ed_ir_q  <= iram[ed_a[6:0]];
		ed_ir    <= ed_a[12:7] == 6'h3F;
	end
	assign ed_q = ed_ir ? ed_ir_q : ed_ram_q;

	// --------------------------------------------------- PPI and LCD
	logic [7:0] ppi_q, pa_out, pb_out, pc_out, pc_oe, lcd_db;
	logic       pa_oe, pb_oe;
	wire  lcd_rs = pb_oe ? pb_out[0] : 1'b1;
	wire  lcd_rw = pb_oe ? pb_out[1] : 1'b1;
	wire  lcd_e  = pb_oe ? pb_out[2] : 1'b0;
	wire  lcd_drive = lcd_e & lcd_rw;
	wire [7:0] pa_pins = pa_oe ? pa_out : (lcd_drive ? lcd_db : 8'hFF);
	// PC7 = LCD busy flag (DB7 while reading the status), PC6 = cartridge
	// protected, PC5 = no cartridge, PC0/PC1 = pedals
	// The firmware reads active-high pedal status on PC0/PC1.
	wire [7:0] pc_pins = {lcd_drive & ~lcd_rs & lcd_db[7], 
	                      cart_prot | ~cart_in, ~cart_in, 3'b111, ~pedal_n};

	ppi8255 u_ppi (
		.clk(clk), .reset(reset), .a(addr[1:0]), .we(wr & sel_ppi),
		.d_in(dout), .d_out(ppi_q),
		.pa_in(pa_pins), .pa_out(pa_out), .pa_oe(pa_oe),
		.pb_in(8'hFF), .pb_out(pb_out), .pb_oe(pb_oe),
		.pc_in(pc_pins), .pc_out(pc_out), .pc_oe(pc_oe)
	);

	hd44780 u_lcd (
		.clk(clk), .reset(reset),
		.rs(lcd_rs), .rw(lcd_rw), .e(lcd_e),
		.db_in(pa_pins), .db_out(lcd_db),
		.dd_a(lcd_dd_a), .dd_q(lcd_dd_q), .cg_a(lcd_cg_a), .cg_q(lcd_cg_q),
		.disp_on(lcd_on), .cursor_on(lcd_cursor), .blink_on(lcd_blink),
		.cursor_idx(lcd_cursor_idx)
	);

	// ------------------------------------------- latches and strobes
	always_ff @(posedge clk) begin
		if (reset) begin
			led_r  <= 8'hFF;
			led_l  <= 8'hFF;
			volume <= 3'd0;
		end else if (wr) begin
			case (addr)
				16'h280A: volume <= dout[2:0];
				16'h280E: led_r  <= dout;
				16'h280F: led_l  <= dout;
				default: ;
			endcase
		end
	end

	wire acept = wr && addr == 16'h280C;

	// read mux: ROM/RAM are synchronous (address settles one clk after
	// ce_e, data the clk after), the PPI is combinational
	always_comb begin
		if (sel_rom)       din = rom_q;
		else if (sel_ram)  din = ram_q;
		else if (sel_ppi)  din = ppi_q;
		else if (sel_cart) din = cart_in ? cart_q : 8'hFF;
		else               din = 8'hFF;
	end

	// ------------------------------------------------------ sub-CPU
	dx7_sub u_sub (
		.clk(clk), .reset(reset | ~sub_ok), .ce(ce_sub), .net250(net250),
		.rom_we(rom_we & rom_sel), .rom_a(rom_a[10:0]), .rom_d(rom_d),
		.kbd_brk(kbd_brk), .kbd_mk(kbd_mk), .sw(sw), .adc(adc),
		.data(sub_data), .ready_n(ready_n), .busy(busy), .acept(acept)
	);
endmodule
