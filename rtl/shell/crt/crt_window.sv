// Visible window of the tube around the terminal's text.
//
// Off: the active picture is the text area (the machine's display enable)
// and everything passes unchanged.  CRT: the part of the raster the glass
// showed; Full: the whole trace region (the raster minus horizontal flyback
// and vertical retrace, without the tube's clip).  The window is counted
// from sync, not from display enable: dots from the end of hs (the VT520's
// trace runs into its hs pulse), lines from the first end of hs at or after
// the rising edge of vs.  So it may start before dot or line 0 of the
// machine's counters, and the firmware cannot move it.  Dots between the
// rising edge of vs and the next end of hs are never in the window, so a
// short frame (VT420 at 70 Hz) ends the window at the frame's end.
//
// With a window, pixels outside the text area are black (pix 0, RGB 0) and
// de_o is the window; a text pixel outside the window is not shown.
// Invert turns the text area to its negative in the machine's own terms
// (mono pix 0/1/2/3 to 2/3/0/1, VT330 grey n to 3 - n, colour RGB to its
// complement), so the border stays dark and the vertical hold rolls the
// inverted picture.  Sync passes unchanged.  No latency.
//
// Windows (first dot after hs and width; lines after vs) per raster, from
// the rasters and tube sizes in docs/hardware.md:
//   VT420  CRT 924 at 99, lines 73..571; Full 946 at 86, lines 66..577
//   VT320  1224 at 23, lines 10..313 (raster-limited: CRT = Full)
//   VT340  840 at 72, lines 18..525 (raster-limited)
//   VT5xx  929 at 100, lines 21..529 (raster-limited)
//   VT510  929 at 245, lines 7..463 (13-line rows: 45..425); the frame
//          ends the window at 72 Hz
`default_nettype none

module crt_window (
	input  wire         clk,
	input  wire         ce,
	input  wire  [1:0]  mode,          // off, CRT, full (3: full)
	input  wire  [2:0]  rast,          // VT420, VT320, VT330/VT340, VT520/VT525, VT510, VT510 13-line
	input  wire         invert,
	input  wire         colour,        // VT340 / VT525: RGB
	input  wire         grey,          // VT330: grey level in rgb[23:22]
	input  wire  [1:0]  pix,
	input  wire  [23:0] rgb,
	input  wire         hs,
	input  wire         vs,
	input  wire         hblank,
	input  wire         vblank,
	output logic [1:0]  pix_o,
	output logic [23:0] rgb_o,
	output logic        de_o,
	output logic        txt_o          // text area
);

	localparam logic [2:0] R_420 = 3'd0, R_320 = 3'd1, R_340 = 3'd2, R_510 = 3'd4, R_510T = 3'd5;

	// window: first dot, one past the last dot, first and last line
	logic [10:0] x0, x1;
	logic [9:0]  l0, l1;
	always_comb begin
		case (rast)
			R_420: if (mode == 2'd1) begin x0 = 11'd99; x1 = 11'd1023; l0 = 10'd73; l1 = 10'd571; end
			       else              begin x0 = 11'd86; x1 = 11'd1032; l0 = 10'd66; l1 = 10'd577; end
			R_320:   begin x0 = 11'd23;  x1 = 11'd1247; l0 = 10'd10; l1 = 10'd313; end
			R_340:   begin x0 = 11'd72;  x1 = 11'd912;  l0 = 10'd18; l1 = 10'd525; end
			R_510:   begin x0 = 11'd245; x1 = 11'd1174; l0 = 10'd7;  l1 = 10'd463; end
			R_510T:  begin x0 = 11'd245; x1 = 11'd1174; l0 = 10'd45; l1 = 10'd425; end
			default: begin x0 = 11'd100; x1 = 11'd1029; l0 = 10'd21; l1 = 10'd529; end
		endcase
	end

	// Justification: (reg-a) sync edges, dot and line counters, retrace flag
	logic        hs_q, vs_q, vwait;
	logic [10:0] hc;
	logic [9:0]  vl;
	wire         hs_f = !hs && hs_q;
	wire         vs_r = vs && !vs_q;
	wire  [10:0] hc_c = hs_f ? 11'd0 : (hc == 11'h7FF ? hc : hc + 11'd1);
	wire  [9:0]  vl_c = !hs_f ? vl : (vwait || vs_r) ? 10'd0 : (vl == 10'h3FF ? vl : vl + 10'd1);
	wire         vw_c = hs_f ? 1'b0 : (vs_r || vwait);
	always_ff @(posedge clk) if (ce) begin
		hs_q  <= hs;
		vs_q  <= vs;
		hc    <= hc_c;
		vl    <= vl_c;
		vwait <= vw_c;
	end

	// window flag of the next pixel: the line only changes at the end of hs,
	// which is outside every window (x0 > 1), so the next pixel is hc_c + 1
	// on this line
	// Justification: (reg-b) window compare off the pixel path
	logic win;
	always_ff @(posedge clk) if (ce)
		win <= hc_c >= x0 - 11'd1 && hc_c < x1 - 11'd1 && !vw_c && vl_c >= l0 && vl_c <= l1;

	wire txt = !(hblank || vblank);
	wire on  = mode != 2'd0;
	always_comb begin
		txt_o = txt;
		de_o  = on ? win : txt;
		pix_o = pix;
		rgb_o = rgb;
		if (on && !txt) begin
			pix_o = 2'd0;
			rgb_o = 24'd0;
		end else if (invert && txt) begin
			pix_o = {~pix[1], pix[0]};
			rgb_o = colour ? ~rgb : grey ? {~rgb[23:22], rgb[21:0]} : rgb;
		end
	end

endmodule
