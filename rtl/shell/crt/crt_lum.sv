// Luminance of the machine's pixel.  Mono models: pix 0/1/2/3 (background,
// normal, bold, dim) as 0/170/255/85 in channel 0; VT330: its grey level n
// (rgb[23:22]) as 85n.  Colour models pass RGB.  Channels 1 and 2 are 0
// for the mono models.  Invert: 255 - value on every channel in the
// active area.  txt (the text area) is delayed with de.  One pixel of
// latency.
`default_nettype none

module crt_lum (
	input  wire         clk,
	input  wire         ce,
	input  wire         colour,
	input  wire         grey,
	input  wire         invert,
	input  wire  [1:0]  pix,
	input  wire  [23:0] rgb,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	input  wire         txt,
	output logic [23:0] val,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o,
	output logic        txt_o
);

	logic [7:0] lum;
	always_comb begin
		if (grey) lum = {4{rgb[23:22]}};
		else case (pix)
			2'd1:    lum = 8'd170;
			2'd2:    lum = 8'd255;
			2'd3:    lum = 8'd85;
			default: lum = 8'd0;
		endcase
	end

	// Justification: (reg-d) pipeline stage
	always_ff @(posedge clk) if (ce) begin
		val  <= (colour ? rgb : {lum, 16'd0}) ^ {(invert && de) ? 8'hFF : 8'h00, (invert && de && colour) ? 16'hFFFF : 16'h0000};
		hs_o <= hs;
		vs_o <= vs;
		de_o <= de;
		txt_o <= txt;
	end

endmodule
