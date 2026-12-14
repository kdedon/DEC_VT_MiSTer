// vt520_kbd unit bench: keys during BAT are dropped; a command answer, key
// strobes and a reset that meet in one clock all land in the queue, in
// order.  Ends with PASS or FAIL.
`timescale 1ns/1ps
`default_nettype none
module tb_kbd;
	logic clk = 0; always #5 clk = ~clk;
	logic rst_n = 0, wr = 0, frame = 0, key_stb = 0, key_make = 0;
	logic [1:0] a = 0; logic [7:0] wdata = 0, key_code = 0;
	wire [7:0] rdata; wire int_req; wire [2:0] leds;
	vt520_kbd #(.HALF_CLKS(4), .TX_CLKS(20), .BAT_CLKS(50)) dut (.*);
	int errs = 0;
	task automatic expect_q(input byte exp[$], input string what);
		byte got[$];
		for (logic [3:0] i = dut.qt; i != dut.qh; i++) got.push_back(dut.q[i]);
		if (got != exp) begin errs++; $display("FAIL %s: got %p want %p", what, got, exp); end
		else $display("ok   %s: %p", what, got);
	endtask
	task automatic cmd(input byte b);
		@(posedge clk); a <= 0; wdata <= b; wr <= 1; @(posedge clk); wr <= 0;
	endtask
	initial begin
		repeat (3) @(posedge clk); rst_n <= 1; @(posedge clk);
		// 0: a break during the power-up BAT (the OSD's Enter release) is dropped
		key_stb <= 1; key_make <= 0; key_code <= 8'h5A; @(posedge clk); key_stb <= 0;
		repeat (40) @(posedge clk);
		expect_q('{}, "key during BAT");
		repeat (20) @(posedge clk);
		expect_q('{8'hAA}, "AA after BAT");
		// 1: break strobe in the clock the F2 answer is queued
		cmd(8'hF2);
		do @(negedge clk); while (!(dut.tx_busy && dut.tcnt == 19));
		key_stb = 1; key_make = 0; key_code = 8'h1C;
		@(negedge clk); key_stb = 0; @(posedge clk);
		expect_q('{8'hAA, 8'hFA, 8'hAB, 8'h83, 8'hF0, 8'h1C}, "break with the F2 answer");
		// 2: make strobe right after a break strobe, then another right after
		key_stb <= 1; key_make <= 0; key_code <= 8'h23; @(posedge clk);
		key_make <= 1; key_code <= 8'h24; @(posedge clk);
		key_stb <= 0; @(posedge clk);
		expect_q('{8'hAA, 8'hFA, 8'hAB, 8'h83, 8'hF0, 8'h1C, 8'hF0, 8'h23, 8'h24}, "back-to-back keys");
		// 3: FF reset with a make key in the same clock: queue cleared, FA; the
		// key falls in the BAT; AA after it
		cmd(8'hFF);
		do @(negedge clk); while (!(dut.tx_busy && dut.tcnt == 19));
		key_stb = 1; key_make = 1; key_code = 8'h2B;
		@(negedge clk); key_stb = 0; @(posedge clk);
		expect_q('{8'hFA}, "reset with a key");
		repeat (50) @(posedge clk);
		expect_q('{8'hFA, 8'hAA}, "AA after reset BAT");
		if (errs == 0) $display("PASS"); else $display("FAIL");
		$finish;
	end
endmodule
