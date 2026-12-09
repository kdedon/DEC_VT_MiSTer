// vuart against the SCN2681: channel B's TXD into vuart, vuart's line into
// channel B's RXD.  Bytes each way at 9600 8N1 and 7E1, checked as read
// from RHRB and as delivered on tx_data.  The same against the SCN2641.
`default_nettype none
`timescale 1ps/1ps
module tb_vuart;
	logic clk = 1'b0;
	always #5769 clk = ~clk;
	logic rst = 1'b1;
	logic [23:0] nco = 24'd0;
	wire [24:0] sum = {1'b0, nco} + 25'd713627;
	always_ff @(posedge clk) nco <= sum[23:0];
	wire x1 = sum[24];
	logic [3:0] addr = 4'd0;
	logic rd = 1'b0, wr = 1'b0;
	logic [7:0] wdata = 8'd0, rdata;
	logic txd_a, txd_b, intr_n, line_rx;
	logic [7:0] op;
	logic [6:0] fmt_b;
	scn2681 duart (.clk, .rst, .x1_ce(x1), .addr, .rd, .wr, .wdata, .rdata, .rxd_a(1'b1), .rxd_b(line_rx),
	               .txd_a, .txd_b, .ip(7'h7F), .op, .intr_n, .fmt_a(), .fmt_b);

	logic       rx_valid = 1'b0, rx_ready, tx_valid;
	logic [7:0] rx_data = 8'h00, tx_data, tx_brk;
	vuart dut (.clk, .rst_n(!rst), .on(1'b1), .fmt(fmt_b), .line_tx(txd_b), .tx_valid, .tx_data, .tx_brk,
	           .rx_valid, .rx_data, .rx_ready, .rx_brk(1'b0), .line_rx);

	logic [1:0] a2 = 2'd0;
	logic       rd2 = 1'b0, wr2 = 1'b0;
	logic [7:0] rdata2, tx2_data;
	logic [6:0] fmt2;
	logic       txd2, line_rx2, rx2_ready, tx2_valid;
	logic       rx2_valid = 1'b0;
	logic [7:0] rx2_data = 8'h00;
	scn2641 acia (.clk, .rst, .x1_ce(x1), .addr(a2), .rd(rd2), .wr(wr2), .wdata, .rdata(rdata2),
	              .rxd(line_rx2), .txd(txd2), .dtr_n(), .rts_n(), .intr(), .fmt(fmt2));
	vuart dut2 (.clk, .rst_n(!rst), .on(1'b1), .fmt(fmt2), .line_tx(txd2), .tx_valid(tx2_valid), .tx_data(tx2_data),
	            .tx_brk(), .rx_valid(rx2_valid), .rx_data(rx2_data), .rx_ready(rx2_ready), .rx_brk(1'b0), .line_rx(line_rx2));

	int fails = 0;
	task automatic w(input logic [3:0] a, input logic [7:0] d);
		@(negedge clk); addr = a; wdata = d; wr = 1'b1;
		@(negedge clk); wr = 1'b0;
	endtask
	task automatic r(input logic [3:0] a, output logic [7:0] d);
		@(negedge clk); addr = a; rd = 1'b1;
		#1; d = rdata;
		@(negedge clk); rd = 1'b0;
	endtask
	task automatic chk(input string what, input logic [7:0] got, input logic [7:0] exp);
		if (got !== exp) begin $display("FAIL %s: %02X expected %02X", what, got, exp); fails++; end
		else $display("ok   %s: %02X", what, got);
	endtask

	// byte -> vuart -> line -> RHRB
	task automatic to_terminal(input logic [7:0] b, input logic [7:0] mask);
		logic [7:0] v;
		@(negedge clk);
		while (!rx_ready) @(negedge clk);
		rx_data = b; rx_valid = 1'b1;
		@(negedge clk); rx_valid = 1'b0;
		for (int i = 0; i < 200000; i++) begin
			r(4'h9, v);
			if (v[0]) break;
		end
		chk($sformatf("SRB RxRDY, no error after %02X", b), v & 8'hF1, 8'h01);
		r(4'hB, v);
		chk("RHRB", v & mask, b & mask);
	endtask

	// THRB -> line -> vuart -> tx_data
	logic [7:0] got_q [$];
	always_ff @(posedge clk) if (tx_valid) got_q.push_back(tx_data);
	task automatic from_terminal(input logic [7:0] b, input logic [7:0] mask);
		w(4'hB, b);
		for (int i = 0; i < 3000000 && got_q.size() == 0; i++) @(posedge clk);
		chk("tx_data", got_q.size() > 0 ? got_q.pop_front() : 8'hXX, b & mask);
	endtask

	task automatic w2(input logic [1:0] a, input logic [7:0] d);
		@(negedge clk); a2 = a; wdata = d; wr2 = 1'b1;
		@(negedge clk); wr2 = 1'b0;
	endtask
	task automatic r2(input logic [1:0] a, output logic [7:0] d);
		@(negedge clk); a2 = a; rd2 = 1'b1;
		#1; d = rdata2;
		@(negedge clk); rd2 = 1'b0;
	endtask
	task automatic to_acia(input logic [7:0] b, input logic [7:0] mask);
		logic [7:0] v;
		@(negedge clk);
		while (!rx2_ready) @(negedge clk);
		rx2_data = b; rx2_valid = 1'b1;
		@(negedge clk); rx2_valid = 1'b0;
		for (int i = 0; i < 200000; i++) begin
			r2(2'd1, v);
			if (v[1]) break;
		end
		chk($sformatf("2641 SR RxRDY, no error after %02X", b), v & 8'h3A, 8'h02);
		r2(2'd0, v);
		chk("2641 RHR", v & mask, b & mask);
	endtask
	logic [7:0] got2_q [$];
	always_ff @(posedge clk) if (tx2_valid) got2_q.push_back(tx2_data);
	task automatic from_acia(input logic [7:0] b, input logic [7:0] mask);
		w2(2'd0, b);
		for (int i = 0; i < 3000000 && got2_q.size() == 0; i++) @(posedge clk);
		chk("2641 tx_data", got2_q.size() > 0 ? got2_q.pop_front() : 8'hXX, b & mask);
	endtask

	localparam logic [7:0] BYTES [6] = '{8'h11, 8'h61, 8'h55, 8'hA5, 8'h00, 8'hFF};
	initial begin
		repeat (5) @(posedge clk);
		rst = 1'b0;
		// channel B 8N1 at 9600, normal mode
		w(4'hA, 8'h10); w(4'h8, 8'h13); w(4'h8, 8'h07);
		w(4'h4, 8'h80); w(4'h9, 8'hBB); w(4'hA, 8'h05);
		foreach (BYTES[i]) to_terminal(BYTES[i], 8'hFF);
		foreach (BYTES[i]) from_terminal(BYTES[i], 8'hFF);
		// 7 bits, even parity
		w(4'hA, 8'h10); w(4'h8, 8'h02); w(4'h8, 8'h07);
		foreach (BYTES[i]) to_terminal(BYTES[i], 8'h7F);
		foreach (BYTES[i]) from_terminal(BYTES[i], 8'h7F);
		// 2641 as the VT340 printer port: 8N1 at 9600 (MR1 4E, MR2 7E), then 7E1
		w2(2'd3, 8'h37); w2(2'd2, 8'h4E); w2(2'd2, 8'h7E);
		foreach (BYTES[i]) to_acia(BYTES[i], 8'hFF);
		foreach (BYTES[i]) from_acia(BYTES[i], 8'hFF);
		// THR held while TxEN is off; clearing TxEN mid-character lets it finish
		w2(2'd3, 8'h36); w2(2'd0, 8'h5A);
		repeat (300000) @(posedge clk);
		chk("2641 nothing sent with TxEN off", 8'(got2_q.size()), 8'd0);
		w2(2'd3, 8'h37);
		for (int i = 0; i < 3000000 && got2_q.size() == 0; i++) @(posedge clk);
		chk("2641 held byte after TxEN", got2_q.size() > 0 ? got2_q.pop_front() : 8'hXX, 8'h5A);
		w2(2'd0, 8'hC3);
		repeat (40000) @(posedge clk);
		w2(2'd3, 8'h36);
		for (int i = 0; i < 3000000 && got2_q.size() == 0; i++) @(posedge clk);
		chk("2641 byte finished after TxEN off", got2_q.size() > 0 ? got2_q.pop_front() : 8'hXX, 8'hC3);
		w2(2'd3, 8'h37); w2(2'd2, 8'h7A); w2(2'd2, 8'h7E);
		foreach (BYTES[i]) to_acia(BYTES[i], 8'h7F);
		foreach (BYTES[i]) from_acia(BYTES[i], 8'h7F);
		$display("%s (%0d failures)", fails == 0 ? "PASS" : "FAIL", fails);
		$finish;
	end
endmodule
