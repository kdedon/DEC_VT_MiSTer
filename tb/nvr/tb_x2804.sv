// VT340 NVR path: a mount reads the 512-byte image (n512) into the 2804;
// bus writes in the firmware's save pattern (read the cell, write it when
// it differs, about one per 12 ms) lead to one sector write carrying the
// new bytes.  The bus port's read during write returns the new data, as
// the M10K does (Port A RDW "New data" in the fit), so wrote must not
// depend on that read.  Read-only images are never written.
`default_nettype none
`timescale 1ns/1ps
module tb_x2804;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	logic img_mounted = 1'b0, img_readonly = 1'b0;
	logic sd_rd, sd_wr, sd_ack = 1'b0, sd_buff_wr = 1'b0;
	logic [13:0] sd_buff_addr = 14'd0;
	logic [7:0] sd_buff_dout = 8'd0, sd_buff_din;
	logic [10:0] nvr_addr; logic nvr_we, nvr_wrote; logic [7:0] nvr_wdata, nvr_rdata;
	logic hold;
	logic [8:0] addr = 9'd0;
	logic wr = 1'b0;
	logic [7:0] wdata = 8'd0, q;

	nvr_sd #(.SAVE_CLKS(2000), .BOOT_CLKS(3000)) u_sd (.clk, .rst_n, .img_mounted, .img_readonly,
		.img_size(64'd512), .sd_rd, .sd_wr, .sd_ack,
		.sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din, .osd_open(1'b0),
		.big(1'b0), .n512(1'b1), .model(3'd5), .lba(), .nvr_addr, .nvr_we, .nvr_wdata, .nvr_rdata, .nvr_wrote, .hold);
	x2804 u_nvr (.clk, .addr, .wr, .wdata, .q, .wrote(nvr_wrote),
		.h_addr(nvr_addr[8:0]), .h_we(nvr_we), .h_wdata(nvr_wdata), .h_rdata(nvr_rdata));

	logic [7:0] img [512];
	int fails = 0, pulses = 0;
	always @(posedge clk) if (nvr_wrote) pulses++;

	task automatic mount_read();
		@(negedge clk); img_mounted = 1'b1; @(negedge clk); img_mounted = 1'b0;
		wait (sd_rd); repeat (3) @(negedge clk); sd_ack = 1'b1;
		for (int i = 0; i < 512; i++) begin
			@(negedge clk); sd_buff_addr = 14'(i); sd_buff_dout = 8'(i * 7 + 3); sd_buff_wr = 1'b1;
			@(negedge clk); sd_buff_wr = 1'b0;
		end
		@(negedge clk); sd_ack = 1'b0;
		repeat (4) @(negedge clk);
	endtask
	// firmware 3DAE/3DB3: read the cell, write it if it differs
	task automatic fw_write(input int a, input logic [7:0] v);
		@(negedge clk); addr = 9'(a); @(negedge clk); @(negedge clk);
		if (q != v) begin
			wdata = v; wr = 1'b1;
			@(posedge clk); #1 wr = 1'b0;
			force u_nvr.q = v;            // M10K same-port RDW: new data
			@(posedge clk); #1 release u_nvr.q;
			img[a] = v;
		end
		repeat (200) @(negedge clk);
	endtask

	initial begin
		for (int i = 0; i < 512; i++) img[i] = 8'(i * 7 + 3);
		repeat (4) @(negedge clk); rst_n = 1'b1;
		mount_read();
		for (int i = 0; i < 512; i++) if (u_nvr.mem[i] !== img[i]) begin fails++; if (fails < 5) $display("FAIL load %0d", i); end
		fw_write(9'h05A, 8'h30); fw_write(9'h05B, 8'h04); fw_write(9'h05C, 8'h5C * 7 + 3);
		fw_write(9'h1FF, 8'hA5); fw_write(9'h001, 8'h17);
		if (pulses != 4) begin fails++; $display("FAIL wrote pulses %0d want 4", pulses); end
		for (int t = 0; t < 5000 && !sd_wr; t++) @(negedge clk);
		if (!sd_wr) begin fails++; $display("FAIL no sector write"); end
		else begin
			repeat (3) @(negedge clk); sd_ack = 1'b1;
			for (int i = 0; i < 512; i++) begin
				@(negedge clk); sd_buff_addr = 14'(i); @(negedge clk); @(negedge clk);
				if (sd_buff_din !== img[i]) begin fails++; if (fails < 8) $display("FAIL save %03h: %h want %h", i, sd_buff_din, img[i]); end
			end
			@(negedge clk); sd_ack = 1'b0;
		end
		repeat (3000) @(negedge clk);
		if (sd_wr) begin fails++; $display("FAIL second sector write"); end
		// read-only: a write is never saved
		img_readonly = 1'b1;
		mount_read();
		fw_write(9'h010, 8'h00);
		repeat (3000) @(negedge clk);
		if (sd_wr) begin fails++; $display("FAIL read-only image written"); end
		if (fails == 0) $display("PASS"); else $display("FAIL %0d", fails);
		$finish;
	end
endmodule
