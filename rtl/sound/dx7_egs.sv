// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// YM21290 EGS model: frequency numbers and operator envelopes for the 96
// OPS slots, driven by the v1.8 firmware's register writes.
//
// Envelope behaviour follows Raph Levien's measurements as used in Dexed
// (msfa env.cc); sim/egs_model.py is the bit-exact Python reference and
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
	localparam logic [11:0] LEVEL_TOP = 12'd3840;  // L 99, TL <= 4
	localparam logic [11:0] LEVEL_MIN = 12'd16;
	localparam logic [11:0] JUMP      = 12'd1716;  // attack starts here
	localparam logic [26:0] HOLD      = 27'(431) << 18; // equal levels
	localparam logic [26:0] HOLD_ATK  = 27'(22) << 18;  // L1 = 0 attack

	// Detune per step in 16ths of an F unit, by key group (voice pitch
	// [13:8]), from Dexed's measured ratio-mode curve; fixed mode uses 13.
	localparam logic [5:0] DETUNE [0:63] = '{
		6'd32, 6'd37, 6'd40, 6'd43, 6'd44, 6'd45, 6'd45, 6'd45, 6'd45, 6'd44, 6'd43, 6'd42, 6'd40, 6'd39, 6'd37, 6'd36,
		6'd34, 6'd32, 6'd31, 6'd29, 6'd27, 6'd26, 6'd24, 6'd23, 6'd22, 6'd20, 6'd19, 6'd18, 6'd17, 6'd16, 6'd14, 6'd14,
		6'd13, 6'd12, 6'd11, 6'd10, 6'd9, 6'd9, 6'd8, 6'd8, 6'd7, 6'd6, 6'd6, 6'd6, 6'd5, 6'd5, 6'd4, 6'd4,
		6'd4, 6'd3, 6'd3, 6'd3, 6'd3, 6'd2, 6'd2, 6'd2, 6'd2, 6'd2, 6'd2, 6'd2, 6'd1, 6'd1, 6'd1, 6'd1
	};
	localparam logic [5:0] DETUNE_FIXED = 6'd13;

	// AMS scale for the amp mod attenuation, in 256ths (Dexed's table).
	localparam logic [8:0] AMS_SCALE [0:3] = '{9'd0, 9'd66, 9'd109, 9'd256};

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
	wire [5:0]  det_step = fixed_mode[op] ? DETUNE_FIXED
		: DETUNE[voice_pitch[voice][13:8]];
	wire [8:0]  det_mag = (9'(detune[op][2:0]) * 9'(det_step) + 9'd8) >> 4;
	wire signed [16:0] det = detune[op][3] ? -$signed({8'b0, det_mag})
		: $signed({8'b0, det_mag});
	wire signed [16:0] log_pitch = det + (fixed_mode[op] ? operator_pitch - FIXED_BIAS
		: base_pitch + operator_pitch + 17'(pitch_mod) - RATIO_BIAS);
	assign f = log_pitch < 0 ? 14'd0
		: log_pitch > 17'sd15359 ? 14'd15359 : log_pitch[13:0];
	assign kon = op == 0 ? key_pending[voice] : key_frame[voice];

	// ------------------------------------------------------ envelope state
	// Per slot: level Q8.18, stage (stored with bit 2 inverted, so a
	// cleared RAM reads as stage 4 = finished), hold flag, hold counter.
	typedef struct packed {
		logic [29:0] level;
		logic [2:0]  stage_x;
		logic        hold;
		logic [26:0] cnt;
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
		return t < $signed({3'b000, LEVEL_MIN}) ? LEVEL_MIN : t[11:0];
	endfunction

	// Q8.18 increment per sample for a 0-63 rate: Dexed's 44.1 kHz step
	// (4 + q mod 4) << (q / 4 + 2), Q24, scaled by 230/256 = 44100/49096.
	function automatic logic [25:0] inc_of(input logic [5:0] q);
		logic [25:0] m;
		m = 26'((11'd4 + 11'(q[1:0])) * 11'd230) << q[5:2];
		return m >> 4;
	endfunction

	// Pipeline, one pass per slot per sample (the OPS moves `slot` on ce):
	// p0: state RAM read of the new slot;
	// p1: stage after key events, register lookups;
	// p2: targets, rate, hold entry;
	// p3: level update, stage advance, write back, ec.
	logic       p0, p1, p2, p3;
	logic [6:0] s1, s2, s3;

	// p1 registers
	logic [29:0] a_level;
	logic [2:0]  a_stage;
	logic        a_hold, a_entry, a_active;
	logic [26:0] a_cnt;
	logic [5:0]  a_lcur, a_lnext, a_rate;
	logic [7:0]  a_tl;
	logic [4:0]  a_rs;
	logic [1:0]  a_ams;

	// p2 registers
	logic [29:0] b_level;
	logic [2:0]  b_stage;
	logic        b_hold, b_active, b_off;
	logic [10:0] b_am;
	logic [26:0] b_cnt, b_hold_len;
	logic [11:0] b_tcur, b_tnext;
	logic [25:0] b_inc;

	// p1 combinational
	wire [2:0]  q_stage = st_q.stage_x ^ 3'b100;
	wire        q_on = on_req[slot], q_off = off_req[slot];
	wire [2:0]  e_stage = q_on ? 3'd0 : q_off ? 3'd3 : q_stage;
	wire [4:0]  e_idx = {op, 2'b00} + e_stage[1:0];
	wire [4:0]  e_nidx = {op, 2'b00} + 5'(e_stage[1:0] + 2'd1);
	wire [5:0]  kgrp = voice_pitch[voice][13:8];
	wire [4:0]  kx = kgrp < 6'd15 ? 5'd0 : kgrp > 6'd46 ? 5'd31 : 5'(kgrp - 6'd15);
	wire [7:0]  rs_full = rate_scale[op] * kx;

	// p2 combinational
	wire [6:0]  q_sum = {1'b0, a_rate} + {2'b00, a_rs};
	wire [5:0]  q_eff = q_sum > 7'd63 ? 6'd63 : q_sum[5:0];
	wire [11:0] t_cur = target_of(a_lcur, a_tl);
	wire [11:0] t_next = target_of(a_lnext, a_tl);
	wire        atk0 = a_stage == 3'd0 && a_lcur == 6'd63;

	// p3 combinational
	wire [29:0] t_cur_q = {b_tcur, 18'b0};
	wire [29:0] lv_jump = b_level < {JUMP, 18'b0} ? {JUMP, 18'b0} : b_level;
	wire [4:0]  mult = 5'd17 - 5'(lv_jump[29:26]);
	wire [30:0] lv_up = 31'(lv_jump) + 31'(mult * b_inc);
	wire signed [31:0] lv_down = $signed({2'b00, b_level}) - $signed({6'b0, b_inc});
	wire        rising = b_level < t_cur_q;
	wire [27:0] cnt_up = 28'(b_cnt) + 28'(b_inc);

	logic [29:0] n_level;
	logic        n_adv;
	logic [11:0] ec_r;

	always_comb begin
		n_level = b_level;
		n_adv   = 1'b0;
		if (b_active) begin
			if (b_hold) begin
				n_adv = cnt_up >= 28'(b_hold_len);
			end else if (rising) begin
				if (lv_up >= 31'(t_cur_q)) begin
					n_level = t_cur_q;
					n_adv   = 1'b1;
				end else
					n_level = lv_up[29:0];
			end else begin
				if (lv_down <= $signed({2'b00, t_cur_q})) begin
					n_level = t_cur_q;
					n_adv   = 1'b1;
				end else
					n_level = lv_down[29:0];
			end
		end
	end

	always_comb begin
		st_d = '0;
		st_d.level = n_level;
		if (n_adv) begin
			st_d.stage_x = (b_stage + 3'd1) ^ 3'b100;
			st_d.hold = b_stage != 3'd3 && b_tnext == n_level[29:18]
				&& n_level[17:0] == 18'd0;
			st_d.cnt = '0;
		end else begin
			st_d.stage_x = b_stage ^ 3'b100;
			st_d.hold = b_hold;
			st_d.cnt = b_active && b_hold ? cnt_up[26:0] : b_cnt;
		end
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
			a_stage  <= e_stage;
			a_entry  <= q_on || q_off;
			a_hold   <= st_q.hold;
			a_cnt    <= st_q.cnt;
			a_active <= e_stage < 3'd3 || (e_stage == 3'd3 && !gate[voice]);
			a_lcur   <= eg_level[e_idx];
			a_lnext  <= e_stage[1:0] == 2'd3 ? eg_level[e_idx] : eg_level[e_nidx];
			a_rate   <= eg_rate[e_idx];
			a_tl     <= total_level[slot];
			a_rs     <= rs_full[7:3];
			a_ams    <= ams[op];
		end

		if (p2) begin
			b_level  <= a_level;
			b_stage  <= a_stage;
			b_active <= a_active && a_stage != 3'd4;
			b_tcur   <= t_cur;
			b_tnext  <= t_next;
			b_inc    <= inc_of(q_eff);
			b_off    <= a_tl == 8'hFF;
			b_am     <= 11'((17'(amp_mod) * 17'(AMS_SCALE[a_ams])) >> 5);
			// An attack to L1 = 0 always holds, and holds briefly.
			b_hold_len <= atk0 ? HOLD_ATK : HOLD;
			if (a_entry) begin
				b_hold <= atk0 || (t_cur == a_level[29:18] && a_level[17:0] == 18'd0);
				b_cnt  <= '0;
			end else begin
				b_hold <= a_hold;
				b_cnt  <= a_cnt;
			end
		end

		// Amp mod lowers the output only, not the envelope state.
		if (p3) ec_r <= b_off || {1'b0, b_am} >= {1'b0, n_level[29:18]} ? 12'd0
			: n_level[29:18] - 12'(b_am);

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

			// Key events are consumed by the slot's pass in p1.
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
				end else if (addr == 8'hF1 && |data[1:0]) begin
					gate[key_voice]        <= data[0] && !data[1];
					key_pending[key_voice] <= data[0] && !data[1];
					for (int k = 0; k < 6; k++) begin
						on_req[k * 16 + key_voice]  <= data[0] && !data[1];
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
