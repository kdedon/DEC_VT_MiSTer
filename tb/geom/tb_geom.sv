// dc7166_geom behind dc7166_regs: register writes in, {rows, columns} per
// port out.  Each frame ends with the two F-nibble 7FF6 writes and starts
// with the two row-height writes, as the firmware does.
`default_nettype none
`timescale 1ns/1ps

module tb_geom;
	localparam int STABLE = 40;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0, wr = 1'b0;
	logic [3:0] addr = 4'd0;
	logic [7:0] wdata = 8'd0;
	logic [7:0] rdata, r3_live, r4_live;
	logic [7:0] d_r0, d_r1, d_r2, d_r3, d_r4, d_r6_s1, d_r6_s2, d_rc_s1, d_rc_s2;
	logic rom_bank, map_vram, swizzle, hz70;
	logic [63:0] geom;
	int errors = 0;

	dc7166_regs u_regs (
		.clk, .rst_n, .wr, .addr, .wdata, .rdata, .signature(4'd0),
		.rom_bank, .map_vram, .swizzle, .hz70, .r3_live, .r4_live,
		.d_r0, .d_r1, .d_r2, .d_r3, .d_r4, .d_r6_s1, .d_r6_s2, .d_rc_s1, .d_rc_s2
	);
	dc7166_geom #(.STABLE_CLKS(STABLE)) dut (
		.clk, .rst_n, .blank(d_r3[5]), .c132_1(d_r3[0]), .c132_2(d_r4[0]),
		.rh_1(d_r6_s1[3:0]), .rh_2(d_r6_s2[3:0]), .geom
	);

	task automatic w(input logic [3:0] a, input logic [7:0] d);
		@(negedge clk); addr = a; wdata = d; wr = 1'b1;
		@(negedge clk); wr = 1'b0;
	endtask
	task automatic idle(input int n);
		repeat (n) @(negedge clk);
	endtask
	// one frame: row heights, then the vertical-blank pair
	task automatic frame(input logic [7:0] h1, input logic [7:0] h2);
		w(4'h6, h1); w(4'h6, h2);
		idle(STABLE + 10);
		w(4'h6, (h2 == 8'hD0 ? 8'h0C : h2) | 8'hF0); w(4'h6, (h2 == 8'hD0 ? 8'h0C : h2) | 8'hF0);
		idle(5);
	endtask
	function automatic logic [31:0] sz(input int c, input int r);
		return {16'(r), 16'(c)};
	endfunction
	task automatic expect_g(input logic [31:0] p0, input logic [31:0] p1, input string what);
		if (geom !== {p1, p0}) begin
			errors++;
			$display("FAIL %s: port 0 %0dx%0d port 1 %0dx%0d", what,
			         geom[15:0], geom[31:16], geom[47:32], geom[63:48]);
		end else $display("ok   %s", what);
	endtask

	initial begin
		idle(3); rst_n = 1'b1; idle(STABLE * 2);
		expect_g(0, 0, "reset: picture off (7FF3 = FF)");
		frame(8'hD0, 8'hD0);
		expect_g(0, 0, "picture still off");
		w(4'h3, 8'h00); w(4'h4, 8'h00);
		frame(8'hD0, 8'hD0); frame(8'hD0, 8'hD0);
		expect_g(sz(80, 24), sz(80, 24), "80x24 both sessions");
		w(4'h3, 8'h01); frame(8'hD0, 8'hD0); frame(8'hD0, 8'hD0);
		expect_g(sz(132, 24), sz(80, 24), "session 1 132 columns");
		w(4'h4, 8'h01); w(4'h4, 8'h00);   // 2 clocks of 132 on session 2
		frame(8'hD0, 8'hD0);
		expect_g(sz(132, 24), sz(80, 24), "short change ignored");
		frame(8'h9A, 8'h78); frame(8'h9A, 8'h78);
		expect_g(sz(132, 36), sz(80, 48), "36 and 48 lines");
		w(4'h3, 8'h21); w(4'h4, 8'h01);   // picture off while reconfiguring
		frame(8'hD0, 8'hD0); frame(8'hD0, 8'hD0);
		expect_g(sz(132, 36), sz(80, 48), "held while picture off");
		w(4'h3, 8'h01); frame(8'hD0, 8'hD0); frame(8'hD0, 8'hD0);
		expect_g(sz(132, 24), sz(132, 24), "picture on again");
		frame(8'hD5, 8'hD0); frame(8'hD5, 8'hD0);
		expect_g({16'd0, 16'd132}, sz(132, 24), "unknown row height: rows 0");
		@(negedge clk); rst_n = 1'b0; idle(2);
		expect_g(0, 0, "reset");
		if (errors == 0) $display("PASS");
		else $display("FAILED %0d", errors);
		$finish;
	end
endmodule
