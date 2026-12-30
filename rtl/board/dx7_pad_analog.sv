// SPDX-License-Identifier: GPL-2.0-or-later
// Player 1 performance controls feed the sub-CPU's ADC like local hardware.
module dx7_pad_analog (
	input logic clk,
	input logic [17:0] mapping,
	input logic [15:0] stick_l, stick_r,
	input logic [7:0] lt, rt,
	output logic [7:0] pitch, wheel, foot, breath, touch
);
	// Signed stick travel. Remove eight counts of centre drift and expand
	// the remaining 119 steps to 127. Saturate -128 as well as -127.
	function automatic [6:0] travel(input logic [7:0] axis);
		logic [7:0] mag, d;
		begin
			mag = axis[7] ? -axis : axis;
			d = mag - 8'd8;
			if (mag <= 8) travel = 0;
			else if (mag >= 127) travel = 127;
			else travel = d[6:0] + (d[6:0] >> 4);
		end
	endfunction

	// Positive motion is right or up. LT bends down, RT bends up.
	wire [5:0] negative = {1'b0, 1'b1, ~stick_r[15], stick_r[7], ~stick_l[15], stick_l[7]};
	wire [6:0] amount [0:5];
	assign amount[0] = travel(stick_l[7:0]);
	assign amount[1] = travel(stick_l[15:8]);
	assign amount[2] = travel(stick_r[7:0]);
	assign amount[3] = travel(stick_r[15:8]);
	assign amount[4] = lt[7:1];
	assign amount[5] = rt[7:1];

	// Menu codes follow ADC numbers, with Off and each default swapped.
	logic [2:0] dest [0:5];
	logic [6:0] level [0:5];
	genvar i;
	generate
	for (i = 0; i < 6; i = i + 1) begin : axes
		localparam [2:0] DEFAULT_DEST = i < 4 ? i[2:0] + 3'd1 : 3'd0;
		wire [2:0] sel = mapping[3*i +: 3];
		wire [2:0] adc = sel == 0 ? DEFAULT_DEST : sel == DEFAULT_DEST ? 3'd0 : sel;
		// Split pitch into down (0) and up (1). Ignore the unused half
		// of each unipolar stick axis. Triggers use their entire range.
		always_ff @(posedge clk) begin
			dest[i] <= adc == 1 && negative[i] ? 3'd0 : adc;
			level[i] <= adc == 0 || (adc != 1 && i < 4 && negative[i]) ? 7'd0 : amount[i];
		end
	end
	endgenerate

	// Take the strongest source for each controller and each bend direction.
	logic [6:0] peak [0:5];
	always_comb begin
		for (int j = 0; j < 6; j++) begin
			peak[j] = 0;
			for (int i = 0; i < 6; i++) begin
				if (dest[i] == j[2:0] && level[i] > peak[j])
					peak[j] = level[i];
			end
		end
	end

	always_ff @(posedge clk) begin
		pitch <= 8'd128 + peak[1] - peak[0];
		wheel <= {peak[2], 1'b0};
		foot <= {peak[3], 1'b0};
		breath <= {peak[4], 1'b0};
		touch <= {peak[5], 1'b0};
	end
endmodule
