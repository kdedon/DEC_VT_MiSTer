// Two Avalon masters on the one DDRAM port, same clock.  The grant passes
// only between transactions: no write burst beats left, no read beats
// outstanding, and the owner not presenting a command.  It then goes to
// the other master if that one is asking, so neither can starve the
// other (each master leaves a gap between its commands).  The owner's
// signals are muxed straight through; the other master sees BUSY and no
// read data.  Read data belongs to the owner, because the grant never
// moves while beats are outstanding.  With master 1 idle the grant stays
// with master 0 and the port is a wire for it.
`default_nettype none

module ddr3_arb (
	input  wire         clk,
	input  wire         rst_n,

	input  wire         a_rd,
	input  wire         a_we,
	input  wire  [28:0] a_addr,
	input  wire  [7:0]  a_burstcnt,
	input  wire  [63:0] a_din,
	input  wire  [7:0]  a_be,
	output logic        a_busy,
	output logic        a_dout_ready,

	input  wire         b_rd,
	input  wire         b_we,
	input  wire  [28:0] b_addr,
	input  wire  [7:0]  b_burstcnt,
	input  wire  [63:0] b_din,
	input  wire  [7:0]  b_be,
	output logic        b_busy,
	output logic        b_dout_ready,

	input  wire         ddr_busy,
	input  wire         ddr_dout_ready,
	output logic        ddr_rd,
	output logic        ddr_we,
	output logic [28:0] ddr_addr,
	output logic [7:0]  ddr_burstcnt,
	output logic [63:0] ddr_din,
	output logic [7:0]  ddr_be
);

	// Justification: (reg-a) owner, write beats left in the burst, read beats
	// outstanding (a master may have up to 512 issued)
	logic       g;                       // 0: a, 1: b
	logic [7:0] wleft;
	logic [9:0] rleft;

	always_comb begin
		ddr_rd       = g ? b_rd       : a_rd;
		ddr_we       = g ? b_we       : a_we;
		ddr_addr     = g ? b_addr     : a_addr;
		ddr_burstcnt = g ? b_burstcnt : a_burstcnt;
		ddr_din      = g ? b_din      : a_din;
		ddr_be       = g ? b_be       : a_be;
		a_busy       = g | ddr_busy;
		b_busy       = ~g | ddr_busy;
		a_dout_ready = ~g & ddr_dout_ready;
		b_dout_ready = g & ddr_dout_ready;
	end

	wire wacc = ddr_we && !ddr_busy;
	wire racc = ddr_rd && !ddr_busy;
	wire idle = wleft == 8'd0 && rleft == 10'd0 && !ddr_rd && !ddr_we;
	wire other = g ? (a_rd || a_we) : (b_rd || b_we);

	always_ff @(posedge clk) begin
		if (!rst_n)                wleft <= 8'd0;
		else if (wacc)             wleft <= (wleft == 8'd0) ? ddr_burstcnt - 8'd1 : wleft - 8'd1;
	end

	always_ff @(posedge clk) begin
		if (!rst_n) rleft <= 10'd0;
		else        rleft <= rleft + (racc ? {2'b00, ddr_burstcnt} : 10'd0)
		                   - {9'd0, ddr_dout_ready && rleft != 10'd0};
	end

	always_ff @(posedge clk) begin
		if (!rst_n)              g <= 1'b0;
		else if (idle && other)  g <= ~g;
	end

endmodule
