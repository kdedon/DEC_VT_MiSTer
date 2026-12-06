// vt5xx_geom: DRAM writes to the VT520 session and port blocks in,
// {rows, columns} per comm port and per TD/SMP wire ID out.
`default_nettype none
`timescale 1ns/1ps

module tb_vt5xx_geom;
	localparam int STABLE = 40;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0, en = 1'b1, we = 1'b0;
	logic [19:0] wa = 20'd0;
	logic [7:0] wd = 8'd0;
	logic [95:0] geom;
	logic [2:0] noscr;
	logic [383:0] sgeom;
	int errors = 0;

	vt5xx_geom #(.STABLE_CLKS(STABLE)) dut (.clk, .rst_n, .en, .we, .wa, .wd, .geom, .noscr, .sgeom);

	task automatic idle(input int n);
		repeat (n) @(negedge clk);
	endtask
	task automatic w(input logic [4:0] pg, input logic [14:0] a, input logic [7:0] d);
		@(negedge clk); wa = {pg, a}; wd = d; we = 1'b1;
		@(negedge clk); we = 1'b0;
	endtask
	function automatic logic [14:0] blk(input int s);   // session 1-4
		return 15'(16'h1800 * s);
	endfunction
	// session s: port, lines code, columns
	task automatic ses(input int s, input logic [7:0] port, input logic [7:0] lc, input logic [7:0] cols);
		w(5'd4, blk(s) + 15'h000B, port);
		w(5'd4, blk(s) + 15'h0002, lc);
		w(5'd4, blk(s) + 15'h08D9, cols);
	endtask
	task automatic wire_id(input int p, input int s, input logic [7:0] v);   // port 1-3, session 1-4
		w(5'd4, blk(p) + 15'h1400 + 15'h00BB + 15'(3 * (s - 1)), v);
	endtask
	function automatic logic [31:0] sz(input int c, input int r);
		return {16'(r), 16'(c)};
	endfunction
	task automatic expect_p(input logic [31:0] p1, input logic [31:0] p2, input logic [31:0] p3,
	                        input logic [2:0] ns, input string what);
		if (geom !== {p3, p2, p1} || noscr !== ns) begin
			errors++;
			$display("FAIL %s: %0dx%0d %0dx%0d %0dx%0d none %b", what, geom[15:0], geom[31:16],
			         geom[47:32], geom[63:48], geom[79:64], geom[95:80], noscr);
		end else $display("ok   %s", what);
	endtask
	task automatic expect_s(input int p, input logic [127:0] v, input string what);
		if (sgeom[128*(p-1) +: 128] !== v) begin
			errors++;
			$display("FAIL %s: %h", what, sgeom[128*(p-1) +: 128]);
		end else $display("ok   %s", what);
	endtask

	initial begin
		idle(3); rst_n = 1'b1; idle(STABLE + 5);
		expect_p(0, 0, 0, 3'b111, "reset: no sessions");
		// factory Port Select: S1 comm1, S2 comm2, S3/S4 off
		ses(1, 8'h11, 8'h80, 8'h50); ses(2, 8'h12, 8'h80, 8'h50); ses(3, 8'h10, 8'h80, 8'h50); ses(4, 8'h10, 8'h80, 8'h50);
		idle(STABLE + 5);
		expect_p(sz(80, 24), sz(80, 24), 0, 3'b100, "S1 comm1, S2 comm2, comm3 printer");
		w(5'd4, blk(2) + 15'h08D9, 8'h84); w(5'd4, blk(2) + 15'h0002, 8'h81);
		idle(STABLE + 5);
		expect_p(sz(80, 24), sz(132, 36), 0, 3'b100, "S2 132 columns, 36 lines");
		w(5'd4, blk(1) + 15'h0002, 8'h82); w(5'd4, blk(1) + 15'h0002, 8'h80);
		idle(STABLE + 5);
		expect_p(sz(80, 24), sz(132, 36), 0, 3'b100, "short change ignored");
		w(5'd5, blk(1) + 15'h0002, 8'h82); w(5'd4, 15'h0802, 8'h82);
		idle(STABLE + 5);
		expect_p(sz(80, 24), sz(132, 36), 0, 3'b100, "other pages and offsets ignored");
		// S3 on comm3 with 48 lines; S1 off: comm1 none
		ses(3, 8'h13, 8'h82, 8'h50); w(5'd4, blk(1) + 15'h000B, 8'h10);
		idle(STABLE + 5);
		expect_p(0, sz(132, 36), sz(80, 48), 3'b001, "S3 comm3 48 lines, comm1 off");
		// TD/SMP: S1-S4 on comm2; the port word is S1's; wire IDs C, A, D, B
		ses(1, 8'h12, 8'h80, 8'h84); ses(3, 8'h12, 8'h82, 8'h50); ses(4, 8'h12, 8'h81, 8'h50);
		wire_id(2, 1, 8'h43); wire_id(2, 2, 8'h41); wire_id(2, 3, 8'h44); wire_id(2, 4, 8'h42);
		idle(STABLE + 5);
		expect_p(0, sz(132, 24), 0, 3'b101, "four sessions on comm2: S1's size");
		expect_s(2, {sz(80, 48), sz(132, 24), sz(80, 36), sz(132, 36)}, "wire IDs A-D: S2, S4, S1, S3");
		expect_s(1, 128'd0, "comm1: no TD/SMP");
		wire_id(2, 2, 8'h20);
		idle(STABLE + 5);
		expect_s(2, {sz(80, 48), sz(132, 24), sz(80, 36), 32'd0}, "A closed");
		en = 1'b0; ses(1, 8'h11, 8'h80, 8'h50); en = 1'b1;
		idle(STABLE + 5);
		expect_p(0, sz(132, 24), 0, 3'b101, "disabled (VT510): writes ignored");
		@(negedge clk); rst_n = 1'b0; idle(2);
		expect_p(0, 0, 0, 3'b111, "reset");
		if (errors == 0) $display("PASS");
		else $display("FAILED %0d", errors);
		$finish;
	end
endmodule
