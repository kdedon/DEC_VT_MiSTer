// Two-flop synchroniser for one level (or toggle) from another clock domain.
// The source must be a register.
`default_nettype none

module cdc_bit_sync (
	input  logic dst_clk,
	input  logic bit_in,
	output logic bit_out
);
	(* useioff = 0 *) (* PRESERVE *)
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
	logic [1:0] sync_q = 2'b00;
	always_ff @(posedge dst_clk) sync_q <= {sync_q[0], bit_in};
	assign bit_out = sync_q[1];
endmodule
