// The last stage: 8.4 per channel to 8 bits.  With en, TPDF dither: two
// random nibbles (0..15 each, from a 32-bit XNOR LFSR stepped 8 times per
// pixel) added as (r1 + r2 - 7) / 16 before the cut, so the mean is the
// input rounded and gradients from the glass, vignette, curvature and
// edge fade show no steps.  A channel that is exactly 0 stays 0.  Without
// en the channel is rounded.  Two pixels of latency.
`default_nettype none

module crt_dither (
	input  wire         clk,
	input  wire         ce,
	input  wire         en,
	input  wire  [35:0] rgb,           // 8.4 each
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [23:0] rgb_o,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o
);

	// Justification: (reg-a) LFSR state
	logic [31:0] dl, dn;
	always_comb begin
		dn = dl;
		for (int i = 0; i < 8; i++) dn = {dn[30:0], ~(dn[31] ^ dn[21] ^ dn[1] ^ dn[0])};
	end
	always_ff @(posedge clk) if (ce) dl <= dn;

	// stage 1: plus dither (or one half) and 16; zero marked
	// Justification: (reg-b) add, then clamp and cut
	logic [12:0] u [3];
	logic [2:0]  z;
	logic [2:0]  tq;
	logic [5:0]  dd;
	// r1 + r2 + 9 = (r1 + r2 - 7) + 16, taken off again in stage 2
	always_comb dd = en ? 6'({2'b00, dl[3:0]}) + 6'({2'b00, dl[7:4]}) + 6'd9 : 6'd24;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			u[c] <= 13'(rgb[c*12 +: 12]) + 13'(dd);
			z[c] <= rgb[c*12 +: 12] == 12'd0;
		end
		tq <= {de, hs, vs};
	end
	// stage 2: to 8 bits, less the 16 added, clamped
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++)
			rgb_o[c*8 +: 8] <= z[c] || u[c][12:4] == 9'd0 ? 8'd0 : u[c][12:4] > 9'd256 ? 8'hFF : 8'(u[c][12:4] - 9'd1);
		{de_o, hs_o, vs_o} <= tq;
	end

endmodule
