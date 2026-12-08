// Copyright (c) 2026 by Hrvoje Cavrak
// Adapted for the DEC_VT core: three channels, clock enable, the glow noise
// moved here and applied to the added light the glow stage reports.
//
// Noise of the picture, on luminance (mono) or per channel (colour), one
// free running LFSR for all of it:
//  - glow noise: the light the glow added to a pixel goes up or down by
//    1/4, 3/8 or 1/2 of itself (low, mid, high), on or off and sign at
//    random; a strong halo (112 or more) gets a quarter of that.
//  - pixel noise: every pixel that carries light is multiplied by
//    1 + n, n random in about +-3/4.5/6 % (low, mid, high); a pixel at 0
//    stays 0, blanking is untouched, and inside bright areas (this pixel
//    and the two before at 224 or more) n is cut to a quarter.
//  - slow flicker: the factor also follows a triangle over 64 frames,
//    +-1/2/3 of 256 (low, mid, high).
// Factor 256 is unity, so both settings off give the input unchanged.
// Five pixels of latency, whatever the settings.
`default_nettype none

// short delay lines stay in flops, not one M10K each
(* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
module crt_noise (
	input  wire         clk,
	input  wire         ce,
	input  wire  [1:0]  noise,         // pixel noise + flicker: off, low, mid, high
	input  wire  [1:0]  gnoise,        // glow noise: off, low, mid, high
	input  wire  [23:0] val,
	input  wire  [23:0] add,           // light the glow added to val
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [23:0] val_o,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o
);

	// ---- random source: XNOR feedback, so the power-up state 0 runs
	// Justification: (reg-a) LFSR state
	logic [15:0] lfsr;
	always_ff @(posedge clk) if (ce)
		lfsr <= {lfsr[14:0], ~(lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10])};

	// ---- flicker: frame counter, triangle -16..15 times the setting / 16
	// Justification: (reg-a) frame phase and vs edge
	logic       vs_q;
	logic [5:0] fph;
	always_ff @(posedge clk) if (ce) begin
		vs_q <= vs;
		if (vs && !vs_q) fph <= fph + 6'd1;
	end
	logic        [4:0]  tri_v;
	logic signed [5:0]  tri_c;
	logic signed [8:0]  tc9, fl_p;
	always_comb begin
		tri_v = fph[5] ? ~fph[4:0] : fph[4:0];
		tri_c = $signed({1'b0, tri_v}) - 6'sd16;
		tc9   = {{3{tri_c[5]}}, tri_c};
		fl_p  = (noise[0] ? tc9 : 9'sd0) + (noise[1] ? tc9 <<< 1 : 9'sd0);   // x noise
	end
	// Justification: (reg-b) flicker term, changes once per frame
	logic signed [9:0] fl;
	always_ff @(posedge clk) if (ce) fl <= 10'($signed({fl_p[8], fl_p}) >>> 4);

	// ---- pixel noise term: nibble - 8, times 1 / 1.5 / 2
	logic signed [9:0] ns, nt_d;
	always_comb begin
		ns = $signed({6'd0, lfsr[11:8]}) - 10'sd8;
		case (noise)
			2'd1:    nt_d = ns;
			2'd2:    nt_d = ns + (ns >>> 1);
			2'd3:    nt_d = ns <<< 1;
			default: nt_d = 10'sd0;
		endcase
	end

	// ---- stage 1: glow noise size; noise term
	// Justification: (reg-b) one add per stage
	logic [7:0]  sz [3];
	logic [2:0]  big;
	logic        neg;
	logic [26:0] t1;
	logic signed [9:0] nt;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			case (gnoise)
				2'd1:    sz[c] <= {2'd0, add[c*8+2 +: 6]};
				2'd2:    sz[c] <= {2'd0, add[c*8+2 +: 6]} + {3'd0, add[c*8+3 +: 5]};
				2'd3:    sz[c] <= {1'b0, add[c*8+1 +: 7]};
				default: sz[c] <= 8'd0;
			endcase
			if (!lfsr[4]) sz[c] <= 8'd0;
			big[c] <= add[c*8 +: 8] >= 8'd112;
		end
		neg <= lfsr[5];
		t1  <= {de, hs, vs, val};
		nt  <= nt_d;
	end

	// ---- stage 2: halo up or down; factors for normal and bright areas
	logic [7:0] chg [3];
	logic [8:0] up  [3];
	always_comb for (int c = 0; c < 3; c++) begin
		chg[c] = big[c] ? {2'd0, sz[c][7:2]} : sz[c];
		up[c]  = {1'b0, t1[c*8 +: 8]} + {1'b0, chg[c]};
	end
	// Justification: (reg-b) one add per stage
	logic [7:0]  g2 [3];
	logic [26:24] t2;
	logic [8:0]  ff, fq;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++)
			// chg <= add <= t1 (the glow saturates), so no underflow
			g2[c] <= neg ? t1[c*8 +: 8] - chg[c] : up[c][8] ? 8'hFF : up[c][7:0];
		t2 <= t1[26:24];
		ff <= 9'(10'sd256 + nt + fl);
		fq <= 9'(10'sd256 + (nt >>> 2) + fl);
	end

	// ---- stage 3: the factor per channel
	// Justification: (reg-a) bright history of the last two pixels
	logic [1:0] hi [3];
	logic [7:0] l3 [3];
	logic [8:0] f3 [3];
	logic [26:24] t3;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			hi[c] <= {hi[c][0], g2[c] >= 8'd224};
			l3[c] <= g2[c];
			f3[c] <= (!t2[26] || g2[c] == 8'd0) ? 9'd256 : (g2[c] >= 8'd224 && &hi[c]) ? fq : ff;
		end
		t3 <= t2;
	end

	// ---- stage 4: product (expect: 8x9 unsigned, DSP 9x9 or logic)
	logic [16:0] p4 [3];
	logic [26:24] t4;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) p4[c] <= l3[c] * f3[c];
		t4 <= t3;
	end

	// ---- stage 5: back to 8 bits, saturate
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) val_o[c*8 +: 8] <= p4[c][16] ? 8'hFF : p4[c][15:8];
		{de_o, hs_o, vs_o} <= t4;
	end

endmodule
