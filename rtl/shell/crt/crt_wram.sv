// Simple dual-port RAM, registered read under ce, old data on a collision.
`default_nettype none

module crt_wram #(
	parameter int AW    = 13,
	parameter int DW    = 8,
	parameter int DEPTH = 5120
) (
	input  wire           clk,
	input  wire           ce,
	input  wire           we,
	input  wire  [AW-1:0] wa,
	input  wire  [DW-1:0] wd,
	input  wire  [AW-1:0] ra,
	output logic [DW-1:0] q
);

	(* ramstyle = "M10K, no_rw_check" *) logic [DW-1:0] mem [DEPTH];
	always_ff @(posedge clk) if (ce) begin
		if (we) mem[wa] <= wd;
		q <= mem[ra];
	end

endmodule
