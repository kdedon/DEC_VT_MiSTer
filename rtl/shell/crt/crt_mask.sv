// RGB x m / 256 per channel, 8.4 in and out, rounded; m (0..256) comes
// with the pixel: the edge of the curved picture, its fade and corners, so
// that outside the tube is black.  m = 256 passes the input.  Two pixels of
// latency.
`default_nettype none

// short delay lines stay in flops, not one M10K each
(* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
module crt_mask (
	input  wire         clk,
	input  wire         ce,
	input  wire  [8:0]  m,
	input  wire  [35:0] rgb,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [35:0] rgb_o,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o
);

	// Justification: (reg-b) multiply, then round and output
	// expect: three 12x9 multiplies in logic
	logic [20:0] pr [3];
	(* multstyle = "logic" *) logic [20:0] pr_d [3];
	logic [2:0]  tq;
	always_comb for (int c = 0; c < 3; c++) pr_d[c] = rgb[c*12 +: 12] * m;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) pr[c] <= pr_d[c];
		tq <= {de, hs, vs};
	end
	/* verilator lint_off UNUSEDSIGNAL */
	logic [20:0] rd [3];
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb for (int c = 0; c < 3; c++) rd[c] = pr[c] + 21'd128;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) rgb_o[c*12 +: 12] <= rd[c][19:8];
		{de_o, hs_o, vs_o} <= tq;
	end

endmodule
