// CPU bench: runs a code image, writes the same trace lines as iss51.py.
//   +code=<hex>  +trace=<file>  +maxmc=<n>  +iram=<7|8 via parameter>
//   +t0sq=<n>    drive P3.4 (T0) as a square wave, n MCs per half period
//   +int0at=<n>  pull INT0 low from MC n for 3 MCs (edge test) or level
`default_nettype none
`timescale 1ns/1ps

module tb_mcs51;
	parameter int IRAM_AW = 8;
	parameter bit HAS_T2 = 1'b0;

	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	initial for (int i = 0; i < (1 << IRAM_AW); i++) u_cpu.iram[i] = 8'h00;

	logic [2:0] div = 3'd0;
	wire osc_ce = div == 3'd5;
	always_ff @(posedge clk) div <= (div == 3'd5) ? 3'd0 : div + 3'd1;

	logic [7:0] code [65536];
	logic [7:0] xram [65536];

	logic [15:0] code_addr, xaddr;
	logic code_req, code_ack, xwr, xrd, xack;
	logic [7:0] code_data, xdout, xdin;
	logic [7:0] p0_o, p1_o, p2_o, p3_o;
	logic [7:0] p3_i;
	logic dbg_fetch, dbg_int, dbg_iram_hi;
	logic [15:0] dbg_pc;

	always_ff @(posedge clk) begin
		code_ack <= code_req && !code_ack;
		code_data <= code[code_addr];
		xack <= (xrd || xwr) && !xack;
		xdin <= xram[xaddr];
		if (xwr && !xack) xram[xaddr] <= xdout;
	end

	mcs51 #(.IRAM_AW(IRAM_AW), .HAS_T2(HAS_T2)) u_cpu (
		.clk, .ce(1'b1), .rst_n, .osc_ce,
		.code_addr, .code_req, .code_ack, .code_data,
		.xaddr, .xdout, .xwr, .xrd, .xack, .xdin,
		.p0_i(8'hFF), .p1_i(8'hFF), .p2_i(8'hFF), .p3_i,
		.p0_o, .p1_o, .p2_o, .p3_o, .p1_wr(), .rd_n(), .wr_n(),
		.dbg_fetch, .dbg_pc, .dbg_int, .dbg_iram_hi, .dbg_hold()
	);

	int fd;
	longint nexec = 0;
	longint maxmc = 200000;
	int t0sq = 0;
	longint int0at = -1;
	int int0len = 3;
	logic [15:0] last_pc = 16'hFFFF;
	int same = 0;

	always_ff @(posedge clk) if (u_cpu.ev_exec) nexec <= nexec + 1;

	// pins change at the end of each MC to the value for the next MC
	longint mcn = 0;
	always_ff @(posedge clk) begin
		if (u_cpu.ev_mc) mcn <= mcn + 1;
	end
	always_comb begin
		p3_i = 8'hFF;
		if (t0sq > 0) p3_i[4] = ((mcn / t0sq) % 2) == 0;
		if (int0at >= 0 && mcn >= int0at && mcn < int0at + int0len) p3_i[2] = 1'b0;
	end

	// sequencer must be idle again before the next timer update
	always_ff @(posedge clk) begin
		if (u_cpu.ev_inc && !(u_cpu.st == 4'd2 || u_cpu.st == 4'd14))
			$fatal(1, "sequencer busy at S3 (state %0d)", u_cpu.st);
	end

	string codef, tracef;
	initial begin
		for (int i = 0; i < 65536; i++) begin code[i] = 8'hFF; xram[i] = 8'h00; end
		if (!$value$plusargs("code=%s", codef)) $fatal(1, "+code missing");
		if (!$value$plusargs("trace=%s", tracef)) tracef = "trace_rtl.txt";
		void'($value$plusargs("maxmc=%d", maxmc));
		void'($value$plusargs("t0sq=%d", t0sq));
		void'($value$plusargs("int0at=%d", int0at));
		void'($value$plusargs("int0len=%d", int0len));
		$readmemh(codef, code);
		fd = $fopen(tracef, "w");
		repeat (4) @(posedge clk);
		rst_n = 1'b1;
	end

	always @(posedge clk) begin
		if (rst_n && dbg_fetch) begin
			$fwrite(fd, "I %0d %04X %02X %02X %02X %02X %04X\n", nexec, dbg_pc,
			        u_cpu.acc, u_cpu.b, {u_cpu.psw[7:1], u_cpu.parity}, u_cpu.sp, {u_cpu.dph, u_cpu.dpl});
			if (dbg_pc == last_pc && code[dbg_pc] == 8'h80 && code[dbg_pc + 16'd1] == 8'hFE && !u_cpu.ie[7]) same = same + 1;
			last_pc <= dbg_pc;
			if (same >= 1 || nexec >= maxmc) begin
				$fwrite(fd, "R ");
				for (int i = 0; i < 256; i++) $fwrite(fd, "%02X", (i < (1 << IRAM_AW)) ? u_cpu.iram[i] : 8'h00);
				$fwrite(fd, "\n");
				$fclose(fd);
				$finish;
			end
		end
		if (rst_n && dbg_int) $fwrite(fd, "V %0d %04X\n", nexec - 2, dbg_pc);
	end
endmodule
