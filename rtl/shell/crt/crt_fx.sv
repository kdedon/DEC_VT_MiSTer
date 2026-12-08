// CRT look between the model mux and the video output: luminance,
// persistence, glow, noise, phosphor tint, glass, then the tube geometry
// (curvature, wobble, breathing, edge ripple) on the finished picture, the
// edge mask and a final dither.  The glass sits on the faceplate, so it
// bows with the picture and stops at the tube edge.  Burn-in darkens lit
// pixels in the persistence stage, and its ghost darkens the glass floor.
// All stages run on the pixel clock enable; the picture and its de/hs/vs
// leave 13 line periods plus a fixed number of pixels after they came in,
// whatever the settings.  With all effects off the colours are the plain
// palette.
//
// HDR highlights (HLG): the picture is scaled by 3/4 after persistence, so
// white sits at code 191 (HLG reference white) and only light above white
// reaches codes 192-255: the bloom where it adds to a lit area, and the
// flash of a pixel that has just lit (mono, persistence on).  Scaling
// there leaves the persistence levels and burn in their own terms, lets
// the glow spill above white, and puts the glass, vignette, warp and edge
// mask on the final code values.  Before the glass the picture is whole
// output codes, as in SDR; from the glass on 8.2 and 8.4, dithered.
// Brightness limiter: the headroom above 191 is scaled by a gain that
// falls from 1 to 1/8 as the mean beam level rises (measured by the
// breathing logic, smoothed over two frames), and the glow lets only
// small or contrasting features into it.
`default_nettype none

// short delay lines stay in flops, not one M10K each
(* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
module crt_fx (
	input  wire         clk,
	input  wire         ce,
	input  wire         colour,        // VT340 / VT525: pass RGB
	input  wire         grey,          // VT330: grey level in rgb[23:22]
	input  wire  [1:0]  phos,
	input  wire  [1:0]  glow,
	input  wire         halo,          // glow style: halo, else bloom
	input  wire         wide,          // narrow dots: wider horizontal glow
	input  wire  [1:0]  pix,
	input  wire  [23:0] rgb,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	input  wire         txt,           // text area (burn-in), inside de
	input  wire  [1:0]  noise,         // pixel noise + flicker
	input  wire  [1:0]  gnoise,        // glow noise
	input  wire  [1:0]  glass,         // glass floor, vignette
	input  wire         band,          // roll band
	input  wire  [1:0]  ripple,        // edge ripple
	// persistence and invert; levels in DDR3
	input  wire         rst_n,
	input  wire  [1:0]  persist,
	input  wire         invert,
	input  wire  [1:0]  burn,          // burn-in: off, low, mid, high
	input  wire         bl_start,      // burn image mounted
	input  wire         bl_clr,        // burn image removed
	output logic        sec_req,
	input  wire         sec_done,
	output logic [5:0]  sb_ra,
	input  wire  [31:0] sb_q,
	input  wire         ddr_busy,
	input  wire  [63:0] ddr_dout,
	input  wire         ddr_dout_ready,
	output logic        ddr_rd,
	output logic        ddr_we,
	output logic [28:0] ddr_addr,
	output logic [7:0]  ddr_burstcnt,
	output logic [63:0] ddr_din,
	output logic [7:0]  ddr_be,
	input  wire  [1:0]  curve,         // barrel curvature
	input  wire  [1:0]  efade,         // edge fade off, 16, 32, 64 pixels; round corners
	input  wire  [1:0]  wobble,        // line wobble
	input  wire  [1:0]  breath,        // HV breathing
	input  wire         hdr,           // HDR highlights: HLG
	output logic [23:0] rgb_o,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o
);

	logic [23:0] l_val, g_val;
	logic        l_hs, l_vs, l_de, l_txt, g_hs, g_vs, g_de;
	logic [23:0] g_add, n_val, t_rgb;
	logic        n_hs, n_vs, n_de, t_hs, t_vs, t_de;
	logic [29:0] s_rgb;
	logic        s_hs, s_vs, s_de;
	logic [35:0] w_val, m_rgb;
	logic        w_hs, w_vs, w_de, m_hs, m_vs, m_de;
	logic [8:0]  w_m;

	logic [23:0] p_val;
	logic        p_hs, p_vs, p_de;
	logic [3:0]  p_burn, g_aux;
	logic        p_fresh;
	logic [23:0] h_val;

	// burn ghost: waits for noise and tint (8 pixels)
	localparam int GD = 8;
	// Justification: (reg-d) ghost delay line
	logic [3:0] na [GD];
	always_ff @(posedge clk) if (ce) begin
		na[0] <= g_aux;
		for (int i = 1; i < GD; i++) na[i] <= na[i - 1];
	end

	// beam level for breathing: max(R, G, B) of the tint, then the glass
	// latency (15 pixels: two stages here, 13 flops)
	localparam int BD = 13;
	// Justification: (reg-b) max of two per stage, then delay
	logic [7:0] bm1, bb1, bm2;
	logic [7:0] bq [BD];
	always_ff @(posedge clk) if (ce) begin
		bm1 <= t_rgb[23:16] > t_rgb[15:8] ? t_rgb[23:16] : t_rgb[15:8];
		bb1 <= t_rgb[7:0];
		bm2 <= bm1 > bb1 ? bm1 : bb1;
		bq[0] <= bm2;
		for (int i = 1; i < BD; i++) bq[i] <= bq[i - 1];
	end

	// dither whenever a stage can leave fractions
	wire den = glass != 2'd0 || curve != 2'd0 || efade != 2'd0 || wobble != 2'd0 || breath != 2'd0 || ripple != 2'd0;

	crt_lum u_lum (
		.clk, .ce, .colour, .grey, .invert, .pix, .rgb, .hs, .vs, .de, .txt,
		.val(l_val), .hs_o(l_hs), .vs_o(l_vs), .de_o(l_de), .txt_o(l_txt)
	);

	crt_persist u_persist (
		.clk, .rst_n, .ce, .persist, .burn, .colour,
		.val(l_val), .hs(l_hs), .vs(l_vs), .de(l_de), .txt(l_txt),
		.val_o(p_val), .hs_o(p_hs), .vs_o(p_vs), .de_o(p_de), .burn_o(p_burn), .fresh_o(p_fresh),
		.bl_start, .bl_clr, .sec_req, .sec_done, .sb_ra, .sb_q,
		.ddr_busy, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be
	);

	// HDR scale (the glow registers its input): mono luminance v - v/4,
	// exact at the tint knots (85, 170, 255 to 64, 128, 192); colour
	// floor(3v/4), white 191.  A fresh pixel gets +96 (normal text 224,
	// bold 255).
	function automatic logic [7:0] s34(input logic [7:0] v, input logic c);
		s34 = c ? 8'(({2'd0, v} + {1'b0, v, 1'b0}) >> 2) : v - {2'd0, v[7:2]};
	endfunction
	logic [8:0] h_fl;
	always_comb begin
		h_fl  = {1'b0, s34(p_val[23:16], colour)} + (p_fresh ? 9'd96 : 9'd0);
		h_val = hdr ? {h_fl[8] ? 8'hFF : h_fl[7:0], s34(p_val[15:8], colour), s34(p_val[7:0], colour)} : p_val;
	end
	// ---- brightness limiter: mean beam level of the last measured frame,
	// halved toward each new one; headroom gain 2^-ga + 2^-gb (7: none)
	// from the smoothed mean / 16, taken at the glow's vsync
	logic [7:0] ml;
	// Justification: (reg-a) smoothed mean, vsync edge, frame gain
	logic [7:0] mf;
	logic       gvs_q;
	logic [2:0] ga, gb, gbn;
	assign gb = ~gbn;                    // powers up as 7: gain 1
	/* verilator lint_off UNUSEDSIGNAL */
	logic [8:0] mf_n;
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb mf_n = {1'b0, mf} + {1'b0, ml} + 9'd1;
	always_ff @(posedge clk) if (ce) begin
		gvs_q <= g_vs;
		if (g_vs && !gvs_q) begin
			mf <= mf_n[8:1];
			case (mf[7:4])
				4'd0, 4'd1: {ga, gbn} <= {3'd0, ~3'd7};   // 1
				4'd2:       {ga, gbn} <= {3'd1, ~3'd2};   // 3/4
				4'd3:       {ga, gbn} <= {3'd1, ~3'd3};   // 5/8
				4'd4:       {ga, gbn} <= {3'd1, ~3'd7};   // 1/2
				4'd5:       {ga, gbn} <= {3'd2, ~3'd3};   // 3/8
				4'd6:       {ga, gbn} <= {3'd2, ~3'd4};   // 5/16
				4'd7:       {ga, gbn} <= {3'd2, ~3'd7};   // 1/4
				4'd8:       {ga, gbn} <= {3'd3, ~3'd4};   // 3/16
				4'd9:       {ga, gbn} <= {3'd3, ~3'd5};   // 5/32
				default:    {ga, gbn} <= {3'd3, ~3'd7};   // 1/8
			endcase
		end
	end

	crt_glow u_glow (
		.clk, .ce, .glow, .halo, .wide,
		.val(h_val), .aux(p_burn), .hdr, .ga, .gb, .hs(p_hs), .vs(p_vs), .de(p_de),
		.val_o(g_val), .hs_o(g_hs), .vs_o(g_vs), .de_o(g_de),
		.add_o(g_add), .aux_o(g_aux)
	);

	crt_noise u_noise (
		.clk, .ce, .noise, .gnoise,
		.val(g_val), .add(g_add), .hs(g_hs), .vs(g_vs), .de(g_de),
		.val_o(n_val), .hs_o(n_hs), .vs_o(n_vs), .de_o(n_de)
	);

	crt_tint u_tint (
		.clk, .ce, .colour, .grey, .phos, .hdr,
		.val(n_val), .hs(n_hs), .vs(n_vs), .de(n_de),
		.rgb(t_rgb), .hs_o(t_hs), .vs_o(t_vs), .de_o(t_de)
	);

	crt_glass u_glass (
		.clk, .ce, .glass, .band, .burn, .ghost(colour ? 8'd0 : {na[GD-1], 4'd0}),
		.rgb(t_rgb), .hs(t_hs), .vs(t_vs), .de(t_de),
		.rgb_o(s_rgb), .hs_o(s_hs), .vs_o(s_vs), .de_o(s_de)
	);

	// ---- border around the text area per side, over the last frame with
	// text, for the edge fade: the ramp is at most twice the border (64, 32,
	// 16 pixels from 32, 16, 8), else 8, so text starts at least halfway
	// into the ramp.  fcap: steps below 64 pixels, {B, T, R, L}.
	function automatic logic [1:0] fstep(input logic [10:0] b);
		return b >= 11'd32 ? 2'd0 : b >= 11'd16 ? 2'd1 : b >= 11'd8 ? 2'd2 : 2'd3;
	endfunction
	wire ft = txt && de;
	// Justification: (reg-a) dot and line counters, text extent, caps
	logic        fde_q, fvs_q, fvs_q2, fln, ffr;
	logic [10:0] fx, fy, fl, fe, fr, ftp, fb1;
	logic [7:0]  fcap;
	always_ff @(posedge clk) if (ce) begin
		fde_q  <= de;
		fvs_q  <= vs;
		fvs_q2 <= fvs_q;
		fx     <= de ? fx + 11'd1 : 11'd0;
		if (ft && !fln) fl <= fx;
		if (ft) begin
			fe  <= fx + 11'd1;
			fln <= 1'b1;
		end
		// a line may end on the rising edge of vs: frame end one dot later
		if (fvs_q && !fvs_q2) begin
			if (ffr) fcap <= {fstep(fy - fb1), fstep(ftp), fstep(fr), fstep(fl)};
			fy  <= 11'd0;
			ffr <= 1'b0;
		end else if (!de && fde_q) begin
			fy  <= fy + 11'd1;
			fln <= 1'b0;
			if (fln) begin
				fr  <= fx - fe;
				fb1 <= fy + 11'd1;
				ffr <= 1'b1;
				if (!ffr) ftp <= fy;
			end
		end
	end

	crt_warp u_warp (
		.clk, .ce, .curve, .fade(efade), .fcap, .wobble, .breath, .ripple,
		.val(s_rgb), .bl(bq[BD-1]), .hs(s_hs), .vs(s_vs), .de(s_de),
		.val_o(w_val), .hs_o(w_hs), .vs_o(w_vs), .de_o(w_de), .m_o(w_m), .ml_o(ml)
	);

	crt_mask u_mask (
		.clk, .ce, .m(w_m),
		.rgb(w_val), .hs(w_hs), .vs(w_vs), .de(w_de),
		.rgb_o(m_rgb), .hs_o(m_hs), .vs_o(m_vs), .de_o(m_de)
	);

	crt_dither u_dither (
		.clk, .ce, .en(den),
		.rgb(m_rgb), .hs(m_hs), .vs(m_vs), .de(m_de),
		.rgb_o, .hs_o, .vs_o, .de_o
	);

endmodule
