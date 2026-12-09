// Serial ports of the active terminal: the router, one virtual line per
// port and the serial-bridge ring engine on DDRAM (rtl/shell/serial).
// Network ports are dial-out (Hayes) or raw (pty) per net_raw; the line
// format goes to the descriptor for display (rate unknown: the DUART's own
// clock enables set it).
`default_nettype none

module vt_ports #(
	parameter int NP = 4,
	parameter int PASS_CLKS = 21667,
	parameter int BRK_CLKS = 21666667
) (
	input  logic             clk,
	input  logic             rst_n,         // power-up
	input  logic             hold,          // terminal in reset
	input  logic [3*NP-1:0]  mode,          // port_router modes

	input  logic [NP-1:0]    t_txd,
	input  logic [NP-1:0]    t_rts_n,
	input  logic [NP-1:0]    t_dtr_n,
	input  logic [7*NP-1:0]  t_fmt,         // vuart line formats
	output logic [NP-1:0]    t_rxd,
	output logic [NP-1:0]    t_cts_n,
	output logic [NP-1:0]    t_dsr_n,
	output logic [NP-1:0]    t_dcd_n,
	output logic [NP-1:0]    t_ri_n,

	input  logic             u_rxd,
	input  logic             u_cts_n,
	input  logic             u_dsr_n,
	output logic             u_txd,
	output logic             u_rts_n,
	output logic             u_dtr_n,
	input  logic [6:0]       user_in,
	output logic [6:0]       user_out,

	input  logic [63:0]      model_name,
	input  logic [2:0]       nports,
	input  logic             net_raw,       // network ports: 0 dial-out, 1 raw
	input  logic [32*NP-1:0] geom,        // {rows, columns} per port, 0 = unknown
	input  logic [NP-1:0]    noscr,       // port without a session
	input  logic [128*NP-1:0] sgeom,      // TD/SMP sessions by wire ID, 4 x 32 bits per port
	output logic             net_link,      // vt-netd answers this epoch

	input  logic             ddr_busy,
	output logic [7:0]       ddr_burstcnt,
	output logic [28:0]      ddr_addr,
	input  logic [63:0]      ddr_dout,
	input  logic             ddr_dout_ready,
	output logic             ddr_rd,
	output logic [63:0]      ddr_din,
	output logic [7:0]       ddr_be,
	output logic             ddr_we
);
	logic [NP-1:0]   n_on, n_rxd, n_cts, n_dsr, n_dcd, room;
	logic [NP-1:0]   tx_valid, rx_valid, rx_ready, rx_brk;
	logic [8*NP-1:0] tx_data, rx_data, brk;

	port_router #(.NP(NP)) u_router (
		.clk, .mode, .t_txd, .t_rts_n, .t_dtr_n, .t_rxd, .t_cts_n, .t_dsr_n, .t_dcd_n, .t_ri_n,
		.u_rxd, .u_cts_n, .u_dsr_n, .u_txd, .u_rts_n, .u_dtr_n, .user_in, .user_out,
		.n_on, .n_rxd, .n_cts(n_cts & room), .n_dsr, .n_dcd
	);

	wire line_rst_n = rst_n && !hold;
	genvar p;
	generate
	for (p = 0; p < NP; p++) begin : g_line
		vuart #(.BRK_CLKS(BRK_CLKS)) u_line (
			.clk, .rst_n(line_rst_n), .on(n_on[p]), .fmt(t_fmt[7*p +: 7]),
			.line_tx(t_txd[p]), .tx_valid(tx_valid[p]), .tx_data(tx_data[8*p +: 8]), .tx_brk(brk[8*p +: 8]),
			.rx_valid(rx_valid[p]), .rx_data(rx_data[8*p +: 8]), .rx_ready(rx_ready[p]), .rx_brk(rx_brk[p]),
			.line_rx(n_rxd[p])
		);
	end
	endgenerate

	// line format for +7: data bits, parity (MR1[4:3]: 00 with, 01 force, 10 none, 11 multidrop)
	logic [8*NP-1:0]  framing;
	logic [4*NP-1:0]  nmode;
	logic [NP-1:0]    tx_brk, n_ri, n_ready;
	logic [64*NP-1:0] label;
	logic [8*NP-1:0]  n_state;
	logic [16*NP-1:0] n_listen;
	logic [7:0]       n_epoch;
	logic [7:0]       brk_q [NP];
	always_comb
		for (int i = 0; i < NP; i++) begin
			framing[8*i +: 8] = {2'd1, (t_fmt[7*i+3 +: 2] == 2'b10) ? 2'd0 : (t_fmt[7*i+3 +: 2] != 2'b00) ? 2'd3 :
				t_fmt[7*i+2] ? 2'd1 : 2'd2, 4'd5 + {2'b00, t_fmt[7*i +: 2]}};
			nmode[4*i +: 4] = n_on[i] ? (net_raw ? 4'd3 : 4'd1) : 4'd0;
			tx_brk[i] = brk[8*i +: 8] != brk_q[i];
			label[64*i +: 64] = {24'd0, 8'h31 + 8'(i), 32'h6D6D_6F63};   // "comm1".. "comm<NP>"
		end
	// Justification: (reg-a) last break count, one pulse per step
	always_ff @(posedge clk) for (int i = 0; i < NP; i++) brk_q[i] <= brk[8*i +: 8];

	mstr_serial_ring #(.N(NP), .SZ(2), .PASS_CLKS(PASS_CLKS), .TAG(32'h5643_4544)) u_net (
		.clk, .rst_n, .hold, .present(net_link), .epoch(n_epoch), .model(model_name), .nports({2'b00, nports}),
		.dtr(~t_dtr_n), .rts(~t_rts_n), .tx_brk, .mode(nmode), .rate({NP{32'd0}}), .framing, .geom, .noscr, .sgeom,
		.label,
		.tx_valid, .tx_data, .tx_ready(n_ready), .tx_space(room), .rx_valid, .rx_data, .rx_ready, .rx_brk,
		.dcd(n_dcd), .ri(n_ri), .cts(n_cts), .dsr(n_dsr), .state(n_state), .listen_port(n_listen),
		.ddr_busy, .ddr_burstcnt, .ddr_addr, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_din, .ddr_be, .ddr_we
	);
	// vuart strobes bytes and cannot wait: CTS comes from tx_space
	logic unused;
	assign unused = ^{n_ri, n_ready, n_state, n_listen, n_epoch};
endmodule
