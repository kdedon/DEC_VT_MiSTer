// hps_io ps2_key (scan set 2: [7:0] code, [8] E0 prefix, [9] pressed,
// [10] toggles per event) to scan set 3 key events for vt520_kbd.
// Pause (E0 77 down only, no break from hps_io) gives set 3 62 make and
// break.  Keys without a set 3 code are dropped.
`default_nettype none

module ps2_set3 (
	input  logic        clk,
	input  logic        rst_n,
	input  logic [10:0] ps2_key,
	output logic        key_stb,
	output logic [7:0]  key_code,
	output logic        key_make
);
	function automatic logic [7:0] set3(input logic e0, input logic [7:0] c);
		logic [7:0] r;
		r = 8'h00;
		if (!e0)
			case (c)
				8'h76: r = 8'h08;  8'h05: r = 8'h07;  8'h06: r = 8'h0F;  8'h04: r = 8'h17;
				8'h0C: r = 8'h1F;  8'h03: r = 8'h27;  8'h0B: r = 8'h2F;  8'h83: r = 8'h37;
				8'h0A: r = 8'h3F;  8'h01: r = 8'h47;  8'h09: r = 8'h4F;  8'h78: r = 8'h56;
				8'h07: r = 8'h5E;  8'h7E: r = 8'h5F;
				8'h5D: r = 8'h5C;  8'h58: r = 8'h14;  8'h14: r = 8'h11;  8'h11: r = 8'h19;
				8'h61: r = 8'h13;
				8'h77: r = 8'h76;  8'h7C: r = 8'h7E;  8'h7B: r = 8'h84;  8'h79: r = 8'h7C;
				8'h0E, 8'h16, 8'h1E, 8'h26, 8'h25, 8'h2E, 8'h36, 8'h3D, 8'h3E, 8'h46, 8'h45,
				8'h4E, 8'h55, 8'h66, 8'h0D, 8'h15, 8'h1D, 8'h24, 8'h2D, 8'h2C, 8'h35, 8'h3C,
				8'h43, 8'h44, 8'h4D, 8'h54, 8'h5B, 8'h1C, 8'h1B, 8'h23, 8'h2B, 8'h34, 8'h33,
				8'h3B, 8'h42, 8'h4B, 8'h4C, 8'h52, 8'h5A, 8'h12, 8'h1A, 8'h22, 8'h21, 8'h2A,
				8'h32, 8'h31, 8'h3A, 8'h41, 8'h49, 8'h4A, 8'h59, 8'h29,
				8'h71, 8'h70, 8'h69, 8'h72, 8'h7A, 8'h6B, 8'h73, 8'h74, 8'h6C, 8'h75, 8'h7D:
					r = c;                       // same code in both sets
				default: r = 8'h00;
			endcase
		else
			case (c)
				8'h7C: r = 8'h57;  8'h11: r = 8'h39;  8'h14: r = 8'h58;  8'h1F: r = 8'h8B;
				8'h27: r = 8'h8C;  8'h2F: r = 8'h8D;  8'h70: r = 8'h67;  8'h6C: r = 8'h6E;
				8'h7D: r = 8'h6F;  8'h71: r = 8'h64;  8'h69: r = 8'h65;  8'h7A: r = 8'h6D;
				8'h75: r = 8'h63;  8'h6B: r = 8'h61;  8'h72: r = 8'h60;  8'h74: r = 8'h6A;
				8'h4A: r = 8'h77;  8'h5A: r = 8'h79;
				default: r = 8'h00;
			endcase
		return r;
	endfunction

	logic tog_q;
	// Justification: (reg-a) Pause break due next clock.
	logic brk_q;
	always_ff @(posedge clk) begin
		logic [7:0] c3;
		logic       ev, pause;
		if (!rst_n) begin
			tog_q <= ps2_key[10]; key_stb <= 1'b0; key_code <= 8'h00; key_make <= 1'b0; brk_q <= 1'b0;
		end else begin
			c3 = set3(ps2_key[8], ps2_key[7:0]);
			ev = tog_q != ps2_key[10];
			pause = ev && ps2_key[9] && ps2_key[8] && ps2_key[7:0] == 8'h77;
			tog_q <= ps2_key[10];
			brk_q <= pause;
			key_stb <= (ev && c3 != 8'h00) || pause || brk_q;
			key_code <= (pause || brk_q) ? 8'h62 : c3;
			key_make <= brk_q ? 1'b0 : ps2_key[9];
		end
	end
endmodule
