// 24C16 over I2C: host load, byte and page writes (page wrap), random,
// current and sequential reads across a page and a block, host readback.
`default_nettype none
`timescale 1ns/1ps
module tb_i2c;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	logic scl = 1'b1, sda = 1'b1, sda_oe, wrote;
	logic [10:0] h_addr = 11'd0;
	logic h_we = 1'b0;
	logic [7:0] h_wdata = 8'd0, h_rdata;
	logic [7:0] ref_mem [2048];
	int errs = 0;

	i2c_24c16 dut (.clk, .rst_n, .scl, .sda, .sda_oe, .wrote, .h_addr, .h_we, .h_wdata, .h_rdata);

	wire bus = sda && !sda_oe;
	localparam int Q = 10;          // clocks per quarter bit

	task automatic tick(int n); repeat (n) @(posedge clk); endtask
	task automatic start_c();
		sda = 1'b1; tick(Q); scl = 1'b1; tick(Q); sda = 1'b0; tick(Q); scl = 1'b0; tick(Q);
	endtask
	task automatic stop_c();
		sda = 1'b0; tick(Q); scl = 1'b1; tick(Q); sda = 1'b1; tick(2*Q);
	endtask
	task automatic bit_c(input logic b, output logic r);
		sda = b; tick(Q); scl = 1'b1; tick(Q); r = bus; tick(Q); scl = 1'b0; tick(Q);
	endtask
	task automatic wbyte(input logic [7:0] v);
		logic r;
		for (int i = 7; i >= 0; i--) bit_c(v[i], r);
		bit_c(1'b1, r);
		if (r) begin $display("FAIL no ack for %02h", v); errs++; end
	endtask
	task automatic rbyte(input logic ack, output logic [7:0] v);
		logic r;
		for (int i = 7; i >= 0; i--) begin bit_c(1'b1, r); v[i] = r; end
		bit_c(!ack, r);
	endtask
	task automatic wr(input logic [10:0] a, input logic [7:0] d[$]);
		start_c(); wbyte({4'hA, a[10:8], 1'b0}); wbyte(a[7:0]);
		foreach (d[i]) begin
			wbyte(d[i]);
			ref_mem[{a[10:4], a[3:0] + 4'(i)}] = d[i];
		end
		stop_c();
	endtask
	task automatic chk(input logic [10:0] a, input logic [7:0] v);
		if (v !== ref_mem[a]) begin $display("FAIL %03h: %02h != %02h", a, v, ref_mem[a]); errs++; end
	endtask
	// random read of n bytes from a, sequential
	task automatic rd(input logic [10:0] a, input int n);
		logic [7:0] v;
		start_c(); wbyte({4'hA, a[10:8], 1'b0}); wbyte(a[7:0]);
		start_c(); wbyte({4'hA, a[10:8], 1'b1});
		for (int i = 0; i < n; i++) begin rbyte(i != n - 1, v); chk(a + 11'(i), v); end
		stop_c();
	endtask

	initial begin
		for (int i = 0; i < 2048; i++) ref_mem[i] = 8'((i * 37) ^ (i >> 3));
		tick(4); rst_n = 1'b1; tick(4);
		// host load
		for (int i = 0; i < 2048; i++) begin
			h_addr = 11'(i); h_wdata = ref_mem[i]; h_we = 1'b1; tick(1);
		end
		h_we = 1'b0; tick(2);
		rd(11'h000, 4);
		rd(11'h7F3, 3);
		rd(11'h0FB, 10);                // across a page and the block 0/1 boundary
		rd(11'h3FE, 20);
		rd(11'h7FE, 4);                 // wraps to 000
		wr(11'h123, '{8'h5A});
		wr(11'h2FC, '{8'h01, 8'h02, 8'h03, 8'h04, 8'h05, 8'h06});   // page wrap within 2F0
		wr(11'h540, '{8'hAA, 8'h55, 8'hC3, 8'h3C, 8'h00, 8'hFF, 8'h81, 8'h7E,
		              8'h11, 8'h22, 8'h33, 8'h44, 8'h55, 8'h66, 8'h77, 8'h88});
		rd(11'h122, 3);
		rd(11'h2F0, 16);
		rd(11'h53A, 24);
		begin   // current-address read continues after the last read
			logic [7:0] v;
			start_c(); wbyte(8'hA0 | 8'(3'h5 << 1) | 8'h01); rbyte(1'b0, v); stop_c();
			chk(11'h552, v);
		end
		// host readback
		for (int i = 0; i < 2048; i++) begin
			h_addr = 11'(i); tick(2);
			if (h_rdata !== ref_mem[i]) begin $display("FAIL host %03h", i); errs++; end
		end
		if (errs == 0) $display("PASS"); else $display("FAIL %0d", errs);
		$finish;
	end
endmodule
