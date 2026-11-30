// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Simulation stand-ins for the MiSTer framework blocks that DX7.sv uses.
// The hps_io outputs come from signals in tb_system.

module pll (input refclk, input rst, output outclk_0, output locked);
	assign outclk_0 = refclk;
	assign locked = 1'b1;
endmodule

module hps_io #(parameter CONF_STR = "", parameter WIDE = 0) (
	input              clk_sys,
	inout       [45:0] HPS_BUS,
	inout       [35:0] EXT_BUS,
	inout       [21:0] gamma_bus,
	output             forced_scandoubler,
	output       [1:0] buttons,
	output     [127:0] status,
	input       [15:0] status_menumask,
	output      [10:0] ps2_key,
	output             ioctl_download,
	output      [15:0] ioctl_index,
	output             ioctl_wr,
	output      [26:0] ioctl_addr,
	output       [7:0] ioctl_dout,
	input              ioctl_wait,
	output       [7:0] uart_mode
);
	assign forced_scandoubler = 1'b0;
	assign buttons        = 2'b00;
	assign status         = tb_system.status;
	assign ps2_key        = tb_system.ps2_key;
	assign ioctl_download = tb_system.ioctl_download;
	assign ioctl_index    = tb_system.ioctl_index;
	assign ioctl_wr       = tb_system.ioctl_wr;
	assign ioctl_addr     = tb_system.ioctl_addr;
	assign ioctl_dout     = tb_system.ioctl_dout;
	assign uart_mode      = 8'd3;
endmodule
