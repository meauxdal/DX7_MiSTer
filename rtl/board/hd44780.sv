// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// hd44780.sv - Hitachi HD44780 LCD controller, as far as the DX7 firmware
// uses it: 8-bit bus, 16x2 display, instruction set per the data sheet
// (refs/HD44780U_(LCD-II)_datasheet_*.pdf). Matches the HD44780 class in
// sim/dx7_board.py.
//
// Bus: a write is latched when E falls with RW low (RS and data as they
// were while E was high). With E and RW high the chip drives the bus: RS
// low = busy flag (never busy here) and address counter, RS high = the RAM
// byte at the address counter, which then steps when E falls.
//
// Not modelled: busy time (the flag is always 0), display shift
// (the firmware's entry mode does not shift), 5x10 font, 1-line mode.
//
// The video side reads DDRAM (index 0-39 line 1, 40-79 line 2) and CGRAM
// through its own synchronous ports.

module hd44780 (
	input  logic       clk,
	input  logic       reset,

	input  logic       rs,
	input  logic       rw,
	input  logic       e,
	input  logic [7:0] db_in,
	output logic [7:0] db_out,       // valid while e & rw

	input  logic [6:0] dd_a,         // video: DDRAM index 0-79
	output logic [7:0] dd_q,
	input  logic [5:0] cg_a,         // video: CGRAM byte (char * 8 + row)
	output logic [4:0] cg_q,
	output logic       disp_on,
	output logic       cursor_on,
	output logic       blink_on,
	output logic [6:0] cursor_idx    // DDRAM index of the address counter
);
	logic [7:0] ddram [80];
	logic [4:0] cgram [64];
	logic [6:0] ac;
	logic       to_cg, inc;
	logic       e_q, rs_q, rw_q;
	logic [7:0] db_q;

	// addresses $00-$27 and $40-$67; anything else maps to 127 (no RAM)
	function automatic logic [6:0] dd_idx(input logic [6:0] a);
		if (a[5:0] >= 6'd40) return 7'd127;
		return {1'b0, a[5:0]} + (a[6] ? 7'd40 : 7'd0);
	endfunction

	function automatic logic [6:0] step(input logic [6:0] a,
	                                    input logic cg, input logic up);
		if (cg)
			return {1'b0, up ? a[5:0] + 6'd1 : a[5:0] - 6'd1};
		if (up)
			return a == 7'h27 ? 7'h40 : a + 7'd1;
		return a == 7'h40 ? 7'h27 : a - 7'd1;
	endfunction

	wire [6:0] ac_dd = dd_idx(ac);

	always_comb begin
		if (!rs)
			db_out = {1'b0, ac};
		else if (to_cg)
			db_out = {3'b000, cgram[ac[5:0]]};
		else
			db_out = ac_dd < 7'd80 ? ddram[ac_dd] : 8'h20;
	end

	assign cursor_idx = ac_dd;

	always_ff @(posedge clk) begin
		dd_q <= ddram[dd_a < 7'd80 ? dd_a : 7'd0];
		cg_q <= cgram[cg_a];
	end

	always_ff @(posedge clk) begin
		e_q <= e;
		if (e) begin
			rs_q <= rs;
			rw_q <= rw;
			db_q <= db_in;
		end
		if (reset) begin
			ac        <= 7'd0;
			to_cg     <= 1'b0;
			inc       <= 1'b1;
			disp_on   <= 1'b0;
			cursor_on <= 1'b0;
			blink_on  <= 1'b0;
		end else if (e_q && !e) begin
			if (rw_q) begin
				if (rs_q) ac <= step(ac, to_cg, inc);
			end else if (rs_q) begin
				if (to_cg)
					cgram[ac[5:0]] <= db_q[4:0];
				else if (ac_dd < 7'd80)
					ddram[ac_dd] <= db_q;
				ac <= step(ac, to_cg, inc);
			end else begin
				casez (db_q)
					8'b1???????: begin ac <= db_q[6:0]; to_cg <= 1'b0; end
					8'b01??????: begin ac <= {1'b0, db_q[5:0]}; to_cg <= 1'b1; end
					8'b001?????: ;                       // function set
					8'b00010???: ac <= step(ac, to_cg, db_q[2]); // cursor left/right
					8'b00001???: begin
						disp_on   <= db_q[2];
						cursor_on <= db_q[1];
						blink_on  <= db_q[0];
					end
					8'b000001??: inc <= db_q[1];
					8'b0000001?: begin ac <= 7'd0; to_cg <= 1'b0; end
					8'b00000001: begin
						for (int i = 0; i < 80; i++) ddram[i] <= 8'h20;
						ac <= 7'd0; to_cg <= 1'b0; inc <= 1'b1;
					end
					default: ;
				endcase
			end
		end
	end
endmodule
