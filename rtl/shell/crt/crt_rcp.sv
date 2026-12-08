// 2^20 / wid and 2^20 / hgt by restoring division, one bit per pixel,
// started by start; sizes below 128 give 0.
`default_nettype none

module crt_rcp (
	input  wire         clk,
	input  wire         ce,
	input  wire         start,
	input  wire  [10:0] wid,
	input  wire  [10:0] hgt,
	output logic [13:0] rw,
	output logic [13:0] rh
);

	// Justification: (reg-a) divider state and results
	logic [4:0]  dc;
	logic [11:0] rem [2];
	logic [20:0] quo [2];
	logic [10:0] den [2];
	logic [11:0] trl [2];
	logic [12:0] dif [2];
	always_comb begin
		den[0] = wid;
		den[1] = hgt;
		for (int k = 0; k < 2; k++) begin
			trl[k] = dc == 5'd22 ? 12'd1 : {rem[k][10:0], 1'b0};
			dif[k] = {1'b0, trl[k]} - {2'b00, den[k]};
		end
	end
	always_ff @(posedge clk) if (ce) begin
		if (start) dc <= 5'd22;
		else if (dc != 5'd0) dc <= dc - 5'd1;
		for (int k = 0; k < 2; k++)
			if (dc >= 5'd2) begin
				rem[k] <= dif[k][12] ? trl[k] : dif[k][11:0];
				quo[k] <= {quo[k][19:0], !dif[k][12]};
			end
		if (dc == 5'd1) begin
			rw <= den[0][10:7] == 4'd0 ? 14'd0 : quo[0][13:0];
			rh <= den[1][10:7] == 4'd0 ? 14'd0 : quo[1][13:0];
		end
	end

endmodule
