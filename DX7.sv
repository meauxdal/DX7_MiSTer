//============================================================================
//
//  DX7 for MiSTer
//
//  The Yamaha DX7 main board: Yamaha's own firmware (boot0.rom) on our
//  HD6303 core, the sub-CPU's mask ROM (boot1.rom) on our HD6805 core
//  with the keyboard/panel/A-D circuit, the LCD and LED displays on video,
//  and MIDI in and out through the CPU's own serial port. Sound comes
//  from the EGS playback model and the OPS operator chip.
//
//  Copyright (C) 2026 Elle Ball
//  SPDX-License-Identifier: GPL-2.0-or-later
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

///////// Default values for ports not used in this core /////////

assign ADC_BUS  = 'Z;
assign {UART_RTS, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;
assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_DIN, DDRAM_BE, DDRAM_RD, DDRAM_WE} = '0;

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign LED_DISK = 0;
assign LED_POWER = 0;
assign BUTTONS = 0;

//////////////////////////////////////////////////////////////////

// Files: games/DX7/boot0.rom = main CPU firmware (16 KB), boot1.rom =
// sub-CPU mask ROM (2 KB); Main_MiSTer sends each at core load with
// ioctl_index = N << 6. FC2 loads a bank into the internal voices, F1
// plays a voice file into MIDI in; for both, .syx is a bulk dump and .bin
// or .rom a raw cartridge dump (told apart by the upper index bits).
// FC2 arrives before SC0. The staged bank waits for reset release and
// the end of the battery restore before copying with Last bank selected.
//
// MiSTer adds the extensions and replaces mounted SC labels with filenames.
// Keep the main page within 15 rows including spacers.
// status_menumask: 0 = no write protect switch, 1 = no A/B switch
`include "build_id.v"
localparam CONF_STR = {
	"DX7;UART31250,MIDI31250;",
	"-,INTERNAL MEMORY;",
	"FC2,SYXBINROM,Load;",
	"O[23],Write protect,Off,On;",
	"-;",
	"-,CARTRIDGE;",
	"SC1,SYXBINROM,Insert;",
	"D0O[19],Write protect,On,Off;",
	"D1O[20],Bank,A,B;",
	"-;",
	"P2,MIDI;",
	"P2-;",
	"P2F3,MID,Play;",
	"P2R[21],Stop playback;",
	"P2-;",
	"P2F1,SYXBINROM,Send SysEx;",
	"P2-;",
	"P2O[24],User I/O MIDI,Enabled,Disabled;",
	"P4,Input;",
	"P4-;",
	"P4O[28:26],Left X,Pitch,Off,Mod CC1,Foot CC4,Breath CC2,Touch;",
	"P4O[31:29],Left Y,Mod CC1,Pitch,Off,Foot CC4,Breath CC2,Touch;",
	"P4O[34:32],Right X,Foot CC4,Pitch,Mod CC1,Off,Breath CC2,Touch;",
	"P4O[37:35],Right Y,Breath CC2,Pitch,Mod CC1,Foot CC4,Off,Touch;",
	"P4-;",
	"P4O[40:38],LT,Off,Pitch,Mod CC1,Foot CC4,Breath CC2,Touch;",
	"P4O[43:41],RT,Off,Pitch,Mod CC1,Foot CC4,Breath CC2,Touch;",
	"P1,Audio & Video;",
	"P1-;",
	"P1O[15:13],Volume boost,0 dB,+3 dB,+6 dB,+9 dB,+12 dB,+15 dB,+18 dB,+21 dB;",
	"P1O[18],Output filter,On,Off;",
	"P1-;",
	"P1O[122:121],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P1O[16],Video mode,240p 15kHz,480p 31kHz;",
	"P3,Advanced;",
	"P3-;",
	"P3O[22],Interface,Editor,DX7 Panel;",
	"P3-;",
	"P3SC0,NVR,Internal memory;",
	"P3O[12],Autoload,Battery,Last bank;",
	"-;",
	"R[0],Reset;",
	"JN1,Yes / Load Voice,No,Next View,LFO / Pitch EG,-10,+10,Function,Voices / Edit;",
	"jn,A,B,X,Y,L,R,Select,Start;",
	"v,0;",
	"V,v",`BUILD_DATE
};

wire         clk_sys;   // 50 MHz
wire         forced_scandoubler;
wire   [1:0] buttons;
wire [127:0] status;

wire         cart_wp, cart_ab;
wire  [10:0] ps2_key;
wire  [31:0] joystick_0;
wire  [15:0] stick_l, stick_r;
wire   [7:0] trigger_l, trigger_r;
wire   [7:0] uart_mode;

wire         ioctl_download;
wire  [15:0] ioctl_index;
wire         ioctl_wr;
wire  [26:0] ioctl_addr;
wire   [7:0] ioctl_dout;

wire   [1:0] img_mounted;
wire         img_readonly;
wire  [63:0] img_size;
wire  [31:0] sd_lba [2];
wire   [5:0] sd_blk_cnt [2];
wire   [1:0] sd_rd, sd_wr, sd_ack;
wire  [13:0] sd_buff_addr;
wire   [7:0] sd_buff_dout;
wire   [7:0] sd_buff_din [2];
wire         sd_buff_wr;
assign sd_blk_cnt[0] = 6'd0;
assign sd_blk_cnt[1] = 6'd0;

hps_io #(.CONF_STR(CONF_STR), .VDNUM(2)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),

	.forced_scandoubler(forced_scandoubler),
	.buttons(buttons),
	.status(status),
	.status_in(status),
	.status_set(1'b0),
	.status_menumask({14'd0, ~cart_ab, ~cart_wp}),
	.ps2_key(ps2_key),
	.joystick_0(joystick_0),
	.joystick_l_analog_0(stick_l), .joystick_r_analog_0(stick_r),
	.joystick_lt_analog_0(trigger_l), .joystick_rt_analog_0(trigger_r),

	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba),
	.sd_blk_cnt(sd_blk_cnt),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din(sd_buff_din),
	.sd_buff_wr(sd_buff_wr),

	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(1'b0),

	.uart_mode(uart_mode)
);

wire [1:0] ar = status[122:121];
assign VIDEO_ARX = (!ar) ? 12'd4 : (ar - 1'd1);
assign VIDEO_ARY = (!ar) ? 12'd3 : 12'd0;

///////////////////////   CLOCKS   ///////////////////////////////

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys)
);

// Clock enables from 50 MHz. E = 9.4265 MHz / 8 = 1178312.5 Hz, by a
// phase accumulator in half-Hz units (jitter of one clk, the CPU only sees
// E cycles). Sub-CPU cycle = 1 MHz (4 MHz crystal / 4). The 250 kHz net
// (500 kHz oscillator / 2) feeds the SCI clock (P22), the sub-CPU TIMER
// and the A/D clock.
reg  [26:0] e_acc = 0;
reg         ce_e = 0;
always @(posedge clk_sys) begin
	if (e_acc >= 27'd97643375) begin
		e_acc <= e_acc - 27'd97643375;
		ce_e  <= 1'b1;
	end else begin
		e_acc <= e_acc + 27'd2356625;
		ce_e  <= 1'b0;
	end
end

// OPS clock = 9.4265 MHz / 2 = 4713250 Hz (one operator slot per pulse),
// same accumulator scheme: 4 * 2356625 per clk, period 1e8.
reg  [26:0] ops_acc = 0;
reg         ce_ops = 0;
always @(posedge clk_sys) begin
	if (ops_acc >= 27'd90573500) begin
		ops_acc <= ops_acc - 27'd90573500;
		ce_ops  <= 1'b1;
	end else begin
		ops_acc <= ops_acc + 27'd9426500;
		ce_ops  <= 1'b0;
	end
end

reg [5:0] sub_div = 0;
reg       ce_sub = 0;
reg [6:0] n250_div = 0;
reg       net250 = 0;
always @(posedge clk_sys) begin
	sub_div <= sub_div == 6'd49 ? 6'd0 : sub_div + 6'd1;
	ce_sub  <= sub_div == 6'd0;
	n250_div <= n250_div == 7'd99 ? 7'd0 : n250_div + 7'd1;
	if (n250_div == 7'd0) net250 <= ~net250;
end

///////////////////////   ROMS AND RESET   ///////////////////////

// boot0.rom (index 0x00) and boot1.rom (index 0x40) load into the CPU
// ROMs; the machine stays in reset until the firmware is complete, and the
// sub-CPU until its ROM is.
wire boot_dl = ioctl_download && ioctl_index[5:0] == 6'd0 && !ioctl_index[7];
wire boot_wr = boot_dl && ioctl_wr &&
               ioctl_addr < (ioctl_index[6] ? 27'd2048 : 27'd16384);

reg rom_ok = 0, sub_ok = 0, boot_dl_q = 0;
reg [14:0] boot_n = 0;
always @(posedge clk_sys) begin
	boot_dl_q <= boot_dl;
	if (boot_dl && !boot_dl_q) begin
		boot_n <= 0;
		if (ioctl_index[6]) sub_ok <= 0; else rom_ok <= 0;
	end
	if (boot_wr && ioctl_addr[14:0] >= boot_n) boot_n <= ioctl_addr[14:0] + 1'd1;
	if (!boot_dl && boot_dl_q) begin
		if (ioctl_index[6]) sub_ok <= boot_n == 15'd2048;
		else                rom_ok <= boot_n == 15'd16384;
	end
end

// ----- battery memory and cartridge, both files mounted from the OSD
wire        nv_busy, nv_we, ram_we, ram_changed;
wire [12:0] nv_a, ram_wa;
wire  [7:0] nv_d, ram_wd;
dx7_nvram nvram
(
	.clk(clk_sys),
	.img_mounted(img_mounted[0]), .img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba[0]), .sd_rd(sd_rd[0]), .sd_wr(sd_wr[0]),
	.sd_ack(sd_ack[0]), .sd_buff_addr(sd_buff_addr[8:0]),
	.sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din[0]),
	.sd_buff_wr(sd_buff_wr),
	.flush(OSD_STATUS), .busy(nv_busy),
	.ram_we(ram_we), .ram_changed(ram_changed), .ram_a(ram_wa),
	.ram_d(ram_wd),
	.ld_we(nv_we), .ld_a(nv_a), .ld_d(nv_d)
);

wire        cart_in, cart_prot, cart_we;
wire [11:0] cart_a, ed_cart_a;
wire  [7:0] cart_d, cart_q, ed_cart_q;
dx7_cart cart
(
	.clk(clk_sys),
	.img_mounted(img_mounted[1]), .img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba[1]), .sd_rd(sd_rd[1]), .sd_wr(sd_wr[1]),
	.sd_ack(sd_ack[1]), .sd_buff_addr(sd_buff_addr[8:0]),
	.sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din[1]),
	.sd_buff_wr(sd_buff_wr),
	.flush(OSD_STATUS), .protect(~status[19]), .bank_b(status[20]),
	.inserted(cart_in), .protected_o(cart_prot),
	.has_protect(cart_wp), .has_ab(cart_ab),
	.a(cart_a), .we(cart_we), .d(cart_d), .q(cart_q),
	.ed_a(ed_cart_a), .ed_q(ed_cart_q)
);

wire bank_busy, bank_we, bank_rejected;
wire [12:0] bank_addr;
wire [7:0] bank_data;

// A bank picked in the OSD goes in at once. MiSTer also sends the last one
// at every launch, but before the saved options: the bank waits until
// MiSTer releases the reset, and goes in only if Autoload selects Last bank.
// The synth is held in reset while the bank is copied.
dx7_boot_bank startup_bank
(
	.clk(clk_sys), .launch(status[0]), .reload(status[12]), .hold(nv_busy),
	.dl(ioctl_download && ioctl_index[5:0] == 6'd2),
	.raw(ioctl_index[7:6] != 2'd0),
	.wr(ioctl_wr), .addr(ioctl_addr), .data(ioctl_dout),
	.rejected(bank_rejected), .busy(bank_busy), .ram_we(bank_we), .ram_addr(bank_addr), .ram_data(bank_data)
);

// Held 31 clk past every source, so both CPUs read their reset vectors
// from a finished ROM (hd6805.sv wants 4+ clk after the load).
wire reset_src = RESET | status[0] | buttons[1] | boot_dl | ~rom_ok | bank_busy | nv_busy;
reg  [4:0] reset_cnt = 5'd31;
always @(posedge clk_sys)
	if (reset_src) reset_cnt <= 5'd31;
	else if (reset_cnt) reset_cnt <= reset_cnt - 5'd1;
wire reset = |reset_cnt;

///////////////////////   MIDI   /////////////////////////////////

// Use a fresh bit so saved input-only settings (bit 10) aren't inverted.
wire user_midi_en = !status[24];

// Synchronize the adapter input, then require four equal samples at
// 50 MHz (80 ns) before changing the line seen by the 31,250 baud SCI.
logic [1:0] user_rx_sync = '1;
logic [3:0] user_rx_samples = '1;
logic user_rx = 1'b1;
always_ff @(posedge clk_sys) begin
	user_rx_sync <= {user_rx_sync[0], USER_IN[0]};
	user_rx_samples <= {user_rx_samples[2:0], user_rx_sync[1]};
	if (&user_rx_samples) user_rx <= 1'b1;
	else if (~|user_rx_samples) user_rx <= 1'b0;
end

// Live sources share one receiver. MIDI file playback takes priority.
wire syx_tx, syx_busy;
wire song_tx, song_busy;
wire midi_rx = song_busy ? song_tx :
               UART_RXD & (!user_midi_en || user_rx) & (!syx_busy || syx_tx);
wire midi_tx, midi_rx_full;
assign UART_TXD = midi_tx;
// High releases the open-drain pin. Only pin 1 drives the MIDI adapter.
assign USER_OUT = {5'b11111, !user_midi_en || midi_tx, 1'b1};

wire f1_dl = ioctl_download && ioctl_index[5:0] == 6'd1;
wire f3_dl = ioctl_download && ioctl_index[5:0] == 6'd3;

logic [5:0] midi_us_div = 0;
logic [63:0] midi_us = 0;
always_ff @(posedge clk_sys) begin
	if (midi_us_div == 6'd49) begin
		midi_us_div <= 0;
		midi_us <= midi_us + 1'b1;
	end else midi_us_div <= midi_us_div + 1'b1;
end

midi_file song (
	.clk(clk_sys), .reset(reset), .now_us(midi_us),
	.dl(f3_dl), .wr(ioctl_wr), .addr(ioctl_addr), .data(ioctl_dout),
	.stop(status[21]), .blocked(f1_dl || syx_busy), .rx_full(midi_rx_full),
	.tx(song_tx), .busy(song_busy)
);

syx_stream syx
(
	.clk(clk_sys), .reset(RESET | buttons[1] | bank_busy),
	.dl(f1_dl), .raw(ioctl_index[7:6] != 2'd0),
	.wr(f1_dl && ioctl_wr && ioctl_addr < 27'd16384),
	.addr(ioctl_addr[13:0]), .data(ioctl_dout),
	.hold(song_busy), .tx(syx_tx), .busy(syx_busy)
);

///////////////////////   PANEL   ////////////////////////////////

wire [47:0] sw_kbd, sw_ed;
// Bit 17 belonged to standalone Play. Old settings default to Editor.
wire kbd_ed = !status[22];
wire card_open, slider_wr, naming, consume, shifted, space, voices, piano;
wire [7:0] slider_data, slider;
wire [47:0] sw = sw_kbd | sw_ed;
wire [60:0] key_brk, key_mk;
wire [24:0] pressed;
wire signed [2:0] octave;
dx7_play_keys play_keys (
	.clk(clk_sys), .reset(reset), .en(kbd_ed && sub_ok && rom_ok),
	.ps2_key(ps2_key), .naming(naming), .consume(consume), .shifted(shifted),
	.octave(octave), .brk(key_brk), .mk(key_mk), .pressed(pressed), .sustain(space)
);

dx7_panel_kbd panel
(
	.clk(clk_sys), .reset(reset), .ps2_key(ps2_key), .en(!kbd_ed && !card_open),
	.slider_wr(slider_wr), .slider_data(slider_data),
	.sw(sw_kbd), .slider(slider)
);

// A/D inputs: 0 data entry, 1 pitch bend (centre), 2 mod wheel, 3 foot,
// 4 breath, 5 aftertouch, 6 battery (as sim/dx7_board.py)
wire [7:0] adc [7];
assign adc[0] = slider;
dx7_pad_analog controls (
	.clk(clk_sys), .mapping(status[43:26]),
	.stick_l(stick_l), .stick_r(stick_r), .lt(trigger_l), .rt(trigger_r),
	.pitch(adc[1]), .wheel(adc[2]), .foot(adc[3]), .breath(adc[4]), .touch(adc[5])
);
assign adc[6] = 8'hA0;

///////////////////////   MAIN BOARD   ///////////////////////////

wire [6:0] lcd_dd_a, lcd_cursor_idx;
wire [7:0] lcd_dd_q, led_l, led_r;
wire [5:0] lcd_cg_a;
wire [4:0] lcd_cg_q;
wire [12:0] ed_a;                      // editor's RAM read port

wire  [7:0] ed_q;
wire       lcd_on, lcd_cursor, lcd_blink;
wire       egs_we, ops_we;
wire [2:0] volume;                     // $280A latch, bit-reversed step
wire [7:0] snd_a, snd_d;

wire [6:0] velocity;
wire sustain;
dx7_main board
(
	.clk(clk_sys), .reset(reset), .sub_ok(sub_ok),
	.ce_e(ce_e), .ce_sub(ce_sub), .net250(net250),

	.rom_we(boot_wr), .rom_sel(ioctl_index[6]),
	.rom_a(ioctl_addr[13:0]), .rom_d(ioctl_dout),
	.ld_we(nv_we | bank_we), .ld_a(nv_we ? nv_a : bank_addr),
	.ld_d(nv_we ? nv_d : bank_data),
	.ram_we(ram_we), .ram_changed(ram_changed), .ram_wa(ram_wa),
	.ram_wd(ram_wd),
	.cart_in(cart_in), .cart_prot(cart_prot), .cart_a(cart_a),
	.cart_we(cart_we), .cart_d(cart_d), .cart_q(cart_q),

	.kbd_brk(key_brk), .kbd_mk(key_mk), .sw(sw), .adc(adc),
	.protect({~status[19],status[23]}), .velocity(velocity), .sustain(sustain),
	.pedal_n({1'b1, ~space}),

	.midi_in(midi_rx), .midi_out(midi_tx), .midi_rx_full(midi_rx_full),

	.lcd_dd_a(lcd_dd_a), .lcd_dd_q(lcd_dd_q),
	.lcd_cg_a(lcd_cg_a), .lcd_cg_q(lcd_cg_q),
	.lcd_on(lcd_on), .lcd_cursor(lcd_cursor), .lcd_blink(lcd_blink),
	.lcd_cursor_idx(lcd_cursor_idx),
	.led_r(led_r), .led_l(led_l),
	.ed_a(ed_a), .ed_q(ed_q),

	.egs_we(egs_we), .ops_we(ops_we), .snd_a(snd_a), .snd_d(snd_d), .volume(volume),
	.dbg_pc()
);

///////////////////////   SOUND   ////////////////////////////////

wire  [6:0] ops_slot;
wire [11:0] ops_da;
wire  [3:0] ops_sf, ops_da_voice;
wire        ops_da_stb;
wire signed [21:0] dac_out;
wire [13:0] egs_f;
wire [11:0] egs_ec;
wire        egs_kon;
wire [15:0] gates;

dx7_egs egs
(
	.clk(clk_sys), .reset(reset), .ce(ce_ops),
	.we(egs_we), .addr(snd_a), .data(snd_d), .slot(ops_slot),
	.f(egs_f), .ec(egs_ec), .kon(egs_kon), .gate(gates)
);

dx7_ops ops
(
	.clk(clk_sys), .reset(reset), .ce(ce_ops),
	.we(ops_we), .ds(snd_a[0]), .d(snd_d),
	.slot(ops_slot),
	.f(egs_f), .ec(egs_ec), .kon(egs_kon),
	.da(ops_da), .sf(ops_sf), .da_voice(ops_da_voice), .da_stb(ops_da_stb),
	.sample(), .sample_stb()
);

// DAC, firmware volume, sample-and-hold and output filter. The output has
// 4 fraction bits and room for 16 voices at full level.
dx7_dac dac
(
	.clk(clk_sys), .reset(reset), .ce(ce_ops),
	.da(ops_da), .sf(ops_sf), .da_voice(ops_da_voice), .da_stb(ops_da_stb),
	.volume(volume), .filter(~status[18]),
	.audio(dac_out), .audio_stb()
);

// Double the amplitude every 6 dB and use 181/128 for the 3 dB half step.
// Keep the extra bits until the final round and clamp so loud peaks never
// wrap.
wire [1:0] boost_octaves = status[15:14];
wire signed [30:0] half_step = 31'(dac_out) * 31'sd181;
wire signed [26:0] boosted = status[13]
	? 27'(half_step >>> (3'd7 - {1'b0, boost_octaves}))
	: 27'(dac_out) <<< boost_octaves;
wire signed [26:0] rounded = (boosted + 27'sd8) >>> 4;
wire signed [15:0] audio_sample = rounded > 27'sd32767 ? 16'sh7FFF :
                                 rounded < -27'sd32768 ? 16'sh8000 : rounded[15:0];

assign AUDIO_L   = audio_sample;
assign AUDIO_R   = audio_sample;
assign AUDIO_S   = 1;
assign AUDIO_MIX = 0;

///////////////////////   EDITOR   ///////////////////////////////

// The on-screen editor (docs/UI_EDITOR_PLAN.md): a second HD6303 with our
// own program reads the DX7's RAM and draws the screen. It runs at clk/4
// (12.5 MHz E) and does not wait for the firmware, so it can say when
// that is missing.
reg  [1:0] ed_div = 0;
reg        ce_ed = 0;
always @(posedge clk_sys) begin
	ed_div <= ed_div + 1'd1;
	ce_ed  <= ed_div == 2'd0;
end

reg [4:0] ed_reset_cnt = 5'd31;
always @(posedge clk_sys)
	if (RESET | status[0] | buttons[1] | bank_busy | nv_busy) ed_reset_cnt <= 5'd31;
	else if (ed_reset_cnt) ed_reset_cnt <= ed_reset_cnt - 5'd1;

wire  [7:0] scr_ch, scr_at;
wire [10:0] scr_a;
wire  [3:0] border;
wire [12:0] bmp_a;
wire  [5:0] bmp_q;
wire        vblank;
// Keep the message visible for four seconds after the file picker closes.
// The seed is empty. Restored memory and firmware writes (including
// MIDI dumps) count too. A cartridge is handled independently.
reg bank_present = 0;
reg [7:0] load_frames = 0;
reg [7:0] error_frames = 0;
reg prev_blank;
wire bank_error = |error_frames;
always @(posedge clk_sys) begin
	prev_blank <= vblank;
	if (nv_we && nv_a == 0) bank_present <= |nv_d;
	else if (ram_we && !ram_wa[12] && |ram_wd) bank_present <= 1;
	if (bank_we && bank_addr == 13'h10AF) begin
		bank_present <= 1;
		load_frames <= 240;
	end else if (bank_rejected || RESET) load_frames <= 0;
	else if (|load_frames && vblank && !prev_blank && !OSD_STATUS)
		load_frames <= load_frames - 1'b1;
	if (bank_rejected) error_frames <= 8'd240;
	else if (bank_busy || RESET) error_frames <= 0;
	else if (bank_error && vblank && !prev_blank && !OSD_STATUS)
		error_frames <= error_frames - 1'b1;
end

// The joypad always drives the editor, whoever has the PC keyboard
wire       pad_valid, pad_take;
wire [8:0] pad_code;
dx7_pad pad
(
	.clk(clk_sys), .reset(|ed_reset_cnt), .joy(joystick_0[11:0]),
	.valid(pad_valid), .code(pad_code), .take(pad_take)
);

dx7_editor editor
(
	.clk(clk_sys), .reset(|ed_reset_cnt), .ce(ce_ed),
	.dx_a(ed_a), .dx_q(ed_q),
	.cart_in(cart_in), .cart_a(ed_cart_a), .cart_q(ed_cart_q),
	.bank_error(bank_error), .vblank(vblank), .rom_ok(rom_ok), .led_l(led_l), .led_r(led_r),
	.consume(consume), .shifted(shifted), .naming(naming), .voices(voices), .piano(piano),
	.bank_present(bank_present), .bank_loaded(|load_frames),
	.key(ps2_key), .key_en(kbd_ed), .sw_inj(sw_ed), .card_open(card_open),
	.slider(slider), .slider_wr(slider_wr), .slider_data(slider_data),
	.pad_valid(pad_valid), .pad_code(pad_code), .pad_take(pad_take),
	.scr_a(scr_a), .scr_ch(scr_ch), .scr_at(scr_at), .border(border),
	.bmp_a(bmp_a), .bmp_q(bmp_q)
);

///////////////////////   VIDEO   ////////////////////////////////

wire ce_pix, hs, vs, de;
wire [7:0] r, g, b;
wire [9:0] x, y;
wire overlay;
wire [23:0] monitor_rgb;
dx7_play_display play_display (
	.clk(clk_sys), .ce(ce_pix), .x(x), .y(y), .gate(gates),
	.voices(voices), .piano(piano), .midi_act(LED_USER), .octave(octave),
	.pressed(pressed), .sustain(sustain), .velocity(velocity),
	.ram_we(ram_we), .ram_a(ram_wa), .ram_d(ram_wd),
	.overlay(overlay), .rgb(monitor_rgb)
);

dx7_video video
(
	.piano(piano),
	.clk(clk_sys), .ce_pix(ce_pix), .hs(hs), .vs(vs), .de(de),
	.x(x), .y(y),
	.r(r), .g(g), .b(b), .vblank(vblank),
	// 240p by default; MiSTer.ini forced_scandoubler=1 means "always
	// 31 kHz", so it keeps 480p.
	.tv15k(~status[16] & ~forced_scandoubler),
	.scr_a(scr_a), .scr_ch(scr_ch), .scr_at(scr_at), .border(border),
	.bmp_a(bmp_a), .bmp_q(bmp_q),
	.dd_a(lcd_dd_a), .dd_q(lcd_dd_q), .cg_a(lcd_cg_a), .cg_q(lcd_cg_q),
	.lcd_on(lcd_on), .lcd_cursor(lcd_cursor), .lcd_blink(lcd_blink),
	.lcd_cursor_idx(lcd_cursor_idx),
	.led_l(led_l), .led_r(led_r)
);

assign CLK_VIDEO = clk_sys;
assign CE_PIXEL  = ce_pix;
assign VGA_DE    = de;
assign VGA_HS    = hs;
assign VGA_VS    = vs;
assign {VGA_R, VGA_G, VGA_B} = overlay ? monitor_rgb : {r, g, b};

// LED: MIDI in activity
reg [21:0] led_t;
reg        rx_q;
always @(posedge clk_sys) begin
	rx_q <= midi_rx;
	if (rx_q && !midi_rx) led_t <= '1;
	else if (led_t) led_t <= led_t - 1'd1;
end
assign LED_USER = |led_t;

endmodule
