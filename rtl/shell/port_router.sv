// Terminal serial ports to the outside world.  Per port a mode:
//   0 MiSTer UART  data and RTS/CTS, DTR/DSR on the emu UART pins; DCD from
//                  the UART's DSR (the HPS side has one line for both), no RI
//   1 USER port    see the pin map below
//   2 Network      the vt_net ring (vuart line, modem bits from Main; CTS
//                  also drops while the local TX FIFO is nearly full)
//   3 Loopback     as DEC's H325 connector: TXD->RXD, RTS->CTS+DCD,
//                  DTR->DSR+RI
//   4 Off          RXD at mark, every input negated
// The MiSTer UART goes to the lowest port that selects it; a later one is
// off.  USER port: with one port on it, a full port; with two, the first
// gets pins 0-3 and 6, the second pins 4-5; a third is off.
//   pin  full port      two ports
//   0    RXD in         A RXD in
//   1    TXD out        A TXD out
//   2    RTS out        A RTS out
//   3    CTS in         A CTS in
//   4    DTR out        B TXD out
//   5    DSR in         B RXD in
//   6    DCD in         A DCD in
// Directions are those of the IO board nets, so one adapter serves both.
// Inputs a port has no pin for read asserted.  Modem lines are active low
// on every side (RS-232 through an inverting transceiver).  Everything is
// combinational except the loopback TXD, registered because a UART in
// echo mode passes RXD to TXD; the UART and USER inputs arrive
// synchronised and the modes are quasi-static OSD bits.
`default_nettype none

module port_router #(
	parameter int NP = 4
) (
	input  logic            clk,
	input  logic [3*NP-1:0] mode,

	input  logic [NP-1:0]   t_txd,
	input  logic [NP-1:0]   t_rts_n,
	input  logic [NP-1:0]   t_dtr_n,
	output logic [NP-1:0]   t_rxd,
	output logic [NP-1:0]   t_cts_n,
	output logic [NP-1:0]   t_dsr_n,
	output logic [NP-1:0]   t_dcd_n,
	output logic [NP-1:0]   t_ri_n,

	input  logic            u_rxd,
	input  logic            u_cts_n,
	input  logic            u_dsr_n,
	output logic            u_txd,
	output logic            u_rts_n,
	output logic            u_dtr_n,

	input  logic [6:0]      user_in,
	output logic [6:0]      user_out,

	output logic [NP-1:0]   n_on,
	input  logic [NP-1:0]   n_rxd,
	input  logic [NP-1:0]   n_cts,
	input  logic [NP-1:0]   n_dsr,
	input  logic [NP-1:0]   n_dcd
);
	localparam logic [2:0] MUart = 3'd0, MUser = 3'd1, MNet = 3'd2, MLoop = 3'd3;

	// Justification: loopback TXD, breaks the echo-mode loop.
	logic [NP-1:0] txd_q;
	always_ff @(posedge clk) txd_q <= t_txd;

	logic [NP-1:0] is_uart, is_user;
	logic [1:0]    n_user;
	always_comb begin
		logic got_uart;
		got_uart = 1'b0;
		n_user = 2'd0;
		for (int p = 0; p < NP; p++) begin
			is_uart[p] = mode[3*p +: 3] == MUart && !got_uart;
			if (is_uart[p]) got_uart = 1'b1;
			is_user[p] = mode[3*p +: 3] == MUser && n_user != 2'd2;
			if (mode[3*p +: 3] == MUser && n_user != 2'd3) n_user = n_user + 2'd1;
			n_on[p] = mode[3*p +: 3] == MNet;
		end
	end
	wire user_full = n_user == 2'd1;
	logic unused;
	assign unused = ^{user_in[4], user_in[2:1]};   // output pins

	always_comb begin
		logic first;
		first = 1'b1;
		u_txd = 1'b1; u_rts_n = 1'b1; u_dtr_n = 1'b1;
		user_out = 7'h7F;
		for (int p = 0; p < NP; p++) begin
			t_rxd[p] = 1'b1; t_cts_n[p] = 1'b1; t_dsr_n[p] = 1'b1; t_dcd_n[p] = 1'b1; t_ri_n[p] = 1'b1;
			if (is_uart[p]) begin
				t_rxd[p] = u_rxd; t_cts_n[p] = u_cts_n; t_dsr_n[p] = u_dsr_n; t_dcd_n[p] = u_dsr_n;
				u_txd = t_txd[p]; u_rts_n = t_rts_n[p]; u_dtr_n = t_dtr_n[p];
			end else if (is_user[p] && first) begin
				first = 1'b0;
				t_rxd[p] = user_in[0]; t_cts_n[p] = user_in[3]; t_dcd_n[p] = user_in[6];
				t_dsr_n[p] = user_full ? user_in[5] : 1'b0;
				user_out[1] = t_txd[p]; user_out[2] = t_rts_n[p];
				if (user_full) user_out[4] = t_dtr_n[p];
			end else if (is_user[p]) begin
				t_rxd[p] = user_in[5]; t_cts_n[p] = 1'b0; t_dsr_n[p] = 1'b0; t_dcd_n[p] = 1'b0;
				user_out[4] = t_txd[p];
			end else if (n_on[p]) begin
				t_rxd[p] = n_rxd[p]; t_cts_n[p] = !n_cts[p]; t_dsr_n[p] = !n_dsr[p]; t_dcd_n[p] = !n_dcd[p];
			end else if (mode[3*p +: 3] == MLoop) begin
				t_rxd[p] = txd_q[p];
				t_cts_n[p] = t_rts_n[p]; t_dcd_n[p] = t_rts_n[p];
				t_dsr_n[p] = t_dtr_n[p]; t_ri_n[p] = t_dtr_n[p];
			end
		end
	end
endmodule
