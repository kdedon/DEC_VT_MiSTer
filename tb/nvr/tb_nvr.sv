// NVR image path: mount reads sector 0 into the ER5911 array; an EEPROM
// write (driven over CS/SK/DI as the firmware does) leads to a sector write
// carrying the new byte; read-only images are never written.
// hold: high from reset until the first load ends, high again during a
// re-mount's load, and released by the timeout when nothing is mounted.
// big (VT520, 2 KB): a mount reads sectors 0-3 into the array, a write
// saves all four.
`default_nettype none
`timescale 1ns/1ps
module tb_nvr;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	logic img_mounted = 1'b0, img_readonly = 1'b0;
	logic [63:0] img_size = 64'd512;
	logic sd_rd, sd_wr, sd_ack = 1'b0, sd_buff_wr = 1'b0;
	logic [13:0] sd_buff_addr = 14'd0;
	logic [7:0] sd_buff_dout = 8'd0, sd_buff_din;
	logic [10:0] nvr_addr; logic nvr_we, nvr_wrote; logic [7:0] nvr_wdata, nvr_rdata;
	logic hold;
	logic cs = 1'b0, sk = 1'b0, di = 1'b0, dout, rdy;

	nvr_sd #(.SAVE_CLKS(2000), .BOOT_CLKS(3000)) u_sd (.clk, .rst_n, .img_mounted, .img_readonly, .img_size, .sd_rd, .sd_wr, .sd_ack,
		.sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din, .osd_open(1'b0),
		.big(1'b0), .n512(1'b0), .model(3'd0), .lba(), .nvr_addr, .nvr_we, .nvr_wdata, .nvr_rdata, .nvr_wrote, .hold);
	er5911 #(.BUSY_CLKS(500)) u_ee (.clk, .rst_n, .cs, .sk, .di, .dout, .rdy, .wrote(nvr_wrote),
		.h_addr(nvr_addr[6:0]), .h_we(nvr_we), .h_wdata(nvr_wdata), .h_rdata(nvr_rdata));

	// big: 2 KB array behind a second nvr_sd
	logic b_mounted = 1'b0, b_rd, b_wr, b_ack = 1'b0, b_bwr = 1'b0, b_we, b_wrote = 1'b0, b_hold;
	logic [13:0] b_baddr = 14'd0;
	logic [7:0]  b_bdout = 8'd0, b_bdin, b_wdata, b_rdata;
	logic [10:0] b_addr;
	logic [2:0]  b_sect;
	logic [7:0]  b_mem [2048];
	nvr_sd #(.SAVE_CLKS(2000), .BOOT_CLKS(3000)) u_big (.clk, .rst_n, .img_mounted(b_mounted), .img_readonly(1'b0),
		.img_size(64'd2048), .sd_rd(b_rd), .sd_wr(b_wr), .sd_ack(b_ack), .sd_buff_addr(b_baddr), .sd_buff_dout(b_bdout),
		.sd_buff_wr(b_bwr), .sd_buff_din(b_bdin), .osd_open(1'b0), .big(1'b1), .n512(1'b0), .model(3'd3), .lba(b_sect),
		.nvr_addr(b_addr), .nvr_we(b_we), .nvr_wdata(b_wdata), .nvr_rdata(b_rdata), .nvr_wrote(b_wrote), .hold(b_hold));
	always_ff @(posedge clk) begin
		if (b_we) b_mem[b_addr] <= b_wdata;
		b_rdata <= b_mem[b_addr];
	end

	int fails = 0;
	task automatic bitout(input logic b);
		di = b; repeat (5) @(negedge clk); sk = 1'b1; repeat (5) @(negedge clk); sk = 1'b0; repeat (5) @(negedge clk);
	endtask
	task automatic cmd(input logic [12:0] c, input int n);
		cs = 1'b1; repeat (5) @(negedge clk);
		for (int i = n - 1; i >= 0; i--) bitout(c[i]);
	endtask
	task automatic mount_read(input int seed);
		@(negedge clk); img_mounted = 1'b1; @(negedge clk); img_mounted = 1'b0;
		wait (sd_rd); repeat (3) @(negedge clk); sd_ack = 1'b1;
		for (int i = 0; i < 512; i++) begin
			@(negedge clk); sd_buff_addr = 14'(i); sd_buff_dout = 8'(i * 7 + seed); sd_buff_wr = 1'b1;
			if (!hold) begin fails++; $display("FAIL hold low during load %0d", i); end
			@(negedge clk); sd_buff_wr = 1'b0;
		end
		@(negedge clk); sd_ack = 1'b0;
	endtask
	int t0;
	logic [7:0] image [512];
	logic [7:0] got [512];
	initial begin
		for (int i = 0; i < 512; i++) image[i] = 8'(i * 7 + 3);
		repeat (4) @(negedge clk); rst_n = 1'b1;
		// late mount (before the timeout): hold until the load ends
		repeat (1500) @(negedge clk);
		if (!hold) begin fails++; $display("FAIL hold low before mount"); end
		mount_read(3);
		repeat (3) @(negedge clk);
		if (hold) begin fails++; $display("FAIL hold after load"); end
		for (int i = 0; i < 128; i++) if (u_ee.mem[i] !== image[i]) begin fails++; $display("FAIL load %0d", i); end
		// EWEN, then WRITE addr 5 = A5 (13 clocks: dummy, start, op, addr)
		cmd({1'b0, 1'b1, 4'b0011, 7'h00}, 13); cs = 1'b0; repeat (10) @(negedge clk);
		cmd({1'b0, 1'b1, 4'b0100, 7'h05}, 13);
		for (int i = 7; i >= 0; i--) bitout(8'hA5 >> i & 1);
		repeat (5) @(negedge clk);
		if (rdy) begin fails++; $display("FAIL busy not shown"); end
		cs = 1'b0;
		wait (rdy);
		if (u_ee.mem[5] !== 8'hA5) begin fails++; $display("FAIL cell %h", u_ee.mem[5]); end
		// write-back after the quiet time
		wait (sd_wr); repeat (3) @(negedge clk); sd_ack = 1'b1;
		for (int i = 0; i < 512; i++) begin
			@(negedge clk); sd_buff_addr = 14'(i); @(negedge clk); @(negedge clk); got[i] = sd_buff_din;
		end
		@(negedge clk); sd_ack = 1'b0;
		for (int i = 0; i < 512; i++) begin
			logic [7:0] e;
			e = (i < 128) ? ((i == 5) ? 8'hA5 : image[i]) : 8'hFF;
			if (got[i] !== e) begin fails++; if (fails < 5) $display("FAIL save %0d: %h want %h", i, got[i], e); end
		end
		// re-mount: hold during the load, new contents
		repeat (100) @(negedge clk);
		mount_read(11);
		repeat (3) @(negedge clk);
		if (hold) begin fails++; $display("FAIL hold after re-mount"); end
		for (int i = 0; i < 128; i++) if (u_ee.mem[i] !== 8'(i * 7 + 11)) begin fails++; $display("FAIL reload %0d", i); end
		// nothing mounted: hold for BOOT_CLKS only
		rst_n = 1'b0; repeat (4) @(negedge clk); rst_n = 1'b1;
		repeat (2900) @(negedge clk);
		if (!hold) begin fails++; $display("FAIL hold dropped early"); end
		repeat (200) @(negedge clk);
		if (hold) begin fails++; $display("FAIL no timeout"); end
		// big: four sector reads, then four sector writes after a change
		@(negedge clk); b_mounted = 1'b1; @(negedge clk); b_mounted = 1'b0;
		for (int sc = 0; sc < 4; sc++) begin
			wait (b_rd); repeat (3) @(negedge clk);
			if (b_sect !== 3'(sc)) begin fails++; $display("FAIL big read lba %0d want %0d", b_sect, sc); end
			b_ack = 1'b1;
			for (int i = 0; i < 512; i++) begin
				@(negedge clk); b_baddr = 14'(i); b_bdout = 8'(i + sc * 37); b_bwr = 1'b1;
				@(negedge clk); b_bwr = 1'b0;
			end
			@(negedge clk); b_ack = 1'b0;
		end
		repeat (3) @(negedge clk);
		if (b_hold) begin fails++; $display("FAIL big hold after load"); end
		for (int i = 0; i < 2048; i++) if (b_mem[i] !== 8'(i % 512 + i / 512 * 37)) begin fails++; if (fails < 5) $display("FAIL big load %0d", i); end
		b_mem[1500] = 8'h5A;
		@(negedge clk); b_wrote = 1'b1; @(negedge clk); b_wrote = 1'b0;
		for (int sc = 0; sc < 4; sc++) begin
			wait (b_wr); repeat (3) @(negedge clk);
			if (b_sect !== 3'(sc)) begin fails++; $display("FAIL big write lba %0d want %0d", b_sect, sc); end
			b_ack = 1'b1;
			for (int i = 0; i < 512; i++) begin
				logic [7:0] e;
				@(negedge clk); b_baddr = 14'(i); @(negedge clk); @(negedge clk);
				e = (sc * 512 + i == 1500) ? 8'h5A : 8'(i + sc * 37);
				if (b_bdin !== e) begin fails++; if (fails < 5) $display("FAIL big save %0d.%0d: %h want %h", sc, i, b_bdin, e); end
			end
			@(negedge clk); b_ack = 1'b0;
		end
		repeat (50) @(negedge clk);
		if (b_wr) begin fails++; $display("FAIL big fifth write"); end
		// the quiet time ends while the slot is busy: the save waits for it
		@(negedge clk); b_wrote = 1'b1; @(negedge clk); b_wrote = 1'b0;
		repeat (1950) @(negedge clk); b_ack = 1'b1;
		repeat (100) @(negedge clk); b_ack = 1'b0;
		t0 = 0;
		while (!b_wr && t0 < 3000) begin @(negedge clk); t0++; end
		if (!b_wr) begin fails++; $display("FAIL save lost while busy"); end
		else for (int sc = 0; sc < 4; sc++) begin
			wait (b_wr); repeat (3) @(negedge clk); b_ack = 1'b1;
			repeat (20) @(negedge clk); b_ack = 1'b0;
		end
		if (fails == 0) $display("PASS"); else $display("FAIL %0d", fails);
		$finish;
	end
endmodule
