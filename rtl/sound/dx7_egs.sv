// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// YM21290 EGS model: frequency numbers and operator envelopes for the 96
// OPS slots, driven by the v1.8 firmware's register writes.
//
// Envelope behaviour follows Raph Levien's measurements (msfa) and our own
// recordings of a TX7; sim/egs_model.py is the bit-exact Python reference and
// documents every derived constant. Each slot is updated once per sample,
// when the OPS asks for it, in a four-clock pipeline that starts on the
// clock after ce and leaves ec ready well before the next ce (every 10-11
// clocks at 50 MHz).
//
// Registers (firmware writes):
//   00-1F voice pitch, 20-2B operator pitch (bit 0 of the low byte =
//   fixed), 30-35 detune (sign-magnitude, bit 3 = minus), 40-57 EG
//   rates 0-63 and 60-77
//   EG levels 0-63 (attenuation, 1.5 dB steps) at op * 4 + stage,
//   80-DF total level per slot (attenuation, 0.375 dB steps, $FF = off),
//   E0-E5 rate scaling (2-0) and AMS (4-3), F0 amp mod (attenuation in
//   32nds of an octave, from the firmware's TABLE_AMP_MOD),
//   F1 key event (bit 0 on, bit 1 off, 5-2 voice), F2/F3 pitch mod.
module dx7_egs (
	input  logic        clk,
	input  logic        reset,
	input  logic        ce,
	input  logic        we,
	input  logic [7:0]  addr,
	input  logic [7:0]  data,
	input  logic [6:0]  slot,   // operator 6 first, 16 voices per operator
	output logic [13:0] f,
	output logic [11:0] ec,
	output logic        kon,
	output logic [15:0] gate
);
	localparam logic signed [16:0] RATIO_BIAS = 17'sd960;
	localparam logic signed [16:0] FIXED_BIAS = 17'sd1024;

	// Envelope constants, Q8 log2 levels (see sim/egs_model.py)
	localparam logic [11:0] LEVEL_TOP = 12'd4080;  // L 99, TL 0
	localparam logic [11:0] QUIET     = 12'd1536;  // coarse attack below
	localparam logic [11:0] SILENT    = 12'd1;     // lowest target
	localparam logic [1:0]  RUN_ON    = 2'd3;      // see n_run below
	localparam logic [11:0] RELEASED  = 12'd16;    // a release ends below

	// Voice pitches where rate scaling starts and detune ends
	localparam logic [13:0] RATE_BASE  = 14'd3968;
	localparam logic [13:0] DETUNE_TOP = 14'd12056;

	logic [13:0] voice_pitch [16];
	logic [7:0]  voice_high [16];
	logic [13:0] op_pitch [6];
	logic [7:0]  op_high [6];
	logic [5:0]  fixed_mode;
	logic [7:0]  mod_high;
	logic signed [11:0] pitch_mod;
	logic [7:0]  total_level [96];
	logic [5:0]  eg_rate [24];
	logic [5:0]  eg_level [24];
	logic [2:0]  rate_scale [6];
	logic [1:0]  ams [6];
	logic [3:0]  detune [6];
	logic [7:0]  amp_mod;

	logic [15:0] key_pending, key_frame;
	logic [95:0] on_req, off_req;

	wire [3:0] voice = slot[3:0];
	wire [2:0] op = slot[6:4];
	wire [3:0] key_voice = data[5:2];

	// ------------------------------------------------------ frequency
	// Decode Q10 log pitch. The OPS plays 0.749 * 2^(F / 1024) Hz. The
	// ratio path is calibrated so A4 at 1.00 yields the 440 Hz test tone's
	// F. A fixed pitch is 1024 * log2(Hz) + 1451 (the firmware's $16AC >> 2
	// is 1 Hz), so F = pitch - 1451 + 1024 * log2(1 / 0.749) = pitch - 1024,
	// covering the DX7's 1 Hz to 9772 Hz within F 427 to 13998.
	wire signed [16:0] base_pitch = $signed({3'b000, voice_pitch[voice]});
	wire signed [16:0] operator_pitch = $signed({3'b000, op_pitch[op]});
	// Detune falls by 1/16 F unit per step and quarter octave. The slot is
	// stable for many clocks, so this may take two of them.
	logic [13:0] det_x;
	logic [4:0]  det_mag;
	always_ff @(posedge clk) begin
		det_x   <= voice_pitch[voice] < DETUNE_TOP
			? DETUNE_TOP - voice_pitch[voice] : 14'd0;
		det_mag <= 5'((17'(detune[op][2:0]) * 17'(det_x)) >> 12);
	end
	wire signed [16:0] det = detune[op][3] ? -$signed({12'b0, det_mag})
		: $signed({12'b0, det_mag});
	wire signed [16:0] log_pitch = det + (fixed_mode[op] ? operator_pitch - FIXED_BIAS
		: base_pitch + operator_pitch + 17'(pitch_mod) - RATIO_BIAS);
	assign f = log_pitch < 0 ? 14'd0
		: log_pitch > 17'sd15359 ? 14'd15359 : log_pitch[13:0];
	assign kon = op == 0 ? key_pending[voice] : key_frame[voice];

	// ------------------------------------------------------ envelope state
	// Per slot: release due in the next sample, samples left at the old
	// rate, level and stage (stored with bit 2 inverted, so a cleared RAM
	// reads as stage 4 = finished).
	typedef struct packed {
		logic        off;
		logic [1:0]  run;
		logic [11:0] level;
		logic [2:0]  stage_x;
	} eg_t;

	logic [$bits(eg_t)-1:0] st_ram [96];  // a plain vector for M10K inference
	eg_t        st_q, st_d;
	logic       st_we;
	logic [6:0] st_wa;

	// M10K powers up as zeros; only the simulator needs this
	// synthesis translate_off
	initial for (int i = 0; i < 96; i++) st_ram[i] = '0;
	// synthesis translate_on

	always @(posedge clk) begin           // not always_ff: initial clears it
		if (st_we) st_ram[st_wa] <= st_d;
		st_q <= st_ram[slot];
	end

	// Clear sweep after reset so that no envelope survives a core reset.
	logic [6:0] clr_a;
	logic       clr;

	function automatic logic [11:0] target_of(input logic [5:0] lev,
		input logic [7:0] tl);
		logic signed [14:0] t;
		t = $signed({3'b000, LEVEL_TOP}) - $signed({3'b000, lev, 6'b0})
			- $signed({3'b000, tl, 4'b0});
		return t < 15'sd1 ? SILENT : t[11:0];
	endfunction

	// Step of a rate in sample n: 0.2819 dB/s at rate 0, doubling every 4
	// rates. Below 48 a step of 1 on some samples, else 1 or 2 << (q / 4 - 12).
	logic [13:0] n;
	function automatic logic [4:0] inc_of(input logic [5:0] q,
		input logic [13:0] cnt);
		logic [7:0]  ticks;
		logic [3:0]  twos;
		logic [13:0] c;
		case (q[1:0])
			2'd0: begin ticks = 8'hAA; twos = 4'b0000; end
			2'd1: begin ticks = 8'hEA; twos = 4'b1000; end
			2'd2: begin ticks = 8'hEE; twos = 4'b1010; end
			default: begin ticks = 8'hFE; twos = 4'b1110; end
		endcase
		// The tick's position moves down to c[13:11] from n[k+2:k], k = 11 - q/4
		c = cnt << q[5:2];
		if (q[5:4] == 2'b11)
			return (twos[cnt[1:0]] ? 5'd2 : 5'd1) << q[3:2];
		return {4'd0, c[10:0] == 11'd0 && ticks[c[13:11]]};
	endfunction

	always_ff @(posedge clk)
		if (reset) n <= 14'd0;
		else if (p3 && s3 == 7'd95) n <= n + 14'd1;

	// Pipeline, one pass per slot per sample (the OPS moves `slot` on ce):
	// p0: state RAM read of the new slot;
	// p1: stage after key events, register lookups;
	// p2: targets, rate, hold entry;
	// p3: level update, stage advance, write back, ec.
	logic       p0, p1, p2, p3;
	logic [6:0] s1, s2, s3;

	// p1 registers
	logic [11:0] a_level;
	logic [1:0]  a_run;
	logic [2:0]  a_stage;
	logic        a_active;
	logic        a_start, a_off;
	logic [5:0]  a_lcur, a_rate;
	logic [7:0]  a_tl;
	logic [5:0]  a_rs;
	logic [1:0]  a_ams;

	// p2 registers
	logic [11:0] b_level;
	logic [1:0]  b_run;
	logic [2:0]  b_stage;
	logic        b_active, b_off;
	logic        b_start, b_due;
	logic [10:0] b_am;
	logic [11:0] b_tcur;
	logic [4:0]  b_inc;

	// p1 combinational
	wire [2:0]  q_stage = st_q.stage_x ^ 3'b100;
	wire        q_on = on_req[slot], q_off = off_req[slot];
	wire [2:0]  e_stage = q_on ? 3'd0 : st_q.off ? 3'd3 : q_stage;
	wire [4:0]  e_idx = {op, 2'b00} + e_stage[1:0];
	// The first sample after a key-on still runs at the old stage's rate
	wire [1:0]  r_stage = !q_on ? e_stage[1:0]
		: q_stage[2] ? 2'd3 : q_stage[1:0];
	wire [4:0]  r_idx = {op, 2'b00} + r_stage;
	wire [13:0] kx = voice_pitch[voice] < RATE_BASE ? 14'd0
		: voice_pitch[voice] - RATE_BASE;
	wire [16:0] rs_full = 17'(rate_scale[op]) * 17'(kx);

	// p2 combinational
	wire [11:0] a_target = target_of(a_lcur, a_tl);
	wire [6:0]  q_sum = {1'b0, a_rate} + {1'b0, a_rs};
	wire [5:0]  q_eff = q_sum > 7'd63 ? 6'd63 : q_sum[5:0];

	// p3 combinational. No clamp at the target: the next stage starts from
	// where this one stepped across.
	wire [11:0] n_inv  = ~b_level;
	// Short corrections after stage 1 take steps of 8 at most (a fit to the
	// TX7's levels, see sim/egs_model.py)
	wire        n_near = b_stage != 3'd0 && b_tcur - b_level < 12'd32;
	wire [4:0]  n_step = n_near && b_inc > 5'd8 ? 5'd8 : b_inc;
	wire [16:0] n_prod = 17'(n_inv) * 17'(n_step);
	wire [11:0] n_rise = b_level + 12'd1
		+ (b_level < QUIET ? 12'(n_inv[11:3]) : 12'(n_prod[16:8]));
	wire [11:0] n_fall = b_level < 12'(b_inc) ? 12'd0
		: b_level - 12'(b_inc);
	wire        rising = b_level < b_tcur;

	logic [11:0] n_level;
	logic        n_adv;
	logic [1:0]  n_run;
	logic [11:0] ec_r;

	always_comb begin
		n_level = b_level;
		n_adv   = 1'b0;
		n_run   = b_run;
		// A rise to silence ends at 512. The old rate then runs on for
		// RUN_ON samples before the next stage takes over. Audible rises
		// don't do this (a fit to the TX7, see sim/egs_model.py).
		if (b_start)
			n_level = n_fall;
		else if (b_active && b_run != 2'd0) begin
			n_level = n_fall;
			n_run   = b_run - 2'd1;
			n_adv   = b_run == 2'd1;
		end else if (b_active && b_inc != 5'd0) begin
			n_level = rising ? n_rise : n_fall;
			n_adv   = rising ? n_rise >= b_tcur : n_fall < b_tcur;
			if (rising && n_adv && b_tcur == SILENT) begin
				n_adv = 1'b0;
				n_run = RUN_ON;
			end
		end else if (b_stage == 3'd0 && b_level == 12'd0 && b_tcur == SILENT)
			// A silent first stage at silence ends without a step
			n_adv = 1'b1;
	end

	always_comb begin
		st_d.off     = b_due;
		st_d.run     = n_run;
		st_d.level   = n_level;
		st_d.stage_x = (b_stage + 3'(n_adv)) ^ 3'b100;
		if (clr) st_d = '0;
		st_we = clr || p3;
		st_wa = clr ? clr_a : s3;
	end

	assign ec = ec_r;

	always_ff @(posedge clk) begin
		p0 <= ce && !clr;
		p1 <= p0;
		p2 <= p1;
		p3 <= p2;
		s1 <= slot;
		s2 <= s1;
		s3 <= s2;

		if (p1) begin
			a_level  <= st_q.level;
			a_run    <= q_on || st_q.off ? 2'd0 : st_q.run;
			a_start  <= q_on;
			a_off    <= q_off;
			a_stage  <= e_stage;
			// A held note must not start its release before it is due
			a_active <= e_stage < 3'd3
				|| (e_stage == 3'd3 && !gate[voice] && !q_off);
			a_lcur   <= eg_level[e_idx];
			a_rate   <= eg_rate[r_idx];
			a_tl     <= total_level[slot];
			a_rs     <= rs_full[16:11];
			a_ams    <= ams[op];
		end

		if (p2) begin
			b_level  <= a_level;
			b_run    <= a_run;
			b_stage  <= a_stage;
			b_active <= a_active && a_stage != 3'd4;
			b_start  <= a_start;
			b_due    <= a_off;
			b_tcur   <= a_stage == 3'd3 && a_target < RELEASED ? RELEASED
				: a_target;
			b_inc    <= inc_of(q_eff, n);
			b_off    <= a_tl == 8'hFF;
			// AMS 1, 2, 3: a quarter, half and all of the amp mod
			b_am     <= a_ams == 2'd0 ? 11'd0
				: {amp_mod, 3'b0} >> (2'd3 - a_ams);
		end

		// Amp mod lowers the output only, not the envelope state.
		if (p3) ec_r <= b_off || {1'b0, b_am} >= {1'b0, n_level} ? 12'd0
			: n_level - 12'(b_am);

		if (reset) begin
			clr   <= 1'b1;
			clr_a <= 7'd0;
			ec_r  <= 12'd0;
		end else if (clr) begin
			clr_a <= clr_a + 7'd1;
			if (clr_a == 7'd95) clr <= 1'b0;
		end
	end

	// ------------------------------------------------------ registers
	always_ff @(posedge clk) begin
		if (reset) begin
			gate        <= '0;
			key_pending <= '0;
			key_frame   <= '0;
			fixed_mode  <= '0;
			amp_mod     <= '0;
			mod_high    <= '0;
			pitch_mod   <= '0;
			on_req      <= '0;
			off_req     <= '0;
			for (int i = 0; i < 16; i++) begin
				voice_pitch[i] <= '0;
				voice_high[i]  <= '0;
			end
			for (int i = 0; i < 6; i++) begin
				op_pitch[i]   <= '0;
				op_high[i]    <= '0;
				rate_scale[i] <= '0;
				ams[i]        <= '0;
				detune[i]     <= '0;
			end
			for (int i = 0; i < 24; i++) begin
				eg_rate[i]  <= '0;
				eg_level[i] <= 6'd63;
			end
			for (int i = 0; i < 96; i++) total_level[i] <= 8'hFF;
		end else begin
			// Latch key sync at the first slot, giving all six operators
			// the same state for a frame.
			if (ce && op == 0) begin
				key_frame[voice]   <= key_pending[voice];
				key_pending[voice] <= 1'b0;
			end

			// Key events are consumed by the slot's pass in p1. A key-off
			// waits in the state for one more sample, so a reset pulse
			// covers two or three of them, as on the TX7.
			if (p1) begin
				on_req[slot]  <= 1'b0;
				off_req[slot] <= 1'b0;
			end

			if (we) begin
				if (addr < 8'h20) begin
					if (!addr[0]) voice_high[addr[4:1]] <= data;
					else voice_pitch[addr[4:1]] <= {voice_high[addr[4:1]], data[7:2]};
				end else if (addr < 8'h2C) begin
					if (!addr[0]) op_high[addr[3:1]] <= data;
					else begin
						op_pitch[addr[3:1]]   <= {op_high[addr[3:1]], data[7:2]};
						fixed_mode[addr[3:1]] <= data[0];
					end
				end else if (addr >= 8'h30 && addr < 8'h36) begin
					detune[addr[2:0]] <= data[3:0];
				end else if (addr >= 8'h40 && addr < 8'h58) begin
					eg_rate[addr[4:0]] <= data[5:0];
				end else if (addr >= 8'h60 && addr < 8'h78) begin
					eg_level[addr[4:0]] <= data[5:0];
				end else if (addr >= 8'h80 && addr < 8'hE0) begin
					total_level[addr[6:0]] <= data;
				end else if (addr >= 8'hE0 && addr < 8'hE6) begin
					rate_scale[addr[2:0]] <= data[2:0];
					ams[addr[2:0]]        <= data[4:3];
				end else if (addr == 8'hF0) begin
					amp_mod <= data;
				end else if (addr == 8'hF1 && |data[1:0]
						&& (!data[1] || gate[key_voice])) begin
					// The firmware sends off before on, even on an idle voice.
					// Restarting a finished release can lift 0 to 512 and
					// reverse the direction of the next silent attack.
					gate[key_voice]        <= data[0] && !data[1];
					key_pending[key_voice] <= data[0] && !data[1];
					for (int k = 0; k < 6; k++) begin
						// A key-on that no sample has seen yet still counts
						if (!data[1]) on_req[k * 16 + key_voice] <= 1'b1;
						off_req[k * 16 + key_voice] <= data[1];
					end
				end else if (addr == 8'hF2) begin
					mod_high <= data;
				end else if (addr == 8'hF3) begin
					// Yamaha v1.8 writes +/- $4000 per octave at F2/F3
					// (12-semitone bend). Convert signed Q14 to OPS Q10.
					pitch_mod <= $signed({mod_high, data[7:4]});
				end
			end
		end
	end
endmodule
