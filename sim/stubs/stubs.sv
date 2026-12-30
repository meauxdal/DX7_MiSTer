// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Simulation stand-ins for the MiSTer framework blocks that DX7.sv uses.
// The hps_io outputs come from signals in tb_system.

module pll (input refclk, input rst, output outclk_0, output locked);
	assign outclk_0 = refclk;
	assign locked = 1'b1;
endmodule

module hps_io #(parameter CONF_STR = "", parameter WIDE = 0,
                parameter VDNUM = 1) (
	input              clk_sys,
	inout       [45:0] HPS_BUS,
	inout       [35:0] EXT_BUS,
	inout       [21:0] gamma_bus,
	output             forced_scandoubler,
	output       [1:0] buttons,
	output     [127:0] status,
	input      [127:0] status_in,
	input              status_set,
	input       [15:0] status_menumask,
	output      [10:0] ps2_key,
	output      [31:0] joystick_0,
	output      [15:0] joystick_l_analog_0, joystick_r_analog_0,
	output       [7:0] joystick_lt_analog_0, joystick_rt_analog_0,
	output             ioctl_download,
	output      [15:0] ioctl_index,
	output             ioctl_wr,
	output      [26:0] ioctl_addr,
	output       [7:0] ioctl_dout,
	input              ioctl_wait,
	output       [1:0] img_mounted,
	output             img_readonly,
	output      [63:0] img_size,
	input       [31:0] sd_lba [2],
	input        [5:0] sd_blk_cnt [2],
	input        [1:0] sd_rd,
	input        [1:0] sd_wr,
	output       [1:0] sd_ack,
	output      [13:0] sd_buff_addr,
	output       [7:0] sd_buff_dout,
	input        [7:0] sd_buff_din [2],
	output             sd_buff_wr,
	output       [7:0] uart_mode
);
	assign forced_scandoubler = 1'b0;
	assign buttons        = 2'b00;
	assign status         = tb_system.status;
	assign ps2_key        = tb_system.ps2_key;
	assign joystick_0     = '0;
	assign joystick_l_analog_0 = '0;
	assign joystick_r_analog_0 = '0;
	assign joystick_lt_analog_0 = '0;
	assign joystick_rt_analog_0 = '0;
	assign ioctl_download = tb_system.ioctl_download;
	assign ioctl_index    = tb_system.ioctl_index;
	assign ioctl_wr       = tb_system.ioctl_wr;
	assign ioctl_addr     = tb_system.ioctl_addr;
	assign ioctl_dout     = tb_system.ioctl_dout;
	assign uart_mode      = 8'd3;
	// MiSTer takes over the options a core sets, except the reset bit
	reg status_set_q = 0;
	always @(posedge clk_sys) begin
		status_set_q <= status_set;
		if (status_set && !status_set_q)
			tb_system.status = {status_in[127:1], 1'b0};
	end
	hps_files files (.clk(clk_sys), .*);
endmodule
