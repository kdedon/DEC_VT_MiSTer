// de, hs and vs delayed by D whole lines.  A line runs from one rising
// edge of hs to the next; for each line the level of every signal at the
// rising edge and the pixel counts of its first two changes are kept, and
// D lines later the signals are rebuilt from them.  Exact for signals that
// change at most twice per line and a constant line length; then the
// output is the input delayed by D lines plus three pixels.
`default_nettype none

module crt_lines #(
	parameter int D = 12               // 2..15
) (
	input  wire  clk,
	input  wire  ce,
	input  wire  hs,
	input  wire  vs,
	input  wire  de,
	output logic hs_o,
	output logic vs_o,
	output logic de_o
);

	localparam logic [10:0] NONE = 11'h7FF;
	localparam logic [3:0]  RDO  = 4'(17 - D);   // read index - write index

	// stage A: pixel count since the rising edge of hs
	// Justification: (reg-a) previous hs, count, signals of this pixel
	logic        hs_q, rise_a;
	logic [10:0] c_a;
	logic [2:0]  s_a;
	always_ff @(posedge clk) if (ce) begin
		hs_q   <= hs;
		rise_a <= hs && !hs_q;
		c_a    <= (hs && !hs_q) ? 11'd0 : (c_a == NONE - 11'd1 ? c_a : c_a + 11'd1);
		s_a    <= {de, hs, vs};
	end

	// stage B: record this line, fetch the one D lines back
	// Justification: (reg-a) line record, record store, line number, fetched record
	logic [2:0]  sp, lv;
	logic [10:0] p1 [3], p2 [3];
	(* ramstyle = "no_rw_check, MLAB" *) logic [68:0] arr [16];
	logic [68:0] rd;
	logic [3:0]  ln;
	logic [10:0] c_b;
	logic [68:0] cur;
	always_comb begin
		cur = {lv, 66'd0};
		for (int j = 0; j < 3; j++) cur[j*22 +: 22] = {p1[j], p2[j]};
	end
	always_ff @(posedge clk) if (ce) begin
		sp  <= s_a;
		c_b <= c_a;
		if (rise_a) begin
			arr[ln] <= cur;
			rd      <= arr[ln + RDO];
			ln      <= ln + 4'd1;
			lv      <= s_a;
			for (int j = 0; j < 3; j++) begin p1[j] <= NONE; p2[j] <= NONE; end
		end else for (int j = 0; j < 3; j++)
			if (s_a[j] != sp[j]) begin
				if (p1[j] == NONE) p1[j] <= c_a;
				else if (p2[j] == NONE) p2[j] <= c_a;
			end
	end

	// stage C: rebuild; {de, hs, vs} = record bits 2, 1, 0
	logic [2:0] o;
	always_comb for (int j = 0; j < 3; j++)
		o[j] = rd[66 + j] ^ (c_b >= rd[j*22 + 11 +: 11]) ^ (c_b >= rd[j*22 +: 11]);
	// Justification: (reg-d) output register
	always_ff @(posedge clk) if (ce) {de_o, hs_o, vs_o} <= o;

endmodule
