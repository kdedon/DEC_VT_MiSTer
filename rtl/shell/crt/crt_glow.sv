// Copyright (c) 2026 by Hrvoje Cavrak
// Adapted for the DEC_VT core: three channels, clock enable, line buffers
// addressed by the position in the line, horizontal kernel width.
//
// Glow: the light of a lit pixel spills into its neighbours.  Each channel
// is blurred horizontally with taps 1 4 6 4 1 / 16 and vertically with
// 1 2 1 / 4.  Bloom adds the blur to the sharp pixel; halo adds only
// what the blur has above the sharp pixel, max(0, blur - sharp), so flat
// areas keep their level and only darker neighbours light up.  The added
// light is scaled by glow: 0 off, 1 half, 2 three quarters, 3 all of it;
// the sum saturates.
// wide spaces the horizontal taps two pixels apart (narrow dots).
//
// The vertical blur needs the line below, so the picture, de, hs and vs
// all pass through a line buffer and come out one line period plus 12
// pixels later, whatever the settings.  The buffers are addressed by
// the pixel count since the rising edge of hs (lines up to 2048 pixels).
// Blanking pixels and glow off give the sharp pixel unchanged.
//
// HDR (hdr): codes above 191 are headroom.  A pixel may go above 191 by
// at most its own headroom (the fresh-phosphor flash) plus its contrast
// with its surround, sharp - blur - 32, at most 64: a lone dot or stroke
// keeps its bloom, a uniformly lit area stops at 191, since a tube can
// drive a small spot well above the level it can hold over a large area.
// The headroom left is then scaled by 2^-ga + 2^-gb (ga, gb 7: none),
// the brightness limiter's gain for the frame.
`default_nettype none

// short delay lines stay in flops, not one M10K each
(* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
module crt_glow (
	input  wire         clk,
	input  wire         ce,
	input  wire  [1:0]  glow,
	input  wire         halo,
	input  wire         wide,
	input  wire  [23:0] val,
	input  wire  [3:0]  aux,           // side value, delayed with the sharp pixel
	input  wire         hdr,
	input  wire  [2:0]  ga,            // headroom gain 2^-ga + 2^-gb, frame-stable
	input  wire  [2:0]  gb,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [23:0] val_o,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o,
	output logic [23:0] add_o,         // light added to val_o, before saturation
	output logic [3:0]  aux_o
);

	// timing and sharp pixel travel together: {de, hs, vs, val}
	localparam int TW = 31;

	// ---- horizontal blur: nine samples of the blanked picture, centre 4
	// Justification: (reg-d) tap delay line and its sharp/timing twin
	logic [23:0]   sh [9];
	logic [TW-1:0] ts [5];
	always_ff @(posedge clk) if (ce) begin
		sh[0] <= de ? val : 24'd0;
		for (int i = 1; i < 9; i++) sh[i] <= sh[i - 1];
		ts[0] <= {aux, de, hs, vs, val};
		for (int i = 1; i < 5; i++) ts[i] <= ts[i - 1];
	end

	logic [23:0] t0, t1, t3, t4;
	always_comb begin
		t0 = wide ? sh[8] : sh[6];
		t1 = wide ? sh[6] : sh[5];
		t3 = wide ? sh[2] : sh[3];
		t4 = wide ? sh[0] : sh[2];
	end

	// Justification: (reg-b) adder tree split in two stages
	logic [8:0]    pa [3], qa [3];
	logic [10:0]   ca [3];
	logic [TW-1:0] ta;
	logic [7:0]    bh [3];
	logic [TW-1:0] tb;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			pa[c] <= {1'b0, t0[c*8 +: 8]} + {1'b0, t4[c*8 +: 8]};
			qa[c] <= {1'b0, t1[c*8 +: 8]} + {1'b0, t3[c*8 +: 8]};
			ca[c] <= {1'b0, sh[4][c*8 +: 8], 2'b00} + {2'b00, sh[4][c*8 +: 8], 1'b0};
		end
		ta <= ts[4];
	end
	logic [11:0] hsum [3];
	always_comb for (int c = 0; c < 3; c++) hsum[c] = {3'd0, pa[c]} + {1'b0, qa[c], 2'b00} + {1'b0, ca[c]};
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) bh[c] <= hsum[c][11:4];
		tb <= ta;
	end

	// ---- position in the line of the data in tb/bh
	// Justification: (reg-a) line position, saturating at the buffer end
	logic [10:0] pos, pos_d;
	always_ff @(posedge clk) if (ce) begin
		if (ta[25] && !tb[25]) pos <= 11'd0;
		else if (pos != 11'h7FF) pos <= pos + 11'd1;
		pos_d <= pos;
	end

	// ---- line buffers: read at pos, write the same position one pixel later
	localparam int PW = TW + 24;
	logic [PW-1:0] cur, prv;
	logic [23:0]   bef, cur_bh;
	(* ramstyle = "no_rw_check, M10K" *) logic [PW-1:0] prv_buf [2048];
	(* ramstyle = "no_rw_check, M10K" *) logic [23:0]   bef_buf [2048];
	always_ff @(posedge clk) if (ce) begin
		prv_buf[pos_d] <= cur;
		prv <= prv_buf[pos];
	end
	always_ff @(posedge clk) if (ce) begin
		bef_buf[pos_d] <= prv[23:0];
		bef <= bef_buf[pos];
	end
	// Justification: (reg-d) the current line, aligned with the buffer reads
	always_ff @(posedge clk) if (ce) begin
		cur    <= {tb, bh[2], bh[1], bh[0]};
		cur_bh <= {bh[2], bh[1], bh[0]};
	end

	// ---- vertical blur, centred on the previous line
	logic [9:0] vsum [3];
	always_comb for (int c = 0; c < 3; c++)
		vsum[c] = {2'd0, cur_bh[c*8 +: 8]} + {1'b0, prv[c*8 +: 8], 1'b0} + {2'd0, bef[c*8 +: 8]};
	// Justification: (reg-b) one add per stage
	logic [7:0]    vb [3];
	logic [TW-1:0] td;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) vb[c] <= vsum[c][9:2];
		td <= prv[PW-1:24];
	end

	// ---- light to add: the blur, or the part of it above the sharp pixel
	logic [8:0] dif [3];
	always_comb for (int c = 0; c < 3; c++) dif[c] = {1'b0, vb[c]} - {1'b0, td[c*8 +: 8]};
	// HDR: contrast with the surround, sharp - blur - 32, clamped to 0..64
	localparam logic [9:0] MARGIN = 10'd32;
	logic [9:0] ctr [3];
	always_comb for (int c = 0; c < 3; c++) ctr[c] = {2'd0, td[c*8 +: 8]} - {2'd0, vb[c]} - MARGIN;
	// Justification: (reg-b) one add per stage
	logic [7:0]    sp [3];
	logic [6:0]    lc [3];
	logic [TW-1:0] tp;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			sp[c] <= !halo ? vb[c] : dif[c][8] ? 8'd0 : dif[c][7:0];
			lc[c] <= ctr[c][9] ? 7'd0 : ctr[c][8:6] != 3'd0 ? 7'd64 : ctr[c][6:0];
		end
		tp <= td;
	end

	// ---- scale it; nothing in blanking
	logic [7:0] gs [3];
	always_comb for (int c = 0; c < 3; c++) begin
		case (glow)
			2'd1:    gs[c] = {1'b0, sp[c][7:1]};
			2'd2:    gs[c] = sp[c] - {2'b00, sp[c][7:2]};
			2'd3:    gs[c] = sp[c];
			default: gs[c] = 8'd0;
		endcase
		if (!tp[26]) gs[c] = 8'd0;
	end
	// HDR: allowed headroom = own headroom (tp - 191) + contrast, at most
	// 64; the sum's headroom tp + gs - 191
	logic [7:0] cs [3];
	always_comb for (int c = 0; c < 3; c++)
		cs[c] = {1'b0, lc[c]} + (tp[c*8+6 +: 2] == 2'b11 ? {2'd0, tp[c*8 +: 6]} + 8'd1 : 8'd0);
	// Justification: (reg-b) one add per stage
	logic [7:0]    ge [3];
	logic [6:0]    cap [3];
	logic [9:0]    hd [3];
	logic [TW-1:0] te;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) begin
			ge[c]  <= gs[c];
			cap[c] <= cs[c] > 8'd64 ? 7'd64 : cs[c][6:0];
			hd[c]  <= {2'd0, tp[c*8 +: 8]} + {2'd0, gs[c]} - 10'd191;
		end
		te <= tp;
	end

	// ---- add back on the sharp pixel, saturate; HDR: 191 + the scaled
	// headroom, min(hd, cap) (2^-7 of at most 64 is nothing)
	logic [8:0] sum [3];
	logic [6:0] hm [3];
	logic [7:0] hv [3];
	always_comb for (int c = 0; c < 3; c++) begin
		sum[c] = {1'b0, te[c*8 +: 8]} + {1'b0, ge[c]};
		hm[c]  = hd[c] < {3'd0, cap[c]} ? hd[c][6:0] : cap[c];
		hv[c]  = 8'd191 + {1'b0, hm[c] >> ga} + {1'b0, hm[c] >> gb};
	end
	// Justification: (reg-d) output register
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++)
			val_o[c*8 +: 8] <= hdr && !hd[c][9] && hd[c] != 10'd0 ? hv[c] : sum[c][8] ? 8'hFF : sum[c][7:0];
		{de_o, hs_o, vs_o} <= te[26:24];
		aux_o <= te[30:27];
	end

	// Justification: (reg-d) the added light, aligned with val_o
	always_ff @(posedge clk) if (ce)
		for (int c = 0; c < 3; c++) add_o[c*8 +: 8] <= ge[c];

endmodule
