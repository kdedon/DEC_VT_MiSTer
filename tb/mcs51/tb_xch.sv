// XCH A,P1 with P1 pins held low on the low nibble: the pins (0Fh & latch)
// without XCH_PORT_LATCH, the latch (FFh) with it; P1 = old A after both.
`default_nettype none
`timescale 1ns/1ps

module tb_xch;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	logic [2:0] div = 3'd0;
	wire osc_ce = div == 3'd5;
	always_ff @(posedge clk) div <= (div == 3'd5) ? 3'd0 : div + 3'd1;

	// MOV P1,#FFh; MOV A,#5Ah; XCH A,P1; SJMP $
	logic [7:0] code [16];
	initial begin
		code[0] = 8'h75; code[1] = 8'h90; code[2] = 8'hFF;
		code[3] = 8'h74; code[4] = 8'h5A;
		code[5] = 8'hC5; code[6] = 8'h90;
		code[7] = 8'h80; code[8] = 8'hFE;
	end

	logic [7:0] acc [2], p1 [2];
	for (genvar i = 0; i < 2; i++) begin : g
		logic [15:0] ca;
		logic creq, cack;
		logic [7:0] cd, p1_o;
		always_ff @(posedge clk) begin
			cack <= creq && !cack;
			cd <= code[ca[3:0]];
		end
		mcs51 #(.XCH_PORT_LATCH(i == 1)) u_cpu (
			.clk, .ce(1'b1), .rst_n, .osc_ce,
			.code_addr(ca), .code_req(creq), .code_ack(cack), .code_data(cd),
			.xaddr(), .xdout(), .xwr(), .xrd(), .xack(1'b0), .xdin(8'h00),
			.p0_i(8'hFF), .p1_i(8'h0F), .p2_i(8'hFF), .p3_i(8'hFF),
			.p0_o(), .p1_o, .p2_o(), .p3_o(), .p1_wr(), .rd_n(), .wr_n(),
			.dbg_fetch(), .dbg_pc(), .dbg_int(), .dbg_iram_hi(), .dbg_hold()
		);
		assign acc[i] = u_cpu.acc;
		assign p1[i] = p1_o;
	end

	initial begin
		repeat (10) @(posedge clk);
		rst_n = 1'b1;
		repeat (2000) @(posedge clk);
		if (acc[0] == 8'h0F && acc[1] == 8'hFF && p1[0] == 8'h5A && p1[1] == 8'h5A)
			$display("xch: PASS");
		else
			$fatal(1, "xch: FAIL A %02X/%02X P1 %02X/%02X", acc[0], acc[1], p1[0], p1[1]);
		$finish;
	end
endmodule
