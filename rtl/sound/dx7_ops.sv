// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// YM21280 OPS (operator chip) of the DX7.
//
// One slot per ce (the OPS clock, 4.71325 MHz): 96 slots = one sample at
// 49096 Hz. slot = step * 16 + voice, step 0 = operator 6 ... step 5 =
// operator 1, as on the die. The F (14-bit log frequency), EC (12-bit
// level, Q8 log2, 4095 loudest) and KON inputs belong to `slot` and are
// sampled on ce; the driver (the EGS) may change them any time between
// two ce pulses.
//
// The ROMs, the algorithm sequencing and the output float format follow
// Ken Shirriff's die analysis (refs/); the ROM files come from
// tools/gen_ops_roms.py. The widths that no source gives (phase, where the
// modulation and the envelope enter, feedback scaling, the COM logs) are
// listed in sim/ops_model.py, which is the bit-exact reference for this
// module (sh sim/run_ops.sh).
//
// Pipeline per slot (st): ce = latch inputs, read phase / exp(F) /
// algorithm ROM; 1 = modulation, M/F registers, phase update, read
// log-sine; 2 = add envelope, read exp; 3 = operator output. ce pulses
// must be at least 4 clk apart.
//
// Voice outputs: at step 0 the M register sum of the previous sample is
// the voice's output (15 bits); da/sf/da_voice give it in the chip's DAC
// format for dx7_dac.sv, `sample` is the sum of the 16 reconstructed
// voices >> 2 (for the comparison with sim/ops_model.py).

module dx7_ops (
	input  logic               clk,
	input  logic               reset,
	input  logic               ce,

	input  logic               we,        // CPU write, $2804/$2805
	input  logic               ds,        // address bit: 0 = control, 1 = algorithm
	input  logic [7:0]         d,

	output logic [6:0]         slot,      // slot sampled on the next ce
	input  logic [13:0]        f,
	input  logic [11:0]        ec,
	input  logic               kon,

	output logic [11:0]        da,
	output logic [3:0]         sf,
	output logic [3:0]         da_voice,
	output logic               da_stb,
	output logic signed [15:0] sample,
	output logic               sample_stb
);

	// ------------------------------------------------------------- ROMs
	logic [13:0] logsin_rom [1024];
	logic [10:0] exp_rom    [1024];
	logic [8:0]  alg_rom    [192];
	initial begin
		$readmemh("rtl/mem/ops_logsin.hex", logsin_rom);
		$readmemh("rtl/mem/ops_exp.hex", exp_rom);
		$readmemh("rtl/mem/ops_alg.hex", alg_rom);
	end

	// round(16 * log2(n)) for COM = n - 1 (assumed; Shirriff: 6-bit logs)
	function automatic logic [5:0] comlog(input logic [2:0] com);
		case (com)
			3'd1: comlog = 6'd16;
			3'd2: comlog = 6'd25;
			3'd3: comlog = 6'd32;
			3'd4: comlog = 6'd37;
			3'd5: comlog = 6'd41;
			default: comlog = 6'd0;
		endcase
	endfunction

	// -------------------------------------------------- control registers
	logic [7:0] areg [16];                // algorithm (7-3) + feedback (2-0)
	logic [4:0] ctl;
	logic       mute, keysync;

	always_ff @(posedge clk) begin
		if (reset) begin
			for (int i = 0; i < 16; i++) areg[i] <= 8'd0;
			ctl     <= 5'd0;
			mute    <= 1'b0;
			keysync <= 1'b0;
		end else if (we) begin
			if (!ds) begin
				ctl  <= d[4:0];
				mute <= d[7];
				if (d[6])      keysync <= 1'b0;
				else if (d[5]) keysync <= 1'b1;
			end else if (ctl[4] && !ctl[2]) begin
				for (int i = 0; i < 16; i++) areg[i] <= d;
			end else if (!ctl[4]) begin
				areg[ctl[3:0]] <= d;
			end
		end
	end

	// ------------------------------------------------------ slot counter
	logic [3:0] v;                        // voice of `slot`
	logic [2:0] k;                        // step of `slot`, 0 = operator 6
	assign slot = {k, v};

	logic [3:0]  vl;                      // the slot in the pipeline
	logic [2:0]  kl;
	logic [13:0] fl;
	logic [11:0] ecl;
	logic        konl;
	logic [1:0]  st;
	logic        busy;

	// ------------------------------------------------------ phase RAM
	logic [21:0] phase_ram [96];
	logic [21:0] ph_q;
	logic        ph_we;
	logic [21:0] ph_d;

	// M10K powers up as zeros; only the simulator needs this
	// synthesis translate_off
	initial for (int i = 0; i < 96; i++) phase_ram[i] = 22'd0;
	// synthesis translate_on

	always @(posedge clk) begin           // not always_ff: initial clears it
		if (ph_we)
			phase_ram[{kl, vl}] <= ph_d;
		ph_q <= phase_ram[{k, v}];
	end

	// ROM reads: exp(F) and the algorithm entry on ce, log-sine in st 1,
	// exp(signal) in st 2 (two read ports of the same exp ROM)
	logic [10:0] expf_q, exps_q;
	logic [13:0] ls_q;
	logic [8:0]  alg_q;
	wire  [9:0]  ls_a, exps_a;            // valid in st 1 / st 2
	wire  [2:0]  col = (k == 3'd0) ? 3'd5 : k - 3'd1;

	always_ff @(posedge clk) if (ce) expf_q <= exp_rom[f[9:0]];
	always_ff @(posedge clk) exps_q <= exp_rom[exps_a];
	always_ff @(posedge clk) ls_q   <= logsin_rom[ls_a];
	always_ff @(posedge clk) alg_q  <= alg_rom[areg[v][7:3] * 8'd6 + col];

	// ------------------------------------------------------ voice state
	logic signed [16:0] mreg  [16];      // M (sum/delay) register
	logic signed [14:0] f0reg [16];      // latest feedback value
	logic signed [14:0] f1reg [16];      // the one before
	logic signed [14:0] prev  [16];      // last operator output per voice

	// st 1: modulation and the M/F registers (combinational from regs)
	wire  [2:0] sel = alg_q[8:6];
	wire        fa  = alg_q[5];
	wire        fc  = alg_q[4];
	wire        fd  = alg_q[3];
	wire  [2:0] com = alg_q[2:0];
	wire  [2:0] fbl = areg[vl][2:0];

	wire signed [14:0] inp  = prev[vl];
	wire signed [16:0] msum = (fc ? mreg[vl] : 17'sd0) + (fd ? 17'(inp) : 17'sd0);
	wire signed [15:0] fsum = 16'(f0reg[vl]) + 16'(f1reg[vl]);
	wire signed [15:0] fb   = (fbl == 3'd0) ? 16'sd0 : (fsum >>> (4'd9 - fbl));

	logic signed [16:0] mod;
	always_comb begin
		case (sel)
			3'd1:    mod = 17'(inp);
			3'd2:    mod = msum;
			3'd3:    mod = mreg[vl];
			3'd4:    mod = 17'(f0reg[vl]);
			3'd5:    mod = 17'(fb);
			default: mod = 17'sd0;
		endcase
	end

	wire [21:0] p0   = (mute || (konl && keysync)) ? 22'd0 : ph_q;
	wire [26:0] incw = {15'd0, 1'b1, expf_q} << fl[13:10];
	wire [11:0] idx  = p0[21:10] + mod[11:0];
	assign ls_a = idx[10] ? ~idx[9:0] : idx[9:0];

	// level after COM, clamped at 0
	wire signed [12:0] lev_c = $signed({1'b0, ecl}) - $signed({3'b0, comlog(com), 4'b0});
	wire        [11:0] lev   = lev_c[12] ? 12'd0 : lev_c[11:0];

	// st 2: attenuation and the signal exponent
	logic        sgn;
	logic [11:0] lev_r;
	logic [3:0]  xi;
	wire  [14:0] att = {1'b0, ls_q} + {1'b0, ~lev_r, 2'b00};
	wire  [13:0] x   = (att > 15'd16383) ? 14'd0 : 14'(15'd16383 - att);
	assign exps_a = x[9:0];

	// st 3: magnitude
	wire  [26:0] magw = {15'd0, 1'b1, exps_q} << xi;
	wire  [13:0] mag  = magw[26:13];

	// output float format of a 15-bit voice value
	logic signed [14:0] obuf;
	logic               obuf_new;
	logic [3:0]         obuf_v;
	wire  [4:0] top = obuf[14:10];
	logic [1:0] sh;
	always_comb begin
		if (mute)                                     sh = 2'd0;
		else if (top == 5'h00 || top == 5'h1F)        sh = 2'd3;
		else if (top[4:1] == 4'h0 || top[4:1] == 4'hF) sh = 2'd2;
		else if (top[4:2] == 3'h0 || top[4:2] == 3'h7) sh = 2'd1;
		else                                          sh = 2'd0;
	end
	wire [14:0]        oshift = obuf << sh;
	wire [11:0]        d12    = oshift[14:3];
	wire signed [14:0] recon  = $signed({d12, 3'b000}) >>> sh;
	logic signed [19:0] acc;
	wire  signed [19:0] acc_n = (obuf_v == 4'd0 ? 20'sd0 : acc) + 20'(recon);
	wire  signed [17:0] acc_s = acc_n[19:2];

	always_ff @(posedge clk) begin
		ph_we      <= 1'b0;
		da_stb     <= 1'b0;
		sample_stb <= 1'b0;
		obuf_new   <= 1'b0;

		if (reset) begin
			v    <= 4'd0;
			k    <= 3'd0;
			st   <= 2'd0;
			busy   <= 1'b0;
			acc    <= 20'sd0;
			sample <= 16'sd0;
			for (int i = 0; i < 16; i++) begin
				mreg[i]  <= 17'sd0;
				f0reg[i] <= 15'sd0;
				f1reg[i] <= 15'sd0;
				prev[i]  <= 15'sd0;
			end
		end else begin
			if (ce) begin
				vl   <= v;
				kl   <= k;
				fl   <= f;
				ecl  <= ec;
				konl <= kon;
				busy <= 1'b1;
				st   <= 2'd1;
				v    <= v + 4'd1;
				if (v == 4'd15)
					k <= (k == 3'd5) ? 3'd0 : k + 3'd1;
			end else if (busy) begin
				case (st)
				2'd1: begin
					if (fa) begin
						f1reg[vl] <= f0reg[vl];
						f0reg[vl] <= inp;
					end
					mreg[vl] <= msum;
					if (kl == 3'd0) begin
						obuf     <= (msum > 17'sd16383)  ? 15'sd16383 :
						            (msum < -17'sd16384) ? -15'sd16384 : 15'(msum);
						obuf_v   <= vl;
						obuf_new <= 1'b1;
					end
					ph_d  <= mute ? 22'd0 : p0 + incw[26:5];
					ph_we <= 1'b1;
					sgn   <= idx[11];
					lev_r <= lev;
					st    <= 2'd2;
				end
				2'd2: begin
					xi <= x[13:10];
					st <= 2'd3;
				end
				2'd3: begin
					prev[vl] <= sgn ? -{1'b0, mag} : {1'b0, mag};
					busy     <= 1'b0;
					st       <= 2'd0;
				end
				default: st <= 2'd0;
				endcase
			end

			if (obuf_new) begin
				da       <= d12;
				sf       <= 4'b0001 << sh;
				da_voice <= obuf_v;
				da_stb   <= 1'b1;
				acc      <= acc_n;
				if (obuf_v == 4'd15) begin
					sample     <= (acc_s > 18'sd32767)  ? 16'sh7FFF :
					              (acc_s < -18'sd32768) ? 16'sh8000 : 16'(acc_s);
					sample_stb <= 1'b1;
				end
			end
		end
	end

endmodule
