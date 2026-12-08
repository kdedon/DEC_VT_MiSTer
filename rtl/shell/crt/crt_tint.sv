// Phosphor tint: luminance (channel 0) to RGB for the mono models.  Each
// channel follows a line through four knots at luminance 0, 85, 170 and
// 255; the knots are the palette, so luminance 0/85/170/255 (mono background,
// dim, normal, bold) and 0/85/170/255 (VT330 grey levels) give exactly those
// colours.  Mono knot 1 is the midpoint of background and normal.
// Between knots: knot + round(d * t * 772 / 65536), d the knot difference,
// t = 0..85; 85 * 772 / 65536 = 1.0013, so t = 85 lands on the next knot
// for any |d| <= 255.  Colour models pass RGB.  Three pixels of latency.
// HDR (HLG): the luminance comes in scaled by 3/4 (knots at 0, 64, 128,
// 192), the knot colours are scaled by 3/4 (white at code 191), and a
// fourth segment runs from there towards the unscaled top knot at 256:
// knot + round(d * t / 64), t = 0..63.
`default_nettype none

module crt_tint (
	input  wire         clk,
	input  wire         ce,
	input  wire         colour,
	input  wire         grey,
	input  wire  [1:0]  phos,          // amber, green, white, white (P4)
	input  wire         hdr,           // HLG: 3/4 knots, segment to the peak
	input  wire  [23:0] val,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [23:0] rgb,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o
);

	// {knot 3, knot 2, knot 1, knot 0}
	function automatic logic [95:0] knots(input logic [1:0] p, input logic g);
		case ({g, p})
			3'b0_00: knots = {24'hFFB30B, 24'hAA7504, 24'h5A3F07, 24'h0A0A0A};   // amber
			3'b0_01: knots = {24'h01FFAF, 24'h01AA73, 24'h055A3E, 24'h0A0A0A};   // green
			3'b0_10: knots = {24'hFFFFFF, 24'hA8A8A8, 24'h595959, 24'h0A0A0A};   // white (paper white)
			3'b0_11: knots = {24'hCBE4FF, 24'h8697AA, 24'h48505A, 24'h0A0A0A};   // white (P4)
			3'b1_00: knots = {24'hFFB30B, 24'hAA7707, 24'h553C04, 24'h000000};
			3'b1_01: knots = {24'h01FFAF, 24'h01AA75, 24'h00553A, 24'h000000};
			3'b1_10: knots = {24'hFFFFFF, 24'hAAAAAA, 24'h555555, 24'h000000};
			default: knots = {24'hCBE4FF, 24'h8798AA, 24'h444C55, 24'h000000};
		endcase
	endfunction

	// knot 4 (HDR only): the top knot unscaled
	function automatic logic [7:0] q34(input logic [7:0] k);
		q34 = 8'(({2'd0, k} + {1'b0, k, 1'b0} + 10'd2) >> 2);
	endfunction
	// {knot 4, knot 3, knot 2, knot 1, knot 0}
	function automatic logic [119:0] kscale(input logic [95:0] k, input logic h);
		kscale[119:96] = k[95:72];
		for (int i = 0; i < 12; i++)
			kscale[i * 8 +: 8] = h ? q34(k[i * 8 +: 8]) : k[i * 8 +: 8];
	endfunction

	// Justification: (reg-b) quasi-static knot table and slopes, off the pixel path
	logic [95:0]        k0;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [119:0]       kn;
	/* verilator lint_on UNUSEDSIGNAL */
	logic [3:0]         sx0, sx1;
	logic [227:0]       sl;   // expect: ~228 4-input LUTs
	always_ff @(posedge clk) k0 <= knots(phos, grey);
	always_ff @(posedge clk) kn <= kscale(k0, hdr);
	always_ff @(posedge clk) {sx1, sx0} <= {sx0, hdr, grey, phos};
	// slopes [segment][channel], 19 bits each: (knot difference) * 772, or
	// << 10 for HDR
	always_ff @(posedge clk)
		case (sx1)
			// BEGIN mktintslopes.py
			4'h0:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h10054, 19'h0BAF8, 19'h0151C, 19'h0F140, 19'h0A2D8, 19'h7F6F4, 19'h0F140, 19'h09FD4, 19'h7F6F4};
			4'h1:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h00000, 19'h10054, 19'h0B4F0, 19'h7F3F0, 19'h0F140, 19'h09FD4, 19'h7F0EC, 19'h0F140, 19'h09CD0};
			4'h2:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h1065C, 19'h1065C, 19'h1065C, 19'h0EE3C, 19'h0EE3C, 19'h0EE3C, 19'h0EE3C, 19'h0EE3C, 19'h0EE3C};
			4'h3:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h0D014, 19'h0E834, 19'h10054, 19'h0BAF8, 19'h0D61C, 19'h0F140, 19'h0BAF8, 19'h0D318, 19'h0F140};
			4'h4:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h10054, 19'h0B4F0, 19'h00C10, 19'h10054, 19'h0B1EC, 19'h0090C, 19'h10054, 19'h0B4F0, 19'h00C10};
			4'h5:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h00000, 19'h10054, 19'h0AEE8, 19'h00304, 19'h10054, 19'h0B1EC, 19'h00000, 19'h10054, 19'h0AEE8};
			4'h6:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h10054, 19'h10054, 19'h10054, 19'h10054, 19'h10054, 19'h10054, 19'h10054, 19'h10054, 19'h10054};
			4'h7:    sl <= {19'h00000, 19'h00000, 19'h00000, 19'h0CD10, 19'h0E530, 19'h10054, 19'h0CA0C, 19'h0E530, 19'h10054, 19'h0CD10, 19'h0E530, 19'h10054};
			4'h8:    sl <= {19'h10000, 19'h0B400, 19'h00C00, 19'h0FC00, 19'h0B800, 19'h01400, 19'h0F000, 19'h0A400, 19'h7F800, 19'h0F000, 19'h09C00, 19'h7F400};
			4'h9:    sl <= {19'h00000, 19'h10000, 19'h0B000, 19'h00000, 19'h0FC00, 19'h0B400, 19'h7F400, 19'h0F000, 19'h09C00, 19'h7F000, 19'h0F000, 19'h09C00};
			4'hA:    sl <= {19'h10000, 19'h10000, 19'h10000, 19'h10400, 19'h10400, 19'h10400, 19'h0EC00, 19'h0EC00, 19'h0EC00, 19'h0EC00, 19'h0EC00, 19'h0EC00};
			4'hB:    sl <= {19'h0CC00, 19'h0E400, 19'h10000, 19'h0CC00, 19'h0E800, 19'h0FC00, 19'h0BC00, 19'h0D400, 19'h0F000, 19'h0B800, 19'h0D000, 19'h0F000};
			4'hC:    sl <= {19'h10000, 19'h0B400, 19'h00C00, 19'h0FC00, 19'h0B400, 19'h00C00, 19'h10000, 19'h0B000, 19'h00800, 19'h10000, 19'h0B400, 19'h00C00};
			4'hD:    sl <= {19'h00000, 19'h10000, 19'h0B000, 19'h00000, 19'h0FC00, 19'h0AC00, 19'h00400, 19'h10000, 19'h0B000, 19'h00000, 19'h10000, 19'h0B000};
			4'hE:    sl <= {19'h10000, 19'h10000, 19'h10000, 19'h0FC00, 19'h0FC00, 19'h0FC00, 19'h10000, 19'h10000, 19'h10000, 19'h10000, 19'h10000, 19'h10000};
			default: sl <= {19'h0CC00, 19'h0E400, 19'h10000, 19'h0CC00, 19'h0E400, 19'h0FC00, 19'h0C800, 19'h0E400, 19'h10000, 19'h0CC00, 19'h0E400, 19'h10000};
			// END mktintslopes.py
		endcase

	// ---- segment and offset
	wire  [7:0] lum = val[23:16];
	logic [1:0] seg;
	logic [7:0] seg_base;
	always_comb begin
		if (hdr)               begin seg = lum[7:6]; seg_base = {lum[7:6], 6'd0}; end
		else if (lum < 8'd85)  begin seg = 2'd0; seg_base = 8'd0;   end
		else if (lum < 8'd170) begin seg = 2'd1; seg_base = 8'd85;  end
		else                   begin seg = 2'd2; seg_base = 8'd170; end
	end
	// Justification: (reg-b) one operation per stage
	logic [23:0]        lo1, raw1;
	logic signed [18:0] sl1 [3];
	logic [6:0]         t1;
	logic [2:0]         tm1;
	always_ff @(posedge clk) if (ce) begin
		case (seg)
			2'd0:    begin lo1 <= kn[0 +: 24];  for (int c = 0; c < 3; c++) sl1[c] <= $signed(sl[c * 19 +: 19]); end
			2'd1:    begin lo1 <= kn[24 +: 24]; for (int c = 0; c < 3; c++) sl1[c] <= $signed(sl[(3 + c) * 19 +: 19]); end
			2'd2:    begin lo1 <= kn[48 +: 24]; for (int c = 0; c < 3; c++) sl1[c] <= $signed(sl[(6 + c) * 19 +: 19]); end
			default: begin lo1 <= kn[72 +: 24]; for (int c = 0; c < 3; c++) sl1[c] <= $signed(sl[(9 + c) * 19 +: 19]); end
		endcase
		t1   <= 7'(lum - seg_base);
		raw1 <= val;
		tm1  <= {de, hs, vs};
	end

	// ---- slope x offset; expect: 3 18x19 DSP halves or ~3 x 60 ALMs
	logic signed [26:0] pr2 [3];
	logic [23:0]        lo2, raw2;
	logic [2:0]         tm2;
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++) pr2[c] <= sl1[c] * $signed({1'b0, t1});
		lo2  <= lo1;
		raw2 <= raw1;
		tm2  <= tm1;
	end

	// ---- knot + rounded step
	logic signed [10:0] step [3];
	logic signed [11:0] v [3];
	always_comb for (int c = 0; c < 3; c++) begin
		step[c] = 11'((pr2[c] + 27'sd32768) >>> 16);
		v[c]    = $signed({4'd0, lo2[c*8 +: 8]}) + 12'(step[c]);
	end
	// Justification: (reg-d) output register
	always_ff @(posedge clk) if (ce) begin
		for (int c = 0; c < 3; c++)
			rgb[c*8 +: 8] <= colour ? raw2[c*8 +: 8] : v[c][11] ? 8'h00 : v[c][8] ? 8'hFF : v[c][7:0];
		{de_o, hs_o, vs_o} <= tm2;
	end

endmodule
