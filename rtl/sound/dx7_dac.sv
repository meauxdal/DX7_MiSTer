// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// DAC board of the DX7: BA9221 with its scaler (IC41), volume steps (IC46),
// two sample-and-holds (IC52) and the 16 kHz low-pass (IC54). The circuit
// and where each value comes from: docs/DAC_PLAN.md.
//
// The OPS delivers its 16 voices in a burst. This module plays them back
// evenly, one every 6 ce (785.5 kHz), as the chip's output latches do.
// Even and odd voices load the two holds, whose sum goes through the
// filter: one pole, then two state-variable sections, with the analog
// poles mapped to exp(p*T). With filter = 0 the output is the plain sum of
// the 16 voices, once per sample, at the same pass-band level.
//
// One multiplier does everything: 9 operations of 3 clk per voice slot.
// ce pulses must be at least 5 clk apart. sim/dac_model.py derives the
// constants and is the bit-exact reference (sh sim/run_dac.sh).

module dx7_dac (
	input  logic               clk,
	input  logic               reset,
	input  logic               ce,        // OPS clock, 4.71325 MHz

	input  logic [11:0]        da,
	input  logic [3:0]         sf,        // one-hot, sf[n] = divide by 2^n
	input  logic [3:0]         da_voice,
	input  logic               da_stb,

	input  logic [2:0]         volume,    // $280A latch as written
	input  logic               filter,

	output logic signed [21:0] audio,     // sum of the voices / 4, Q4
	output logic               audio_stb
);

	localparam logic signed [17:0] A1 = 18'sd3463;
	localparam logic signed [17:0] F1 = 18'sd5939;
	localparam logic signed [17:0] Q1 = 18'sd63066;
	localparam logic signed [17:0] F2 = 18'sd8360;
	localparam logic signed [17:0] Q2 = 18'sd15783;
	localparam logic signed [17:0] GLIDE = 18'sd89;   // 150K * 0.1 uF

	// The latch drives the 4051 with D0 on its high select input, so the
	// step is the bit-reversed latch value. 0 is off, 7 is full level.
	function automatic logic [16:0] level(input logic [2:0] latch);
		case ({latch[0], latch[1], latch[2]})
			3'd0: level = 17'd0;
			3'd1: level = 17'd1368;
			3'd2: level = 17'd2736;
			3'd3: level = 17'd5199;
			3'd4: level = 17'd9714;
			3'd5: level = 17'd19018;
			3'd6: level = 17'd35436;
			3'd7: level = 17'd65536;
		endcase
	endfunction

	// ------------------------------------------------- voice playback
	logic [15:0] vbuf [16];
	logic [3:0]  pv;                      // voice to play next
	logic [2:0]  div;
	logic        run;
	wire         tick = ce && run && div == 3'd0;

	wire  [15:0]        vq   = vbuf[pv];
	wire  signed [14:0] mant = $signed({vq[15:4], 3'b000});
	logic signed [14:0] v;                // voice at its original level
	always_comb begin
		case (vq[3:0])
			4'b0010: v = mant >>> 1;
			4'b0100: v = mant >>> 2;
			4'b1000: v = mant >>> 3;
			default: v = mant;
		endcase
	end

	logic signed [14:0] hold [2];
	logic signed [19:0] sum, dry;

	// --------------------------------------------------------- filter
	// States hold voice units with 12 fraction bits and 3 bits of headroom.
	logic signed [30:0] y1, l1, b1, l2, b2, t;
	logic signed [30:0] gain;             // Q28
	logic signed [30:0] target;
	logic               flt, first, busy;
	logic [3:0]         op;
	logic [1:0]         ph;

	logic signed [30:0] ma, a;
	logic signed [17:0] mc, c;
	logic signed [48:0] prod;

	wire signed [15:0] held  = 16'(hold[0]) + 16'(hold[1]);
	wire signed [30:0] x     = 31'(held) <<< 12;
	wire signed [48:0] prodr = prod + 49'sd32768;
	wire signed [30:0] r     = prodr[46:16];
	wire signed [30:0] dg    = prod[46:16];
	wire signed [48:0] prodo = prod + 49'sd4194304;
	wire signed [25:0] o     = prodo[48:23];

	always_comb begin
		case (op)
			4'd0:    begin ma = target - gain; mc = GLIDE; end
			4'd1:    begin ma = x - y1;        mc = A1;    end
			4'd2:    begin ma = b1;            mc = F1;    end
			4'd3:    begin ma = b1;            mc = Q1;    end
			4'd4:    begin ma = y1 - l1 - t;   mc = F1;    end
			4'd5:    begin ma = b2;            mc = F2;    end
			4'd6:    begin ma = b2;            mc = Q2;    end
			4'd7:    begin ma = l1 - l2 - t;   mc = F2;    end
			default: begin
				ma = flt ? l2 : 31'(dry) <<< 9;
				mc = 18'(gain >>> 12);
			end
		endcase
	end

	always_ff @(posedge clk) begin
		audio_stb <= 1'b0;

		if (da_stb) vbuf[da_voice] <= {da, sf};

		if (reset) begin
			pv     <= 4'd0;
			div    <= 3'd0;
			run    <= 1'b0;
			busy   <= 1'b0;
			op     <= 4'd0;
			ph     <= 2'd0;
			hold[0] <= 15'sd0;
			hold[1] <= 15'sd0;
			sum    <= 20'sd0;
			dry    <= 20'sd0;
			y1     <= 31'sd0;
			l1     <= 31'sd0;
			b1     <= 31'sd0;
			l2     <= 31'sd0;
			b2     <= 31'sd0;
			t      <= 31'sd0;
			gain   <= 31'sd0;
			target <= 31'sd0;
			flt    <= 1'b0;
			first  <= 1'b0;
			audio  <= 22'sd0;
		end else begin
			// Voice 0 of the burst starts a new sample.
			if (da_stb && da_voice == 4'd0) begin
				run <= 1'b1;
				div <= 3'd0;
				pv  <= 4'd0;
			end else if (ce && run)
				div <= (div == 3'd5) ? 3'd0 : div + 3'd1;

			if (tick) begin
				pv          <= pv + 4'd1;
				hold[pv[0]] <= v;
				first       <= pv == 4'd0;
				busy        <= 1'b1;
				op          <= 4'd0;
				ph          <= 2'd0;
				if (pv == 4'd0) begin
					dry    <= sum;
					sum    <= 20'(v);
					flt    <= filter;
					target <= $signed({2'b00, level(volume), 12'd0});
				end else
					sum    <= sum + 20'(v);
			end else if (busy) begin
				case (ph)
				2'd0: begin
					a  <= ma;
					c  <= mc;
					ph <= 2'd1;
				end
				2'd1: begin
					prod <= a * c;
					ph   <= 2'd2;
				end
				default: begin
					ph <= 2'd0;
					op <= op + 4'd1;
					case (op)
						4'd0: if (first) gain <= (dg == 0) ? target : gain + dg;
						4'd1: y1 <= y1 + r;
						4'd2: l1 <= l1 + r;
						4'd3: t  <= r;
						4'd4: b1 <= b1 + r;
						4'd5: l2 <= l2 + r;
						4'd6: t  <= r;
						4'd7: b2 <= b2 + r;
						default: begin
							audio <= (o > 26'sd2097151)  ? 22'sh1FFFFF :
							         (o < -26'sd2097152) ? 22'sh200000 : 22'(o);
							audio_stb <= 1'b1;
							busy      <= 1'b0;
						end
					endcase
				end
				endcase
			end
		end
	end

endmodule
