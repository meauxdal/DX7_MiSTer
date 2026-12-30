// SPDX-License-Identifier: GPL-2.0-or-later
// iverilog -g2012 -o sim/out/pad_adc rtl/board/dx7_pad_analog.sv sim/tb_pad_analog.sv && vvp sim/out/pad_adc
module tb_pad_analog;
	logic clk = 0;
	always #5 clk = !clk;
	logic [17:0] mapping = 0;
	logic [15:0] stick_l = 0, stick_r = 0;
	logic [7:0] lt = 255, rt = 255;
	wire [7:0] pitch, wheel, foot, breath, touch;
	dx7_pad_analog dut (.*);

	task automatic check_adc(input [7:0] p, w, f, b, t);
		repeat (2) @(negedge clk);
		if ({pitch,wheel,foot,breath,touch} !== {p,w,f,b,t})
			$fatal(1, "mapping %o sticks %h %h triggers %d %d: got %d %d %d %d %d",
			       mapping, stick_l, stick_r, lt, rt, pitch, wheel, foot, breath, touch);
	endtask

	initial begin
		check_adc(128,0,0,0,0);
		stick_l = 16'hf808;
		stick_r = 16'hf808;
		check_adc(128,0,0,0,0);
		stick_l = 16'h8081;
		stick_r = 16'hd818;
		check_adc(1,254,34,68,0);
		stick_l = 16'h7f7f;
		stick_r = 16'h7f80;
		check_adc(255,0,0,0,0);

		// Octal digits from high to low are RT, LT, RY, RX, LY, LX.
		stick_l = 16'h817f;
		stick_r = stick_l;
		mapping = 18'o004321;
		check_adc(128,0,0,0,0);
		mapping = 18'o001254;
		check_adc(255,254,0,254,254);
		mapping = 18'o114321;
		check_adc(128,0,0,0,0);
		rt = 0;
		check_adc(1,0,0,0,0);
		lt = 0;
		rt = 255;
		check_adc(255,0,0,0,0);
		mapping = 18'o334321;
		rt = 83;
		lt = 156;
		check_adc(128,0,156,0,0);
		lt = 0;
		check_adc(128,0,82,0,0);
		rt = 0;
		check_adc(128,0,0,0,0);
		$display("tb_pad_analog: PASS");
		$finish;
	end
endmodule
