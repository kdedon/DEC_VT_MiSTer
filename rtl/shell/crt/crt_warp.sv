// Copyright (c) 2026 by Hrvoje Cavrak
// Adapted for the DEC_VT core: resampling in place at the machine's own
// resolution, from a ring of lines, bilinear in both axes.
//
// Tube geometry, on the finished RGB picture (glass included), so the
// glass, its vignette and the roll band bow with the picture:
//  - barrel curvature: each output pixel p (from the centre, 1.0 at an
//    edge centre) takes the picture at p (a + b r^2), a = 1/(1+k),
//    b = k/(1+k); edge midpoints stay, corners move out by k/(1+k).
//    k = 1/64, 1/32, 1/24.  Computed as an offset from p, so with
//    everything off every pixel reads itself exactly.
//  - HV breathing: the horizontal scale shrinks by e, so the picture gets
//    wider; e follows the previous frame's mean luminance x 1/64, 1/32,
//    1/16, with an 8-frame lag.
//  - line wobble: every third frame two random lines move sideways by
//    3/16, 6/16 or 10/16 of a pixel.
//  - edge ripple: supply spikes on the horizontal deflection.  A spike
//    makes one line's sweep wider or narrower about the centre, by A/2 to
//    A (A = 0.5, 1, 2 % of the width), and the deflection rings out over
//    the next lines: e(n) = x(n) + 5/8 e(n-1) - 3/8 e(n-2), so 1, 0.63,
//    0, -0.22, -0.15, 0, 0.05 of the spike.  Spikes come at random lines,
//    16, 48, 144 in 2^20 lines (VT420: about every 2.3, 0.75, 0.25 s),
//    and one in four starts a burst of 2 to 4, 4 to 19 lines apart.
//  - m_o, with val_o, for crt_mask: the share of the four bilinear taps
//    inside the picture (so the bowed edge is anti-aliased and outside is
//    black), with fade on also x an edge fade (smoothstep over 16, 32 or
//    64 pixels for fade 1-3, each side capped by fcap, on the product of
//    the two axes) x round corners (radius 32, anti-aliased); 256 in
//    blanking.
// The input (8.2 per channel) is written to a ring of 24 lines; the output
// timing is the input's delayed by 12 lines (crt_lines), so the picture
// may come from up to 11 lines either side, enough for k = 1/24 up to 500
// lines.  Lines up to 1224 pixels.  Output 8.4 per channel, 0 outside de.
// Latency 12 lines + 27 pixels whatever the settings.
`default_nettype none

// short delay lines stay in flops, not one M10K each
(* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
module crt_warp (
	input  wire         clk,
	input  wire         ce,
	input  wire  [1:0]  curve,
	input  wire  [1:0]  fade,
	input  wire  [7:0]  fcap,          // fade ramp cap per side {B, T, R, L}: 64 px >> n
	input  wire  [1:0]  wobble,
	input  wire  [1:0]  breath,
	input  wire  [1:0]  ripple,
	input  wire  [29:0] val,           // RGB, 8.2 each
	input  wire  [7:0]  bl,            // beam level of the pixel, for breathing
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [35:0] val_o,         // RGB, 8.4 each
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o,
	output logic [8:0]  m_o,
	output logic [7:0]  ml_o           // mean beam level of the last frame
);

	localparam int ROWS = 24;
	localparam int DEP  = 7344;        // ring words per bank: 12 lines x 612
	localparam int LW   = 612;         // words per line and bank
	localparam int NT   = 23;          // timing delay line, stages 1-23

	// ================= input side =================

	// ---- position, size, ring slot (line mod 24)
	// Justification: (reg-a) raster counters and the last frame's size
	logic        de_q, vs_q;
	logic [10:0] xc, yc, wid, hgt;
	logic [4:0]  sc;
	always_ff @(posedge clk) if (ce) begin
		de_q <= de;
		vs_q <= vs;
		xc   <= de ? xc + 11'd1 : 11'd0;
		if (!de && de_q) wid <= xc;
		if (vs && !vs_q) begin
			hgt <= yc;
			yc  <= 11'd0;
			sc  <= 5'd0;
		end else if (!de && de_q) begin
			yc <= yc + 11'd1;
			sc <= sc == 5'(ROWS - 1) ? 5'd0 : sc + 5'd1;
		end
	end

	logic [13:0] rw, rh;
	crt_rcp u_rcp (.clk, .ce, .start(vs_q && !vs), .wid, .hgt, .rw, .rh);

	// line base: h x 612 (512 + 64 + 32 + 4), h = slot / 2
	function automatic logic [12:0] cbase(input logic [3:0] h);
		return {h, 9'd0} + {3'd0, h, 6'd0} + {4'd0, h, 5'd0} + {7'd0, h, 2'd0};
	endfunction

	// ---- ring write: bank {row, column parity}, one pixel per word
	// Justification: (reg-b) write pipeline: base, address, write
	logic        w1_de, w1_rp, w1_cp;
	logic [12:0] w1_base;
	logic [10:0] w1_xh;
	logic [29:0] w1_d;
	logic [3:0]  sh_w;
	always_comb sh_w = sc[4:1];
	always_ff @(posedge clk) if (ce) begin
		w1_de   <= de;
		w1_rp   <= sc[0];
		w1_cp   <= xc[0];
		w1_xh   <= {1'b0, xc[10:1]};
		w1_base <= cbase(sh_w);
		w1_d    <= val;
	end
	logic        w2_we;
	logic [1:0]  w2_b;
	logic [12:0] w2_a;
	logic [29:0] w2_d;
	always_ff @(posedge clk) if (ce) begin
		w2_we <= w1_de && w1_xh < 11'(LW);
		w2_b  <= {w1_rp, w1_cp};
		w2_a  <= w1_base + 13'(w1_xh[9:0]);
		w2_d  <= w1_d;
	end

	// ---- breathing: mean beam level of the last frame
	// Justification: (reg-a) line and frame sums, their scaled means, state
	logic [18:0] lsum;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [32:0] lmul;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [24:0] fsum;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [38:0] fmul;
	/* verilator lint_on UNUSEDSIGNAL */
	logic        lnd, fnd;
	logic [15:0] e16;
	logic [15:0] tgt;
	always_comb begin
		case (breath)
			2'd1:    tgt = 16'(fmul[35:20] >> 6);
			2'd2:    tgt = 16'(fmul[35:20] >> 5);
			default: tgt = 16'(fmul[35:20] >> 4);
		endcase
	end
	// expect: two multiplies (19x14, 25x14), DSP
	always_ff @(posedge clk) if (ce) begin
		lnd <= !de && de_q;
		fnd <= vs && !vs_q;
		if (de) lsum <= lsum + 19'(bl);
		else if (lnd) lsum <= 19'd0;
		if (!de && de_q) lmul <= lsum * rw;
		if (vs && !vs_q) fsum <= 25'd0;
		else if (lnd) fsum <= fsum + 25'(lmul[32:12]);
		if (vs && !vs_q) fmul <= fsum * rh;
		if (breath == 2'd0) e16 <= 16'd0;
		else if (fnd) e16 <= 16'($signed({1'b0, e16}) + (($signed({1'b0, tgt}) - $signed({1'b0, e16})) >>> 3));
	end

	always_comb ml_o = fmul[38:36] != 3'd0 ? 8'hFF : fmul[35:28];

	// ================= output side =================

	logic ld, lh, lv;
	crt_lines #(.D(12)) u_lines (.clk, .ce, .hs, .vs, .de, .hs_o(lh), .vs_o(lv), .de_o(ld));

	// Justification: (reg-a) output raster counters
	logic        ode_q, ovs_q;
	logic [10:0] xo, yo;
	logic [4:0]  so;
	always_ff @(posedge clk) if (ce) begin
		ode_q <= ld;
		ovs_q <= lv;
		xo    <= ld ? xo + 11'd1 : 11'd0;
		if (lv && !ovs_q) begin
			yo <= 11'd0;
			so <= 5'd0;
		end else if (!ld && ode_q) begin
			yo <= yo + 11'd1;
			so <= so == 5'(ROWS - 1) ? 5'd0 : so + 5'd1;
		end
	end

	// ---- timing rides along
	// Justification: (reg-d) delay line matching the stages below
	logic [2:0] t [NT];
	always_ff @(posedge clk) if (ce) begin
		t[0] <= {ld, lh, lv};
		for (int i = 1; i < NT; i++) t[i] <= t[i - 1];
	end

	// ---- settings: b = k/(1+k) in 2^-20, a = 1 - b in 2^-16
	logic [15:0] b20;
	always_comb case (curve)
		2'd1:    b20 = 16'd16132;      // k = 1/64
		2'd2:    b20 = 16'd31775;      // k = 1/32
		2'd3:    b20 = 16'd41943;      // k = 1/24
		default: b20 = 16'd0;
	endcase
	wire [16:0] a16 = 17'd65536 - (17'(b20) >> 4);

	// ---- edge ripple: spikes at line ends, deflection error e in 2^-20
	// Justification: (reg-a) LFSR, burst state, the last two line errors,
	// lines since the last spike
	logic [31:0]        rq;
	logic [1:0]         bcnt;
	logic [4:0]         bgap;
	logic signed [17:0] re1, re2;
	logic [3:0]         rqt;
	logic [19:0]        rthr;
	logic [15:0]        ramp;
	always_comb case (ripple)
		2'd1:    begin rthr = 20'd16;  ramp = 16'd5243;  end   // 0.5 %
		2'd2:    begin rthr = 20'd48;  ramp = 16'd10486; end   // 1 %
		2'd3:    begin rthr = 20'd144; ramp = 16'd20972; end   // 2 %
		default: begin rthr = 20'd0;   ramp = 16'd0;     end
	endcase
	logic               spk_ev, spk;
	logic [15:0]        smag;
	logic signed [17:0] rx, rnew;
	always_comb begin
		spk_ev = rq[19:0] < rthr;
		spk    = bcnt != 2'd0 ? bgap == 5'd0 : spk_ev;
		smag   = (ramp >> 1) + (rq[20] ? ramp >> 4 : 16'd0) + (rq[21] ? (ramp >> 4) << 1 : 16'd0) + (rq[22] ? (ramp >> 4) << 2 : 16'd0);
		rx     = !spk ? 18'sd0 : rq[23] ? -$signed({2'b00, smag}) : $signed({2'b00, smag});
		rnew   = rx + (re1 >>> 1) + (re1 >>> 3) - (re2 >>> 2) - (re2 >>> 3);
	end
	always_ff @(posedge clk) if (ce) begin
		rq <= {rq[30:0], ~(rq[31] ^ rq[21] ^ rq[1] ^ rq[0])};
		if (ripple == 2'd0) begin
			bcnt <= 2'd0;
			re1  <= 18'sd0;
			re2  <= 18'sd0;
			rqt  <= 4'd15;
		end else if (!ld && ode_q) begin
			if (bcnt != 2'd0) begin
				bgap <= spk ? 5'd4 + 5'(rq[27:24]) : bgap - 5'd1;
				if (spk) bcnt <= bcnt - 2'd1;
			end else if (spk && rq[29:28] == 2'd0) begin
				bcnt <= rq[31:30] == 2'd0 ? 2'd1 : rq[31:30];
				bgap <= 5'd4 + 5'(rq[27:24]);
			end
			rqt <= spk ? 4'd0 : rqt == 4'd15 ? 4'd15 : rqt + 4'd1;
			// the ring has died away 15 lines after the last spike
			re1 <= rqt == 4'd15 && !spk ? 18'sd0 : rnew;
			re2 <= rqt == 4'd15 && !spk ? 18'sd0 : re1;
		end
	end

	// horizontal scale 1 - breathing - ripple (2^-16), changed only while
	// stage 7 sees blanking
	// Justification: (reg-a) the line's horizontal scale
	logic signed [17:0] h18;
	always_ff @(posedge clk) if (ce && !t[5][2])
		h18 <= 18'sd65536 - $signed({2'b00, e16}) - (re1 >>> 4);

	// ---- wobble: every third frame, two lines from a 16-bit LFSR
	// Justification: (reg-a) LFSR, frame count, chosen line and shift
	logic [15:0] wl_f;
	logic [1:0]  wfc;
	logic [10:0] wln;
	logic        wsg;
	always_ff @(posedge clk) if (ce) begin
		wl_f <= {wl_f[14:0], ~(wl_f[15] ^ wl_f[13] ^ wl_f[12] ^ wl_f[10])};
		if (lv && !ovs_q) begin
			wfc <= wfc == 2'd2 ? 2'd0 : wfc + 2'd1;
			if (wfc == 2'd0) begin
				wln <= {2'b00, wl_f[8:0]};
				wsg <= wl_f[9];
			end
		end
	end
	logic signed [7:0] wamt;
	always_comb case (wobble)
		2'd1:    wamt = 8'sd12;
		2'd2:    wamt = 8'sd24;
		2'd3:    wamt = 8'sd40;
		default: wamt = 8'sd0;
	endcase

	// Justification: (reg-b) one op per stage, stages 1-24
	// stage 1: offsets from the centre, 2x+1 - w
	logic signed [12:0] dx1, dy1;
	logic [10:0]        x1, y1;
	logic [4:0]         s1;
	always_ff @(posedge clk) if (ce) begin
		dx1 <= $signed({1'b0, xo, 1'b1}) - $signed({2'b00, wid});
		dy1 <= $signed({1'b0, yo, 1'b1}) - $signed({2'b00, hgt});
		{x1, y1, s1} <= {xo, yo, so};
	end
	// stage 2: u, v x 2^20; wobble of this line
	// expect: two 13x15 multiplies, DSP
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [27:0] pu2, pv2;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [7:0]  wo2;
	logic [10:0]        x2, y2;
	logic [4:0]         s2;
	always_ff @(posedge clk) if (ce) begin
		pu2 <= dx1 * $signed({1'b0, rw});
		pv2 <= dy1 * $signed({1'b0, rh});
		wo2 <= (y1 == wln || y1 == wln + 11'd1) ? (wsg ? -wamt : wamt) : 8'sd0;
		{x2, y2, s2} <= {x1, y1, s1};
	end
	// stage 3: u^2, v^2 (u, v in 2^-14)
	// expect: two 18x18 multiplies, DSP
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [35:0] uu3, vv3;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [17:0] u3, v3;
	logic signed [7:0]  wo3;
	logic [10:0]        x3, y3;
	logic [4:0]         s3;
	always_ff @(posedge clk) if (ce) begin
		uu3 <= $signed(pu2[23:6]) * $signed(pu2[23:6]);
		vv3 <= $signed(pv2[23:6]) * $signed(pv2[23:6]);
		u3  <= pu2[23:6];
		v3  <= pv2[23:6];
		{wo3, x3, y3, s3} <= {wo2, x2, y2, s2};
	end
	// stage 4: r^2
	logic [17:0]        r24;
	logic signed [17:0] u4, v4;
	logic signed [7:0]  wo4;
	logic [10:0]        x4, y4;
	logic [4:0]         s4;
	always_ff @(posedge clk) if (ce) begin
		r24 <= 18'(uu3[31:14]) + 18'(vv3[31:14]);
		{u4, v4, wo4, x4, y4, s4} <= {u3, v3, wo3, x3, y3, s3};
	end
	// stage 5: b r^2
	// expect: one 17x19 multiply, DSP
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [35:0] br5;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [17:0] u5, v5;
	logic signed [7:0]  wo5;
	logic [10:0]        x5, y5;
	logic [4:0]         s5;
	always_ff @(posedge clk) if (ce) begin
		br5 <= $signed({1'b0, b20}) * $signed({1'b0, r24});
		{u5, v5, wo5, x5, y5, s5} <= {u4, v4, wo4, x4, y4, s4};
	end
	// stage 6: s = a + b r^2 (2^-16)
	logic [17:0]        sc6;
	logic signed [17:0] u6, v6;
	logic signed [7:0]  wo6;
	logic [10:0]        x6, y6;
	logic [4:0]         s6;
	always_ff @(posedge clk) if (ce) begin
		sc6 <= 18'(a16) + 18'(br5[33:18]);
		{u6, v6, wo6, x6, y6, s6} <= {u5, v5, wo5, x5, y5, s5};
	end
	// stage 7: horizontal scale s h; vertical s - 1
	// expect: one 18x18 multiply, DSP
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [35:0] sx7;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [17:0] gy7, u7, v7;
	logic signed [7:0]  wo7;
	logic [10:0]        x7, y7;
	logic [4:0]         s7;
	always_ff @(posedge clk) if (ce) begin
		sx7 <= $signed(sc6) * h18;
		gy7 <= $signed(sc6) - 18'sd65536;
		{u7, v7, wo7, x7, y7, s7} <= {u6, v6, wo6, x6, y6, s6};
	end
	// stage 8: horizontal s h - 1
	logic signed [17:0] gx8, gy8, u8, v8;
	logic signed [7:0]  wo8;
	logic [10:0]        x8, y8;
	logic [4:0]         s8;
	always_ff @(posedge clk) if (ce) begin
		gx8 <= $signed(sx7[33:16]) - 18'sd65536;
		{gy8, u8, v8, wo8, x8, y8, s8} <= {gy7, u7, v7, wo7, x7, y7, s7};
	end
	// stage 9: offset in u, v (2^-30)
	// expect: two 18x18 multiplies, DSP
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [35:0] du9, dv9;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [7:0]  wo9;
	logic [10:0]        x9, y9;
	logic [4:0]         s9;
	always_ff @(posedge clk) if (ce) begin
		du9 <= u8 * gx8;
		dv9 <= v8 * gy8;
		{wo9, x9, y9, s9} <= {wo8, x8, y8, s8};
	end
	// stage 10: offset x 2 in pixels (2^-14)
	// expect: two 18x12 multiplies, DSP
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [29:0] dX10, dY10;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [7:0]  wo10;
	logic [10:0]        x10, y10;
	logic [4:0]         s10;
	always_ff @(posedge clk) if (ce) begin
		dX10 <= $signed(du9[33:16]) * $signed({1'b0, wid});
		dY10 <= $signed(dv9[33:16]) * $signed({1'b0, hgt});
		{wo10, x10, y10, s10} <= {wo9, x9, y9, s9};
	end
	// stage 11: offsets in 1/64 pixel, wobble added
	logic signed [15:0] ox11, oy11;
	logic [10:0]        x11, y11;
	logic [4:0]         s11;
	always_ff @(posedge clk) if (ce) begin
		ox11 <= dX10[24:9] + 16'(wo10);
		oy11 <= dY10[24:9];
		{x11, y11, s11} <= {x10, y10, s10};
	end
	// stage 12: source position; ring slot of its line (unwrapped)
	logic signed [18:0] xs12, ys12;
	logic signed [10:0] sr12;
	logic               win12;
	wire signed [9:0] dl11 = oy11[15:6];
	always_ff @(posedge clk) if (ce) begin
		xs12  <= $signed({2'b00, x11, 6'd0}) + 19'(ox11);
		ys12  <= $signed({2'b00, y11, 6'd0}) + 19'(oy11);
		sr12  <= $signed({6'd0, s11}) + 11'(dl11);
		win12 <= dl11 >= -10'sd11 && dl11 <= 10'sd10;
	end
	// stage 13: slot, taps inside the picture, margins
	wire signed [12:0] xi12 = xs12[18:6], yi12 = ys12[18:6];
	wire signed [12:0] wi = $signed({2'b00, wid}), hi = $signed({2'b00, hgt});
	logic [4:0]         sl13;
	logic               cv0_13, cv1_13, rv0_13, rv1_13;
	logic signed [12:0] xi13;
	logic [5:0]         fx13, fy13;
	logic signed [18:0] mxa13, mxb13, mya13, myb13;
	always_ff @(posedge clk) if (ce) begin
		sl13   <= sr12 < 11'sd0 ? 5'(sr12 + 11'sd24) : sr12 >= 11'sd24 ? 5'(sr12 - 11'sd24) : 5'(sr12);
		cv0_13 <= xi12 >= 13'sd0 && xi12 < wi;
		cv1_13 <= xi12 >= -13'sd1 && xi12 < wi - 13'sd1;
		rv0_13 <= win12 && yi12 >= 13'sd0 && yi12 < hi;
		rv1_13 <= win12 && yi12 >= -13'sd1 && yi12 < hi - 13'sd1;
		xi13   <= xi12;
		fx13   <= xs12[5:0];
		fy13   <= ys12[5:0];
		mxa13  <= xs12;
		mxb13  <= $signed({2'b00, wid - 11'd1, 6'd0}) - xs12;
		mya13  <= ys12;
		myb13  <= $signed({2'b00, hgt - 11'd1, 6'd0}) - ys12;
	end
	// stage 14: line of each bank; coverage per axis; margins
	logic [3:0]         hE14, hO14;
	logic signed [11:0] xhE14, xhO14;
	logic               sp14, xp14;
	logic [3:0]         vl14;          // {rv1, rv0, cv1, cv0}
	logic [5:0]         fx14, fy14;
	logic [6:0]         cx14, cy14;
	logic signed [18:0] mx14, my14;
	logic [10:0]        fl14, fr14, ft14, fb14;
	// edge fade ramp per side: 8 pixels << k, k = min(fade, 3 - cap); the
	// margin in 1/64 pixel scaled so that 1024 is the ramp's end
	function automatic logic [10:0] clampf(input logic signed [18:0] v);
		return v < 19'sd0 ? 11'd0 : v > 19'sd1024 ? 11'd1024 : 11'(v);
	endfunction
	function automatic logic [10:0] fsc(input logic signed [18:0] v, input logic [1:0] k);
		return clampf(k == 2'd0 ? v <<< 1 : v >>> (k - 2'd1));
	endfunction
	function automatic logic [1:0] fk(input logic [1:0] f, input logic [1:0] c);
		return f < 2'd3 - c ? f : 2'd3 - c;
	endfunction
	// Justification: (reg-b) ramp per side, quasi-static, off the pixel path
	logic [1:0] kl, kr, kt, kb;
	always_ff @(posedge clk) if (ce) begin
		kl <= fk(fade, fcap[1:0]);
		kr <= fk(fade, fcap[3:2]);
		kt <= fk(fade, fcap[5:4]);
		kb <= fk(fade, fcap[7:6]);
	end
	always_ff @(posedge clk) if (ce) begin
		hO14  <= sl13[4:1];
		hE14  <= !sl13[0] ? sl13[4:1] : (sl13[4:1] == 4'd11 ? 4'd0 : sl13[4:1] + 4'd1);
		xhO14 <= xi13[12:1];
		xhE14 <= xi13[12:1] + 12'(xi13[0]);
		sp14  <= sl13[0];
		xp14  <= xi13[0];
		vl14  <= {rv1_13, rv0_13, cv1_13, cv0_13};
		{fx14, fy14} <= {fx13, fy13};
		cx14  <= (cv0_13 ? 7'd64 - 7'(fx13) : 7'd0) + (cv1_13 ? 7'(fx13) : 7'd0);
		cy14  <= (rv0_13 ? 7'd64 - 7'(fy13) : 7'd0) + (rv1_13 ? 7'(fy13) : 7'd0);
		mx14  <= mxa13 < mxb13 ? mxa13 : mxb13;
		my14  <= mya13 < myb13 ? mya13 : myb13;
		fl14  <= fsc(mxa13, kl);
		fr14  <= fsc(mxb13, kr);
		ft14  <= fsc(mya13, kt);
		fb14  <= fsc(myb13, kb);
	end
	// stage 15: line base and column per bank; coverage; fade; corner
	wire signed [11:0] xlim = 12'(LW);
	logic [12:0]  bE15, bO15;
	logic [9:0]   xaE15, xaO15;
	logic         sp15, xp15;
	logic [3:0]   vl15;
	logic [5:0]   fx15, fy15;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [12:0]  cov15;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [8:0]   fx15r, fy15r;
	logic [11:0]  ex15, ey15;
	function automatic logic [11:0] clampm(input logic signed [18:0] v);
		return v < 19'sd0 ? 12'd0 : v > 19'sd2048 ? 12'd2048 : 12'(v);
	endfunction
	always_ff @(posedge clk) if (ce) begin
		bE15  <= cbase(hE14);
		bO15  <= cbase(hO14);
		xaE15 <= (xhE14 < 12'sd0 || xhE14 >= xlim) ? 10'd0 : xhE14[9:0];
		xaO15 <= (xhO14 < 12'sd0 || xhO14 >= xlim) ? 10'd0 : xhO14[9:0];
		{sp15
, xp15, vl15, fx15, fy15} <= {sp14, xp14, vl14, fx14, fy14};
		cov15 <= cx14 * cy14;
		fx15r <= 9'((fl14 < fr14 ? fl14 : fr14) >> 2);
		fy15r <= 9'((ft14 < fb14 ? ft14 : fb14) >> 2);
		ex15  <= 12'd2048 - clampm(mx14);
		ey15  <= 12'd2048 - clampm(my14);
	end
	// stage 16: ring addresses; mask products
	logic [12:0]  ra16 [4];            // bank {row parity, column parity}
	logic         sp16, xp16;
	logic [3:0]   vl16;
	logic [5:0]   fx16, fy16;
	logic [8:0]   c16;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [17:0]  fe16;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [23:0]  ex16, ey16;
	always_ff @(posedge clk) if (ce) begin
		ra16[0] <= bE15 + 13'(xaE15);
		ra16[1] <= bE15 + 13'(xaO15);
		ra16[2] <= bO15 + 13'(xaE15);
		ra16[3] <= bO15 + 13'(xaO15);
		{sp16, xp16, vl16, fx16, fy16} <= {sp15, xp15, vl15, fx15, fy15};
		c16  <= cov15[12:4];
		fe16 <= fx15r * fy15r;
		ex16 <= ex15 * ex15;
		ey16 <= ey15 * ey15;
	end

	// ---- the ring: 4 banks, one 30-bit pixel per word
	logic [29:0] q [4];
	genvar b;
	generate
	for (b = 0; b < 4; b++) begin : g_bank
		crt_wram #(.AW(13), .DW(30), .DEPTH(DEP)) u_ram (
			.clk, .ce,
			.we(w2_we && w2_b == 2'(b)), .wa(w2_a), .wd(w2_d),
			.ra(ra16[b]), .q(q[b])
		);
	end
	endgenerate

	// stage 17: (ring read); fade ramp position t (256 = inside)
	logic         sp17, xp17;
	logic [3:0]   vl17;
	logic [5:0]   fx17, fy17;
	logic [8:0]   c17, fe17;
	logic [24:0]  d17;
	always_ff @(posedge clk) if (ce) begin
		{sp17, xp17, vl17, fx17, fy17} <= {sp16, xp16, vl16, fx16, fy16};
		c17  <= c16;
		fe17 <= fade != 2'd0 ? 9'(fe16[17:8]) : 9'd256;
		d17  <= 25'(ex16) + 25'(ey16);
	end
	// stage 18: the four taps, zero outside the picture; t^2, 768 - 2t
	logic [29:0]  p00, p01, p10, p11;
	logic [5:0]   fx18, fy18;
	logic [8:0]   c18;
	logic [16:0]  tt18;
	logic [9:0]   tk18;
	logic signed [25:0] e18;
	always_ff @(posedge clk) if (ce) begin
		p00 <= vl17[2] && vl17[0] ? q[{sp17, xp17}]   : 30'd0;
		p01 <= vl17[2] && vl17[1] ? q[{sp17, !xp17}]  : 30'd0;
		p10 <= vl17[3] && vl17[0] ? q[{!sp17, xp17}]  : 30'd0;
		p11 <= vl17[3] && vl17[1] ? q[{!sp17, !xp17}] : 30'd0;
		{fx18, fy18, c18} <= {fx17, fy17, c17};
		tt18 <= fe17 * fe17;               // expect: 9x9
		tk18 <= 10'd768 - {fe17, 1'b0};
		e18  <= 26'sd4194304 - $signed({1'b0, d17});
	end
	// stage 19: horizontal differences; smoothstep t^2 (768 - 2t); corner
	logic signed [10:0] hd0 [3], hd1 [3];
	logic [9:0]         a0 [3], a1 [3];
	logic [5:0]         fx19, fy19;
	logic [8:0]         c19, cc19;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [26:0]        sm19;
	/* verilator lint_on UNUSEDSIGNAL */
	logic signed [16:0] cr;
	always_comb cr = 17'(e18 >>> 10) + 17'sd128;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			hd0[c] <= $signed({1'b0, p01[c*10 +: 10]}) - $signed({1'b0, p00[c*10 +: 10]});
			hd1[c] <= $signed({1'b0, p11[c*10 +: 10]}) - $signed({1'b0, p10[c*10 +: 10]});
			a0[c]  <= p00[c*10 +: 10];
			a1[c]  <= p10[c*10 +: 10];
		end
		{fx19, fy19, c19} <= {fx18, fy18, c18};
		sm19 <= tt18 * tk18;               // expect: 17x10, DSP
		cc19 <= fade == 2'd0 ? 9'd256 : cr < 17'sd0 ? 9'd0 : cr > 17'sd256 ? 9'd256 : 9'(cr);
	end
	// stage 20: x fraction; coverage x fade
	// expect: six 11x7 multiplies in logic, one 9x9
	logic signed [17:0] hm0 [3], hm1 [3];
	(* multstyle = "logic" *) logic signed [17:0] hm0_d [3], hm1_d [3];
	logic [9:0]         a0_20 [3], a1_20 [3];
	logic [5:0]         fy20;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [17:0]        m20;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [8:0]         cc20;
	always_comb for (int c = 0; c < 3; c++) begin
		hm0_d[c] = hd0[c] * $signed({1'b0, fx19});
		hm1_d[c] = hd1[c] * $signed({1'b0, fx19});
	end
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			hm0[c] <= hm0_d[c];
			hm1[c] <= hm1_d[c];
		end
		a0_20 <= a0;
		a1_20 <= a1;
		fy20 <= fy19;
		m20  <= c19 * sm19[24:16];
		cc20 <= cc19;
	end
	// stage 21: top and bottom rows (8.4); x corner
	logic [11:0] tr [3], br [3];
	logic [5:0]  fy21;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [17:0] m21;
	logic signed [17:0] tsum [3], bsum [3];
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb for (int c = 0; c < 3; c++) begin
		tsum[c] = $signed({2'b00, a0_20[c], 6'd0}) + hm0[c] + 18'sd8;
		bsum[c] = $signed({2'b00, a1_20[c], 6'd0}) + hm1[c] + 18'sd8;
	end
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			tr[c] <= tsum[c][15:4];
			br[c] <= bsum[c][15:4];
		end
		fy21 <= fy20;
		m21  <= 18'(m20[16:8]) * cc20;
	end
	// stage 22: vertical difference
	logic signed [12:0] vd [3];
	logic [11:0]        tr22 [3];
	logic [5:0]         fy22;
	logic [8:0]         m22;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) vd[c] <= $signed({1'b0, br[c]}) - $signed({1'b0, tr[c]});
		tr22 <= tr;
		fy22 <= fy21;
		m22  <= m21[16:8];
	end
	// stage 23: y fraction
	// expect: three 13x7 multiplies in logic
	logic signed [19:0] vm [3];
	(* multstyle = "logic" *) logic signed [19:0] vm_d [3];
	logic [11:0]        tr23 [3];
	logic [8:0]         m23;
	always_comb for (int c = 0; c < 3; c++) vm_d[c] = vd[c] * $signed({1'b0, fy22});
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) vm[c] <= vm_d[c];
		tr23 <= tr22;
		m23  <= m22;
	end
	// stage 24: output
	/* verilator lint_off UNUSEDSIGNAL */
	logic signed [20:0] vsum [3];
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb for (int c = 0; c < 3; c++) vsum[c] = $signed({3'b000, tr23[c], 6'd0}) + 21'(vm[c]) + 21'sd32;
	// Justification: (reg-d) output register
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) val_o[c*12 +: 12] <= t[NT-1][2] ? vsum[c][17:6] : 12'd0;
		m_o <= t[NT-1][2] ? m23 : 9'd256;
		{de_o, hs_o, vs_o} <= t[NT-1];
	end

endmodule
