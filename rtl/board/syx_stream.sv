// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// syx_stream.sv - plays a voice file from the OSD into the DX7's MIDI
// input, as if a computer sent it over the DIN socket, so the firmware's
// own SysEx receive code loads it.
//
// .syx files are sent as they are. A raw 4096-byte cartridge dump (.rom,
// .bin) is wrapped into a 32-voice bulk dump: F0 43 00 09 20 00, the 4096
// bytes, the checksum (two's complement of the 7-bit sum), F7. Raw files
// of any other size are ignored.
//
// Bytes go out at 31250 baud, 8N1, with one stop bit of gap. The firmware
// only accepts a bulk dump with memory protect off (INT) and SYS INFO
// AVAIL set as on a real DX7.

module syx_stream #(
	parameter int CLK_HZ = 50_000_000
) (
	input  logic        clk,
	input  logic        reset,

	input  logic        dl,          // this file is downloading
	input  logic        raw,         // 1 = raw 4096-byte dump
	input  logic        wr,
	input  logic [13:0] addr,
	input  logic [7:0]  data,
	input  logic        hold,        // wait for the song player's MIDI cleanup

	output logic        tx,          // serial line, idle high
	output logic        busy
);
	localparam int BIT = CLK_HZ / 31250;

	(* ramstyle = "M10K" *) logic [7:0] buf_m [16384];
	logic [7:0]  buf_q;
	logic [14:0] len, pos;           // bytes stored / next to send
	logic        dl_q, raw_q, long;
	logic [6:0]  sum;

	always_ff @(posedge clk) begin
		if (wr)
			buf_m[addr] <= data;
		buf_q <= buf_m[pos[13:0] - (raw_q ? 14'd6 : 14'd0)];
	end

	// sender
	logic [3:0]  bitn;               // 0 idle, 1 start, 2-9 data, 10 stop
	logic [10:0] baud;
	logic [7:0]  sh;
	logic [14:0] total;
	logic        go;

	// byte at position p of the stream
	function automatic logic [7:0] wrap(input logic [14:0] p,
	                                    input logic [7:0] q,
	                                    input logic [6:0] s);
		case (p)
			15'd0:    return 8'hF0;
			15'd1:    return 8'h43;
			15'd2:    return 8'h00;
			15'd3:    return 8'h09;
			15'd4:    return 8'h20;
			15'd5:    return 8'h00;
			15'd4102: return {1'b0, 7'(-s)};
			15'd4103: return 8'hF7;
			default:  return q;
		endcase
	endfunction

	always_ff @(posedge clk) begin
		dl_q <= dl;
		if (reset) begin
			go   <= 1'b0;
			bitn <= 4'd0;
			tx   <= 1'b1;
			len  <= '0;
			long <= 1'b0;
			sum  <= '0;
		end else begin
			if (dl && !dl_q) begin               // new file: stop, start over
				go   <= 1'b0;
				bitn <= 4'd0;
				tx   <= 1'b1;
				len  <= '0;
				long <= 1'b0;
				sum  <= '0;
				raw_q <= raw;
			end
			if (dl && wr) begin
				if (addr[13:0] >= len[13:0]) len <= {1'b0, addr} + 15'd1;
				// Only raw cartridge dumps have a 4096-byte payload limit.
				if ((raw_q && addr >= 14'd4096) || addr == 14'h3FFF) long <= 1'b1;
				if (addr < 14'd4096) sum <= sum + data[6:0];
			end
			if (!dl && dl_q) begin               // download finished
				if (raw_q ? (len == 15'd4096 && !long) : (len != 0 && !long)) begin
					go    <= 1'b1;
					pos   <= '0;
					total <= raw_q ? 15'd4104 : len;
					baud  <= 11'd2;           // let buf_q catch up with pos

				end
			end
			if (go && !hold) begin
				if (baud != 0)
					baud <= baud - 11'd1;
				else begin
					baud <= 11'(BIT - 1);
					case (bitn)
						4'd0: begin                // start bit
							sh   <= raw_q ? wrap(pos, buf_q, sum) : buf_q;
							tx   <= 1'b0;
							bitn <= 4'd1;
						end
						4'd9: begin                // stop bit
							tx   <= 1'b1;
							bitn <= 4'd10;
						end
						4'd10: begin
							tx  <= 1'b1;
							pos <= pos + 15'd1;
							bitn <= 4'd0;
							if (pos + 15'd1 == total) go <= 1'b0;
						end
						default: begin             // data bits, LSB first
							tx   <= sh[0];
							sh   <= {1'b1, sh[7:1]};
							bitn <= bitn + 4'd1;
						end
					endcase
				end
			end
		end
	end

	assign busy = go;
endmodule
