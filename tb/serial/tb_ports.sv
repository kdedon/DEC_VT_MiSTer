// SPDX-License-Identifier: MIT
// vt_ports as the emu wires it for the VT420: three ports, Comm1 and Comm2
// on the network, Comm3 off, two ports announced.  The vt-netd model
// (tb/core/vtpeer.cpp) sends one text to port 0 and another to port 1;
// each terminal RXD line is decoded at the line's own 16x enable and must
// carry exactly its port's text, Comm3 nothing.
`default_nettype none

module tb_ports;
	logic clk = 1'b0;
	always #5 clk = !clk;
	logic rst_n = 1'b0;
	initial begin repeat (4) @(posedge clk); rst_n <= 1'b1; end

	localparam string TXT0 = "comm1-text";
	localparam string TXT1 = "COMM2-TEXT";

	// 16x enables, a different rate per port; 8 bits, no parity
	int div [3] = '{40, 56, 72};
	int dc [3] = '{0, 0, 0};
	logic [2:0] x16 = '0;
	always_ff @(posedge clk)
		for (int p = 0; p < 3; p++) begin
			x16[p] <= dc[p] == 0;
			dc[p] <= (dc[p] == 0) ? div[p] - 1 : dc[p] - 1;
		end
	wire [20:0] fmt = {x16[2], x16[2], 5'b10011, x16[1], x16[1], 5'b10011, x16[0], x16[0], 5'b10011};

	logic [2:0]  t_rxd, t_cts_n, t_dsr_n, t_dcd_n, t_ri_n;
	logic        u_txd, u_rts_n, u_dtr_n, net_link;
	logic [6:0]  user_out;
	logic        ddr_busy = 1'b1, ddr_rd, ddr_we, ddr_dready = 1'b0;
	logic [7:0]  ddr_bc, ddr_be;
	logic [28:0] ddr_addr;
	logic [63:0] ddr_din, ddr_dout = 64'd0;
	vt_ports #(.NP(3)) dut (
		.clk, .rst_n, .hold(1'b0), .mode({3'd4, 3'd2, 3'd2}),
		.t_txd(3'b111), .t_rts_n(3'b110), .t_dtr_n(3'b000), .t_fmt(fmt),
		.t_rxd, .t_cts_n, .t_dsr_n, .t_dcd_n, .t_ri_n,
		.u_rxd(1'b1), .u_cts_n(1'b0), .u_dsr_n(1'b0), .u_txd, .u_rts_n, .u_dtr_n,
		.user_in(7'h7F), .user_out,
		.model_name(64'h0000_0030_3234_5456), .nports(3'd2), .net_raw(1'b0), .geom('0), .noscr('0), .sgeom('0), .net_link,
		.ddr_busy, .ddr_burstcnt(ddr_bc), .ddr_addr, .ddr_dout, .ddr_dout_ready(ddr_dready),
		.ddr_rd, .ddr_din, .ddr_be, .ddr_we
	);

	// DDR3 window with random BUSY and read latency; vt-netd polls every 1 ms
	import "DPI-C" function void    vp_init(input string text, input longint at_ms, input longint brk_ms, input string geom,
	                                         input string file, input int modes);
	import "DPI-C" function void    vp_rx1(input string text, input longint at_ms);
	import "DPI-C" function longint vp_rd(input int idx);
	import "DPI-C" function void    vp_wr(input int idx, input longint d, input byte be, input longint ns);
	import "DPI-C" function void    vp_poll(input longint ns);
	import "DPI-C" function void    vp_final();
	import "DPI-C" function int     vp_errors();
	initial begin
		vp_init(TXT0, 40, -1, "", "", 32'h11);
		vp_rx1(TXT1, 45);
	end
	int     wbeats = 0, rn = 0, ra = 0, rat = 0;
	logic [28:0] wa;
	longint cyc = 0;
	function automatic int idx(input logic [28:0] a);
		if (a < 29'h060A_0000 || a >= 29'h060A_2000) $fatal(1, "DDR access outside the serial-bridge window: %h", a);
		return int'(a - 29'h060A_0000);
	endfunction
	always @(posedge clk) begin
		cyc <= cyc + 1;
		ddr_dready <= 1'b0;
		if (ddr_we && !ddr_busy) begin
			if (wbeats == 0) begin wbeats = int'(ddr_bc); wa = ddr_addr; end
			vp_wr(idx(wa), ddr_din, ddr_be, cyc * 10);
			wa = wa + 29'd1;
			wbeats = wbeats - 1;
		end
		if (ddr_rd && !ddr_busy) begin
			ra <= idx(ddr_addr); rn <= int'(ddr_bc); rat <= 4 + int'($urandom_range(0, 40));
		end else if (rn != 0) begin
			if (rat != 0) rat <= rat - 1;
			else if ($urandom_range(0, 3) != 0) begin
				ddr_dready <= 1'b1; ddr_dout <= vp_rd(ra); ra <= ra + 1; rn <= rn - 1;
			end
		end
		ddr_busy <= $urandom_range(0, 3) == 0;
		if (cyc % 100000 == 0) vp_poll(cyc * 10);
	end

	// RXD decoders: start bit, 8 data bits at the bit centres
	string got [3] = '{"", "", ""};
	int    tk [3] = '{0, 0, 0};
	int    nb [3] = '{0, 0, 0};
	logic [7:0] sh [3];
	always_ff @(posedge clk) if (rst_n)
		for (int p = 0; p < 3; p++) if (x16[p]) begin
			if (nb[p] == 0) begin
				if (!t_rxd[p]) begin tk[p] <= tk[p] + 1; if (tk[p] == 7) begin nb[p] <= 1; tk[p] <= 0; end end
				else tk[p] <= 0;
			end else begin
				tk[p] <= tk[p] + 1;
				if (tk[p] == 15) begin
					tk[p] <= 0;
					if (nb[p] <= 8) begin sh[p] <= {t_rxd[p], sh[p][7:1]}; nb[p] <= nb[p] + 1; end
					else begin
						if (!t_rxd[p]) $display("port %0d: framing error", p);
						got[p] = {got[p], string'(sh[p])};
						nb[p] <= 0;
					end
				end
			end
		end

	initial begin
		bit ok;
		#(70_000_000);
		vp_final();
		for (int p = 0; p < 3; p++) $display("port %0d RXD: \"%s\"", p, got[p]);
		ok = net_link && got[0] == TXT0 && got[1] == TXT1 && got[2] == "" && vp_errors() == 0;
		if (ok) $display("PASS"); else $display("FAIL");
		$finish;
	end
endmodule
