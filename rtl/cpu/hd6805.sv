// Copyright (C) 2026 Elle Ball
// SPDX-License-Identifier: GPL-2.0-or-later
//
// hd6805.sv - Hitachi HD6805S1 single-chip MCU (the DX7 sub-CPU, IC13).
//
// Runs the real 2 KB mask ROM (hd6805s1p-a33.ic13), loaded through the
// rom_we port while reset is held. Instruction set, cycle counts, memory map,
// timer and interrupts follow the Hitachi data sheet (refs/HD6805S1.pdf) and
// match sim/hd6805.py step for step (sim/tb_hd6805.sv replays its traces).
//
// The HD6805 has no external bus, so nothing outside sees its bus cycles.
// We pick one memory access per cycle, in the order the instruction needs
// them (op code, operands, data, stack), then idle out the data sheet's
// cycle count. Only the timer registers can see where in an instruction an
// access lands: a read sees the ticks of all earlier cycles, a write wins
// over a tick in the same cycle. The Python model does the same.
//
// One cycle per ce (1 MHz on the DX7: 4 MHz crystal / 4). ROM and RAM are
// synchronous block RAMs addressed straight from the state, so ce needs at
// least two idle clk between pulses. During reset the core reads the reset
// vector every clk, so hold reset for at least 4 clk after the ROM load.
//
// Timer clock source and prescaler are mask options on the S1 (opt_ext,
// opt_div): opt_ext = 1 counts falling edges of the TIMER pin (tmr), sampled
// once per cycle; opt_ext = 0 counts cycles while tmr is high. The DX7 ROM
// writes TCR = $76, read as external source, divide by 64.

module hd6805 (
	input  logic        clk,
	input  logic        reset,
	input  logic        ce,

	input  logic        rom_we,
	input  logic [10:0] rom_a,
	input  logic [7:0]  rom_d,

	input  logic [2:0]  opt_div,
	input  logic        opt_ext,

	input  logic [7:0]  pa_in,
	output logic [7:0]  pa_out,
	output logic [7:0]  pa_ddr,
	input  logic [7:0]  pb_in,
	output logic [7:0]  pb_out,
	output logic [7:0]  pb_ddr,
	input  logic [3:0]  pc_in,
	output logic [3:0]  pc_out,
	output logic [3:0]  pc_ddr,
	input  logic        int_n,
	input  logic        tmr,

	output logic [10:0] dbg_pc,
	output logic        dbg_fetch
);
	// Condition code bits
	localparam CF = 0, ZF = 1, NF = 2, IF = 3, HF = 4;

	// Sequencer states: one memory access per state except S_IDLE
	localparam [3:0] S_OP = 0, S_A1 = 1, S_A2 = 2, S_RD = 3, S_WR = 4,
	                 S_REL = 5, S_PSH = 6, S_PUL = 7, S_VEC1 = 8,
	                 S_VEC2 = 9, S_IDLE = 10;

	logic [10:0] pc, ea;
	logic [7:0]  a, x, op, tmp;
	logic [4:0]  cc;               // H I N Z C; bits 7-5 read as 1
	logic [4:0]  sp;               // stack pointer is $60 + sp
	logic [7:0]  la, lb, da, db;
	logic [3:0]  lc, dc;
	logic [7:0]  tdr, tcr;         // tcr bit 3 (PSC) always 0
	logic [6:0]  pre;
	logic        int_last, int_req, tmr_last;
	logic [3:0]  state, t, ncyc;
	logic [2:0]  cnt;
	logic        irq;              // running an interrupt / SWI sequence
	logic [1:0]  vsel;             // 0 timer, 1 INT, 2 SWI
	logic        bt;               // BRSET/BRCLR condition
	logic        rv = 1'b0;        // reset vector byte select

	assign pa_out = la;
	assign pa_ddr = da;
	assign pb_out = lb;
	assign pb_ddr = db;
	assign pc_out = lc;
	assign pc_ddr = dc;
	assign dbg_pc = pc;
	assign dbg_fetch = ce && state == S_OP;

	// ------------------------------------------------------------------
	// Op code tables
	// ------------------------------------------------------------------
	function automatic logic rmw_legal(input logic [3:0] lo);
		case (lo)
		4'h1, 4'h2, 4'h5, 4'hB, 4'hE: return 1'b0;
		default:                       return 1'b1;
		endcase
	endfunction

	function automatic logic legal(input logic [7:0] o);
		case (o[7:4])
		4'h0, 4'h1, 4'h2:                return 1'b1;
		4'h3, 4'h4, 4'h5, 4'h6, 4'h7:    return rmw_legal(o[3:0]);
		4'h8:  return o == 8'h80 || o == 8'h81 || o == 8'h83;
		4'h9:  return o == 8'h97 || (o >= 8'h98 && o <= 8'h9D) ||
		              o == 8'h9F;
		4'hA:  return o != 8'hA7 && o != 8'hAC && o != 8'hAF;
		default: return 1'b1;
		endcase
	endfunction

	// Cycles per instruction (data sheet Tables 2-6). Illegal op codes are
	// not documented; here they act as 2-cycle NOPs.
	function automatic logic [3:0] cycles(input logic [7:0] o);
		logic [3:0] base;
		if (!legal(o)) return 4'd2;
		case (o[7:4])
		4'h0: return 4'd10;
		4'h1: return 4'd7;
		4'h2: return 4'd4;
		4'h3: return 4'd6;
		4'h4, 4'h5: return 4'd4;
		4'h6: return 4'd7;
		4'h7: return 4'd6;
		4'h8: return o == 8'h80 ? 4'd9 : o == 8'h81 ? 4'd6 : 4'd11;
		4'h9: return 4'd2;
		default: begin
			if (o == 8'hAD) return 4'd8;                // BSR
			case (o[7:4])
			4'hA: base = 4'd2;
			4'hB: base = 4'd4;
			4'hC: base = 4'd5;
			4'hD: base = 4'd6;
			4'hE: base = 4'd5;
			default: base = 4'd4;
			endcase
			case (o[3:0])
			4'h7, 4'hF: return base + 4'd1;              // STA, STX
			4'hC:       return base - 4'd1;              // JMP
			4'hD:       return base + 4'd3;              // JSR
			default:    return base;
			endcase
		end
		endcase
	endfunction

	// Read-modify-write ops: {C written, new C, result}
	function automatic logic [9:0] rmw_f(input logic [3:0] f,
	                                     input logic [7:0] v, input logic c);
		logic [7:0] r;
		logic cw, cn;
		cw = 1'b1;
		cn = c;
		r = v;
		case (f)
		4'h0: begin r = 8'd0 - v;          cn = r != 8'd0; end   // NEG
		4'h3: begin r = ~v;                cn = 1'b1;      end   // COM
		4'h4: begin r = {1'b0, v[7:1]};    cn = v[0];      end   // LSR
		4'h6: begin r = {c, v[7:1]};       cn = v[0];      end   // ROR
		4'h7: begin r = {v[7], v[7:1]};    cn = v[0];      end   // ASR
		4'h8: begin r = {v[6:0], 1'b0};    cn = v[7];      end   // LSL
		4'h9: begin r = {v[6:0], c};       cn = v[7];      end   // ROL
		4'hA: begin r = v - 8'd1;          cw = 1'b0;      end   // DEC
		4'hC: begin r = v + 8'd1;          cw = 1'b0;      end   // INC
		4'hD: begin                        cw = 1'b0;      end   // TST
		4'hF: begin r = 8'd0;              cw = 1'b0;      end   // CLR
		default:                           cw = 1'b0;
		endcase
		return {cw, cn, r};
	endfunction

	function automatic logic branch(input logic [3:0] f, input logic [4:0] c,
	                                input logic pin);
		case (f)
		4'h0: return 1'b1;                          // BRA
		4'h1: return 1'b0;                          // BRN
		4'h2: return !(c[CF] | c[ZF]);              // BHI
		4'h3: return c[CF] | c[ZF];                 // BLS
		4'h4: return !c[CF];                        // BCC
		4'h5: return c[CF];                         // BCS
		4'h6: return !c[ZF];                        // BNE
		4'h7: return c[ZF];                         // BEQ
		4'h8: return !c[HF];                        // BHCC
		4'h9: return c[HF];                         // BHCS
		4'hA: return !c[NF];                        // BPL
		4'hB: return c[NF];                         // BMI
		4'hC: return !c[IF];                        // BMC
		4'hD: return c[IF];                         // BMS
		4'hE: return !pin;                          // BIL
		default: return pin;                        // BIH
		endcase
	endfunction

	function automatic logic [10:0] sext(input logic [7:0] v);
		return {{3{v[7]}}, v};
	endfunction

	// ------------------------------------------------------------------
	// Interrupt decision at an instruction boundary
	// ------------------------------------------------------------------
	wire int_edge = int_last & ~int_n;
	wire take_int = !cc[IF] && (int_req || int_edge);
	wire take_tim = !cc[IF] && tcr[7] && !tcr[6] && !take_int;
	wire irq_take = state == S_OP && (take_int || take_tim);

	// ------------------------------------------------------------------
	// Memory access for this cycle
	// ------------------------------------------------------------------
	wire [10:0] stk = {6'b000011, sp};
	wire [4:0]  sp_up = sp + 5'd1;
	wire [10:0] vec = {8'hFF, vsel, 1'b0};

	logic        acc_rd, acc_wr;
	logic [10:0] addr;
	logic [7:0]  wd;

	always_comb begin
		acc_rd = 1'b0;
		acc_wr = 1'b0;
		addr = pc;
		wd = tmp;
		case (state)
		S_OP: begin
			if (irq_take) begin
				acc_wr = 1'b1;
				addr = stk;
				wd = pc[7:0];
			end else
				acc_rd = 1'b1;
		end
		S_A1, S_A2, S_REL: acc_rd = 1'b1;
		S_RD: begin
			acc_rd = 1'b1;
			addr = ea;
		end
		S_WR: begin
			acc_wr = 1'b1;
			addr = ea;
			if (op[7:4] >= 4'hA)
				wd = op[3] ? x : a;                 // STX : STA
		end
		S_PSH: begin
			acc_wr = 1'b1;
			addr = stk;
			case (cnt)
			3'd0: wd = pc[7:0];
			3'd1: wd = {5'd0, pc[10:8]};
			3'd2: wd = x;
			3'd3: wd = a;
			default: wd = {3'b111, cc};
			endcase
		end
		S_PUL: begin
			acc_rd = 1'b1;
			addr = {6'b000011, sp_up};
		end
		S_VEC1: begin
			acc_rd = 1'b1;
			addr = vec;
		end
		S_VEC2: begin
			acc_rd = 1'b1;
			addr = vec | 11'd1;
		end
		default: ;
		endcase
	end

	// ROM: simple dual-port block RAM, loader on the write side. During
	// reset the read side alternates between the two reset vector bytes.
	logic [7:0] rom [0:2047];
	logic [7:0] rom_q;
	wire [10:0] rom_ra = reset ? {10'h3FF, rv} : addr;
	always_ff @(posedge clk) begin
		if (rom_we) rom[rom_a] <= rom_d;
		rom_q <= rom[rom_ra];
	end

	// RAM $040-$07F (powers up clear; not cleared by reset)
	logic [7:0] ram [0:63];
	logic [7:0] ram_q;
	initial for (int i = 0; i < 64; i++) ram[i] = 8'd0;
	always @(posedge clk) begin
		if (ce && !reset && acc_wr && addr[10:6] == 5'd1)
			ram[addr[5:0]] <= wd;
		ram_q <= ram[addr[5:0]];
	end

	logic [7:0] io_q;
	always_comb begin
		case (addr[5:0])
		6'h00: io_q = (la & da) | (pa_in & ~da);
		6'h01: io_q = (lb & db) | (pb_in & ~db);
		6'h02: io_q = {4'hF, (lc & dc) | (pc_in & ~dc)};
		6'h08: io_q = tdr;
		6'h09: io_q = tcr;
		default: io_q = 8'hFF;
		endcase
	end

	wire [7:0] d = addr[10:7] != 4'd0 ? rom_q :
	               addr[6] ? ram_q : io_q;

	// ------------------------------------------------------------------
	// ALU for LDA..LDX (imm and memory operands)
	// ------------------------------------------------------------------
	logic [7:0] alu_a, alu_x;
	logic [4:0] alu_cc;
	always_comb begin
		logic [8:0] r;
		logic [7:0] v;
		alu_a = a;
		alu_x = x;
		alu_cc = cc;
		v = 8'd0;
		r = 9'd0;
		case (op[3:0])
		4'h0, 4'h1, 4'h2, 4'h3: begin                   // SUB CMP SBC CPX
			r = {1'b0, op[3:0] == 4'h3 ? x : a} - {1'b0, d} -
			    {8'd0, op[3:0] == 4'h2 ? cc[CF] : 1'b0};
			v = r[7:0];
			alu_cc[CF] = r[8];
			if (op[3:0] == 4'h0 || op[3:0] == 4'h2) alu_a = v;
		end
		4'h9, 4'hB: begin                               // ADC ADD
			r = {1'b0, a} + {1'b0, d} +
			    {8'd0, op[3:0] == 4'h9 ? cc[CF] : 1'b0};
			v = r[7:0];
			alu_cc[CF] = r[8];
			alu_cc[HF] = a[4] ^ d[4] ^ v[4];
			alu_a = v;
		end
		4'h4: begin v = a & d; alu_a = v; end           // AND
		4'h5: v = a & d;                                // BIT
		4'h6: begin v = d; alu_a = v; end               // LDA
		4'h8: begin v = a ^ d; alu_a = v; end           // EOR
		4'hA: begin v = a | d; alu_a = v; end           // ORA
		4'hE: begin v = d; alu_x = v; end               // LDX
		default: ;
		endcase
		alu_cc[NF] = v[7];
		alu_cc[ZF] = v == 8'd0;
	end

	wire [9:0] rmw_m = rmw_f(op[3:0], d, cc[CF]);     // memory operand

	// ------------------------------------------------------------------
	// Sequencer
	// ------------------------------------------------------------------
	wire [6:0] pmask = 7'h7F >> (3'd7 - opt_div);
	wire [7:0] pnext = {1'b0, pre & pmask} + 8'd1;
	wire       tcount = opt_ext ? (tmr_last & ~tmr) : tmr;
	wire       tdec = tcount && pnext[opt_div];

	always_ff @(posedge clk) begin
		if (reset) begin
			rv <= ~rv;
			if (rv) pc[10:8] <= rom_q[2:0];
			else    pc[7:0] <= rom_q;
			a <= 8'd0;
			x <= 8'd0;
			sp <= 5'h1F;
			cc <= 5'b01000;
			la <= 8'd0; lb <= 8'd0; lc <= 4'd0;
			da <= 8'd0; db <= 8'd0; dc <= 4'd0;
			tdr <= 8'hFF;
			tcr <= 8'h40;
			pre <= 7'h7F;
			int_req <= 1'b0;
			int_last <= int_n;
			tmr_last <= 1'b1;
			state <= S_OP;
			t <= 4'd0;
			ncyc <= 4'd2;
			irq <= 1'b0;
			vsel <= 2'd0;
			cnt <= 3'd0;
		end else if (ce) begin
			logic [3:0] ns;
			logic [7:0] tdr_n, tcr_n;
			ns = S_IDLE;

			// timer tick for this cycle; a register write below wins
			tdr_n = tdr;
			tcr_n = tcr;
			tmr_last <= tmr;
			if (tcount) begin
				pre <= pnext[6:0];
				if (tdec) begin
					tdr_n = tdr - 8'd1;
					if (tdr == 8'd1) tcr_n[7] = 1'b1;
				end
			end

			// /INT falling edge latch
			int_last <= int_n;
			if (irq_take && take_int) int_req <= 1'b0;
			else if (int_edge)        int_req <= 1'b1;

			// on-chip register writes
			if (acc_wr && addr[10:6] == 5'd0) begin
				case (addr[5:0])
				6'h00: la <= wd;
				6'h01: lb <= wd;
				6'h02: lc <= wd[3:0];
				6'h04: da <= wd;
				6'h05: db <= wd;
				6'h06: dc <= wd[3:0];
				6'h08: tdr_n = wd;
				6'h09: tcr_n = {tcr_n[7] & wd[7], wd[6:4], 1'b0, wd[2:0]};
				default: ;
				endcase
			end
			tdr <= tdr_n;
			tcr <= tcr_n;

			case (state)
			S_OP: begin
				if (irq_take) begin
					// push PCL now, the rest in S_PSH
					sp <= sp - 5'd1;
					cnt <= 3'd1;
					irq <= 1'b1;
					vsel <= take_int ? 2'd1 : 2'd0;
					ncyc <= 4'd11;
					ns = S_PSH;
				end else begin
					pc <= pc + 11'd1;
					op <= d;
					ncyc <= cycles(d);
					irq <= 1'b0;
					cnt <= 3'd0;
					if (legal(d)) begin
						case (d[7:4])
						4'h0, 4'h1, 4'h3, 4'h6: ns = S_A1;
						4'h2: ns = S_REL;
						4'h4, 4'h5: begin
							logic [9:0] r;
							r = rmw_f(d[3:0], d[4] ? x : a, cc[CF]);
							if (d[4]) x <= r[7:0];
							else      a <= r[7:0];
							if (r[9]) cc[CF] <= r[8];
							cc[NF] <= r[7];
							cc[ZF] <= r[7:0] == 8'd0;
						end
						4'h7: begin
							ea <= {3'd0, x};
							ns = S_RD;
						end
						4'h8: begin
							case (d[1:0])
							2'd0: ns = S_PUL;                  // RTI
							2'd1: begin                        // RTS
								cnt <= 3'd3;
								ns = S_PUL;
							end
							default: begin                     // SWI
								irq <= 1'b1;
								vsel <= 2'd2;
								ns = S_PSH;
							end
							endcase
						end
						4'h9: begin
							case (d[3:0])
							4'h7: x <= a;                      // TAX
							4'h8: cc[CF] <= 1'b0;              // CLC
							4'h9: cc[CF] <= 1'b1;              // SEC
							4'hA: cc[IF] <= 1'b0;              // CLI
							4'hB: cc[IF] <= 1'b1;              // SEI
							4'hC: sp <= 5'h1F;                 // RSP
							4'hF: a <= x;                      // TXA
							default: ;                         // NOP
							endcase
						end
						4'hF: begin                            // ,X
							ea <= {3'd0, x};
							case (d[3:0])
							4'hC: pc <= {3'd0, x};             // JMP
							4'hD: ns = S_PSH;                  // JSR
							4'h7, 4'hF: ns = S_WR;             // STA STX
							default: ns = S_RD;
							endcase
						end
						default:                               // A-E
							ns = d == 8'hAD ? S_REL : S_A1;
						endcase
					end
				end
			end

			S_A1, S_A2: begin
				logic [10:0] e;
				logic go;
				pc <= pc + 11'd1;
				go = 1'b0;
				e = {3'd0, d};
				case (op[7:4])
				4'h0, 4'h1, 4'h3: begin
					ea <= e;
					ns = S_RD;
				end
				4'h6: begin
					ea <= {3'd0, d} + {3'd0, x};
					ns = S_RD;
				end
				4'hA: begin                                  // immediate
					a <= alu_a;
					x <= alu_x;
					cc <= alu_cc;
				end
				4'hB: go = 1'b1;
				4'hC, 4'hD: begin
					if (state == S_A1) begin
						tmp <= d;
						ns = S_A2;
					end else begin
						e = {tmp[2:0], d};
						if (op[7:4] == 4'hD) e = e + {3'd0, x};
						go = 1'b1;
					end
				end
				default: begin                               // E: ix1
					e = {3'd0, d} + {3'd0, x};
					go = 1'b1;
				end
				endcase
				if (go) begin
					ea <= e;
					case (op[3:0])
					4'hC: pc <= e;                            // JMP
					4'hD: ns = S_PSH;                         // JSR
					4'h7, 4'hF: ns = S_WR;                    // STA STX
					default: ns = S_RD;
					endcase
				end
			end

			S_RD: begin
				case (op[7:4])
				4'h0: begin                                  // BRSET/BRCLR
					cc[CF] <= d[op[3:1]];
					bt <= d[op[3:1]] ^ op[0];
					ns = S_REL;
				end
				4'h1: begin                                  // BSET/BCLR
					tmp <= op[0] ? d & ~(8'd1 << op[3:1])
					             : d | (8'd1 << op[3:1]);
					ns = S_WR;
				end
				4'h3, 4'h6, 4'h7: begin
					tmp <= rmw_m[7:0];
					if (rmw_m[9]) cc[CF] <= rmw_m[8];
					cc[NF] <= rmw_m[7];
					cc[ZF] <= rmw_m[7:0] == 8'd0;
					if (op[3:0] != 4'hD) ns = S_WR;
				end
				default: begin
					a <= alu_a;
					x <= alu_x;
					cc <= alu_cc;
				end
				endcase
			end

			S_WR: begin
				if (op[7:4] >= 4'hA) begin
					cc[NF] <= wd[7];
					cc[ZF] <= wd == 8'd0;
				end
			end

			S_REL: begin
				if (op == 8'hAD) begin                       // BSR
					pc <= pc + 11'd1;
					tmp <= d;
					ns = S_PSH;
				end else if (op[7:4] == 4'h0 ? bt
				             : branch(op[3:0], cc, int_n))
					pc <= pc + 11'd1 + sext(d);
				else
					pc <= pc + 11'd1;
			end

			S_PSH: begin
				sp <= sp - 5'd1;
				cnt <= cnt + 3'd1;
				if (irq) begin
					if (cnt == 3'd4) begin
						cc[IF] <= 1'b1;
						ns = S_VEC1;
					end else
						ns = S_PSH;
				end else if (cnt == 3'd1) begin
					pc <= op == 8'hAD ? pc + sext(tmp) : ea;
				end else
					ns = S_PSH;
			end

			S_PUL: begin
				sp <= sp_up;
				cnt <= cnt + 3'd1;
				ns = S_PUL;
				case (cnt)
				3'd0: cc <= d[4:0];
				3'd1: a <= d;
				3'd2: x <= d;
				3'd3: tmp <= d;
				default: begin
					pc <= {tmp[2:0], d};
					ns = S_IDLE;
				end
				endcase
			end

			S_VEC1: begin
				tmp <= d;
				ns = S_VEC2;
			end

			S_VEC2: pc <= {tmp[2:0], d};

			default: ;
			endcase

			if (state != S_OP && t == ncyc - 4'd1) begin
				state <= S_OP;
				t <= 4'd0;
			end else begin
				state <= ns;
				t <= t + 4'd1;
			end
		end
	end
endmodule
