// Display aspect of the active picture from the tube's dot and line pitch.
// The active line length w (dots) and the active line count h of the last
// frame are measured from de; the aspect is w x (dot pitch / line pitch) : h,
// so the window, its 80/132 column width, a 70 Hz frame and the border mode
// all get their physical shape.  Pitch ratio x 1024, from the specified
// active areas (docs/hardware.md):
//   VT420  232 x 168 mm on 800 x 417        737
//   VT320  225 x 160 mm on 1200 x 300       360
//   VT330  230 x 150 mm on 800 x 500        981
//   VT340  240 x 156 mm on 800 x 500        985
//   VT5xx  230 x 170 mm on 802 x 480        829
//   VT510  230 x 170 mm on 800 x 432        748
//          13-line rows (72 Hz overscan): lines 547/456 taller  624
// arx = w x ratio / 1024 (rounded), ary = h; 4:3 for a frame without
// active lines.  The product is formed bit-serially after each frame.
`default_nettype none

module crt_aspect (
	input  wire         clk,
	input  wire         ce,
	input  wire  [2:0]  rast,          // VT420, VT320, VT330/VT340, VT520/VT525, VT510, VT510 13-line
	input  wire         grey,          // VT330
	input  wire         de,
	input  wire         vs,
	output logic [11:0] arx,
	output logic [11:0] ary
);

	logic [9:0] k;
	always_comb begin
		case (rast)
			3'd0:    k = 10'd737;
			3'd1:    k = 10'd360;
			3'd2:    k = grey ? 10'd981 : 10'd985;
			3'd4:    k = 10'd748;
			3'd5:    k = 10'd624;
			default: k = 10'd829;
		endcase
	end

	// Justification: (reg-a) line length and line count of this frame
	logic        de_q, vs_q;
	logic [10:0] xc, wl;
	logic [9:0]  yc;
	always_ff @(posedge clk) if (ce) begin
		de_q <= de;
		vs_q <= vs;
		xc   <= de ? (xc == 11'h7FF ? xc : xc + 11'd1) : 11'd0;
		if (!de && de_q) wl <= xc;
		if (vs && !vs_q) yc <= 10'd0;
		else if (!de && de_q && yc != 10'h3FF) yc <= yc + 10'd1;
	end
	wire fs = ce && vs && !vs_q;

	// Justification: (reg-a) frame size, shift-add product, step count, result
	logic [10:0] mw;
	logic [9:0]  mh, mk;
	logic [19:0] acc;                  // partial product, below 2^20 before the last step
	logic [3:0]  n;
	wire  [20:0] sum = {acc, 1'b0} + (mk[9] ? {10'd0, mw} : 21'd0);
	/* verilator lint_off UNUSEDSIGNAL */
	wire  [20:0] rnd = sum + 21'd512;
	/* verilator lint_on UNUSEDSIGNAL */
	always_ff @(posedge clk) begin
		if (fs) begin
			mw  <= wl;
			mh  <= yc;
			mk  <= k;
			acc <= 20'd0;
			n   <= 4'd10;
		end else if (n != 4'd0) begin
			acc <= sum[19:0];
			mk  <= {mk[8:0], 1'b0};
			n   <= n - 4'd1;
			if (n == 4'd1) begin
				arx <= mh == 10'd0 ? 12'd4 : {1'b0, rnd[20:10]};
				ary <= mh == 10'd0 ? 12'd3 : {2'd0, mh};
			end
		end
	end

endmodule
