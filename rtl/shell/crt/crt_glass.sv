// Copyright (c) 2026 by Hrvoje Cavrak
// Adapted for the DEC_VT core: RGB after the phosphor tint, clock enable,
// position and screen size measured from de, vignette on the picture.
//
// The tube face and the light on it, per active pixel:
//  - r^2 from the screen centre, normalised per axis (1.0 at the middle of
//    an edge, 2.0 in a corner); the active size is measured from de, and
//    its reciprocal is divided out serially once per frame.
//  - glass floor: a flat dark level F = 10, 18, 28 (low, mid, high) that
//    is lightest in the middle: F x (1 - 15/64 r^2), 100 % there, 77 % at
//    an edge, 53 % in a corner.
//  - vignette: the picture falls off as 1 - r^2 / 64, 32, 16 (low, mid,
//    high), towards the corners.
//  - composite, screen blend: p + G (1 - p), p the picture x vignette, G
//    the glass level: light reflected off the faceplate shows on the dark
//    phosphor and is lost under a lit one, so lit text keeps its level.
//  - roll band: a triangle 66 lines high adding up to 8 levels, one line
//    further down every frame.
//  - burn ghost: the floor of a burnt pixel is darker and warmer, per
//    channel F (1 - g a_c), g = ghost x 0.10, 0.20, 0.35 / 256 (burn Low,
//    Mid, High), a = 1/2, 1, 2 (R, G, B); ghost 0 leaves F as it is.
// Output 8.2 per channel (dither comes after the tube geometry).  Glass
// off is F = 0 and no vignette: the input unchanged.  Pixels outside de
// pass as they are.  Fifteen pixels of latency.
`default_nettype none

module crt_glass (
	input  wire         clk,
	input  wire         ce,
	input  wire  [1:0]  glass,         // off, low, mid, high
	input  wire         band,
	input  wire  [1:0]  burn,          // off, low, mid, high
	input  wire  [7:0]  ghost,         // burn x 16 of the pixel, with rgb
	input  wire  [23:0] rgb,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [29:0] rgb_o,         // 8.2 each
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o
);

	localparam int TW = 27;            // {de, hs, vs, rgb}
	localparam int NS = 14;            // delay line, stages 1-14

	// ---- position in the picture and its size
	// Justification: (reg-a) raster counters and the last frame's size
	logic        de_q, vs_q;
	logic [10:0] xc, yc, wid, hgt;
	always_ff @(posedge clk) if (ce) begin
		de_q <= de;
		vs_q <= vs;
		xc   <= de ? xc + 11'd1 : 11'd0;
		if (!de && de_q) wid <= xc;
		if (vs && !vs_q) begin
			hgt <= yc;
			yc  <= 11'd0;
		end else if (!de && de_q) yc <= yc + 11'd1;
	end
	wire frame = vs && !vs_q;

	// ---- reciprocals 2^20 / wid and 2^20 / hgt, restoring, one bit per
	// pixel after the start of the frame; sizes below 128 give 0
	// Justification: (reg-a) divider state and results
	logic [4:0]  dc;
	logic [11:0] rem [2];
	logic [20:0] quo [2];
	logic [13:0] rcp [2];
	logic [10:0] den [2];
	logic [11:0] trl [2];
	logic [12:0] dif [2];
	always_comb begin
		den[0] = wid;
		den[1] = hgt;
		for (int k = 0; k < 2; k++) begin
			trl[k] = dc == 5'd22 ? 12'd1 : {rem[k][10:0], 1'b0};
			dif[k] = {1'b0, trl[k]} - {2'b00, den[k]};
		end
	end
	always_ff @(posedge clk) if (ce) begin
		if (vs_q && !vs) dc <= 5'd22;
		else if (dc != 5'd0) dc <= dc - 5'd1;
		for (int k = 0; k < 2; k++) begin
			if (dc >= 5'd2) begin
				rem[k] <= dif[k][12] ? trl[k] : dif[k][11:0];
				quo[k] <= {quo[k][19:0], !dif[k][12]};
			end
			if (dc == 5'd1) rcp[k] <= den[k][10:7] == 4'd0 ? 14'd0 : quo[k][13:0];
		end
	end

	// ---- roll band position: one line per frame, from 66 above the top
	// Justification: (reg-a) band position
	logic signed [11:0] bst;
	always_ff @(posedge clk) if (ce && frame)
		bst <= (bst >= $signed({1'b0, hgt})) ? -12'sd66 : bst + 12'sd1;

	// ---- settings
	logic [7:0] flr;
	always_comb case (glass)
		2'd1:    flr = 8'd10;
		2'd2:    flr = 8'd18;
		2'd3:    flr = 8'd28;
		default: flr = 8'd0;
	endcase


	// ---- the picture and its timing ride along
	// Justification: (reg-d) delay line matching the stages below
	logic [TW-1:0] t [NS];
	always_ff @(posedge clk) if (ce) begin
		t[0] <= {de, hs, vs, rgb};
		for (int i = 1; i < NS; i++) t[i] <= t[i - 1];
	end

	// ---- burn ghost: floor per channel, ready with gsc (pixel at t[7])
	// Justification: (reg-d) ghost waits, then one operation per stage
	logic [7:0]  gq [5];
	logic [6:0]  gk;
	logic [12:0] fd;
	logic [7:0]  flc [3];
	logic [6:0]  kq;
	always_comb case (burn)
		2'd1:    kq = 7'd26;
		2'd2:    kq = 7'd51;
		2'd3:    kq = 7'd90;
		default: kq = 7'd0;
	endcase
	/* verilator lint_off UNUSEDSIGNAL */
	(* multstyle = "logic" *) logic [14:0] gk_d;
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb gk_d = gq[4] * kq;
	always_ff @(posedge clk) if (ce) begin
		gq[0] <= ghost;
		for (int i = 1; i < 5; i++) gq[i] <= gq[i - 1];
		gk <= gk_d[14:8];
		case (glass)                     // flr x gk
			2'd1:    fd <= {3'd0, gk, 3'd0} + {5'd0, gk, 1'b0};
			2'd2:    fd <= {2'd0, gk, 4'd0} + {5'd0, gk, 1'b0};
			2'd3:    fd <= {2'd0, gk, 4'd0} + {3'd0, gk, 3'd0} + {4'd0, gk, 2'd0};
			default: fd <= 13'd0;
		endcase
		flc[0] <= flr - 8'(fd >> 9);
		flc[1] <= flr - 8'(fd >> 8);
		flc[2] <= flr - 8'(fd >> 7);
	end

	// stage 1: offsets from the centre, 2x+1 - w; band distance
	// Justification: (reg-b) one op per stage, stages 1-15
	logic signed [12:0] sx, sy, bd1;
	always_ff @(posedge clk) if (ce) begin
		sx  <= $signed({1'b0, xc, 1'b1}) - $signed({2'b00, wid});
		sy  <= $signed({1'b0, yc, 1'b1}) - $signed({2'b00, hgt});
		bd1 <= $signed({2'b00, yc}) - $signed({bst[11], bst});
	end
	// stage 2: magnitudes; band ramp
	logic [11:0] ax, ay;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [5:0]  rmp_d;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [3:0]  rmp;
	logic        inb;
	always_comb rmp_d = bd1 < 13'sd33 ? bd1[5:0] : 6'(7'd66 - bd1[6:0]);
	always_ff @(posedge clk) if (ce) begin
		ax  <= sx[12] ? 12'(-sx) : sx[11:0];
		ay  <= sy[12] ? 12'(-sy) : sy[11:0];
		inb <= bd1 >= 13'sd0 && bd1 < 13'sd66;
		rmp <= rmp_d[5:2];
	end
	// stage 3: x reciprocal (expect: 12x14, one DSP each); band level
	/* verilator lint_off UNUSEDSIGNAL */
	logic [25:0] mx_d, my_d;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [13:0] mx, my;
	logic [3:0]  bl3;
	always_comb begin
		mx_d = ax * rcp[0];
		my_d = ay * rcp[1];
	end
	always_ff @(posedge clk) if (ce) begin
		mx  <= mx_d[25:12];
		my  <= my_d[25:12];
		bl3 <= band && inb ? rmp : 4'd0;
	end
	// stage 4: normalised, 256 = edge; saturate
	logic [8:0] nx, ny;
	logic [3:0] bl4;
	always_ff @(posedge clk) if (ce) begin
		nx  <= mx[13:9] != 5'd0 ? 9'd511 : mx[8:0];
		ny  <= my[13:9] != 5'd0 ? 9'd511 : my[8:0];
		bl4 <= bl3;
	end
	// stage 5: squares (expect: 9x9, DSP)
	logic [17:0] qx, qy;
	logic [3:0]  bl5;
	always_ff @(posedge clk) if (ce) begin
		qx  <= nx * nx;
		qy  <= ny * ny;
		bl5 <= bl4;
	end
	// stage 6: r^2, 65536 = 1
	logic [18:0] r2;
	logic [3:0]  bl6;
	always_ff @(posedge clk) if (ce) begin
		r2  <= {1'b0, qx} + {1'b0, qy};
		bl6 <= bl5;
	end
	// stage 7: 15 r^2; vignette loss r^2 / 16, 8, 4 (256 = all)
	/* verilator lint_off UNUSEDSIGNAL */
	logic [22:0] k15_d;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [8:0]  k15;
	logic [10:0] vl;
	always_comb k15_d = {r2, 4'd0} - {4'd0, r2};
	logic [3:0]  bl7;
	always_ff @(posedge clk) if (ce) begin
		k15 <= k15_d[22:14];
		case (glass)
			2'd1:    vl <= {6'd0, r2[18:14]};
			2'd2:    vl <= {5'd0, r2[18:13]};
			2'd3:    vl <= {4'd0, r2[18:12]};
			default: vl <= 11'd0;
		endcase
		bl7 <= bl6;
	end
	// stage 8: glass and picture scale (256 = 1)
	logic [8:0] gsc, vsc;
	logic [3:0] bl8;
	always_ff @(posedge clk) if (ce) begin
		gsc <= k15 > 9'd255 ? 9'd1 : 9'd256 - k15;
		vsc <= vl > 11'd255 ? 9'd1 : 9'd256 - vl[8:0];
		bl8 <= bl7;
	end
	// stage 9: glass level in 8.8 (expect: 8x9 each)
	logic [16:0] gl9 [3];
	logic [8:0]  gn9;
	logic [3:0]  bl9;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) gl9[c] <= flc[2 - c] * gsc;
		gn9 <= vsc;
		bl9 <= bl8;
	end
	// stage 10: picture x vignette, 8.8 (expect: 8x9 per channel)
	logic [16:0] fp [3];
	logic [16:0] gl10 [3];
	logic [3:0]  bl10;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) fp[c] <= t[8][c*8 +: 8] * gn9;
		gl10 <= gl9;
		bl10 <= bl9;
	end
	// stage 11: dark share of the phosphor, 256 - p
	logic [16:0] fp11 [3];
	logic [16:0] gl11 [3];
	logic [8:0]  iv11 [3];
	logic [3:0]  bl11;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) iv11[c] <= 9'd256 - {1'b0, fp[c][15:8]};
		fp11 <= fp;
		gl11 <= gl10;
		bl11 <= bl10;
	end
	// stage 12: glass x dark share (expect: 13x9 per channel)
	/* verilator lint_off UNUSEDSIGNAL */
	logic [21:0] gm12 [3];
	/* verilator lint_on UNUSEDSIGNAL */
	logic [16:0] fp12 [3];
	logic [3:0]  bl12;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) gm12[c] <= gl11[c][12:0] * iv11[c];
		fp12 <= fp11;
		bl12 <= bl11;
	end
	// stage 13: plus glass
	logic [17:0] s13 [3];
	logic [3:0]  bl13;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) s13[c] <= {1'b0, fp12[c]} + 18'(gm12[c][20:8]);
		bl13 <= bl12;
	end
	// stage 14: plus band
	logic [18:0] u14 [3];
	always_ff @(posedge clk) if (ce)
		for (int c = 0; c < 3; c++) u14[c] <= {1'b0, s13[c]} + {7'd0, bl13, 8'd0};

	// stage 15: to 8.2, clamp; blanking passes
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++)
			rgb_o[c*10 +: 10] <= !t[13][26] ? {t[13][c*8 +: 8], 2'd0} : u14[c][18:16] != 3'd0 ? 10'h3FF : u14[c][15:6];
		{de_o, hs_o, vs_o} <= t[13][26:24];
	end


endmodule
