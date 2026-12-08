// NVR model guard: a tagged file (one more sector: "DECVTNVR", model)
// loads and saves only while the running model matches its tag; an
// untagged one only for the model running at mount.  A model change
// re-checks: a mismatch loads nothing and never writes, a return reloads.
// The slot below serves sd_rd/sd_wr from file[] as Main would.
`default_nettype none
`timescale 1ns/1ps
module tb_guard;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	logic img_mounted = 1'b0, big = 1'b0;
	logic [63:0] img_size = 64'd0;
	logic [2:0] model = 3'd0;
	logic sd_rd, sd_wr, sd_ack = 1'b0, sd_buff_wr = 1'b0, nvr_we, nvr_wrote = 1'b0, hold;
	logic [13:0] sd_buff_addr = 14'd0;
	logic [7:0] sd_buff_dout = 8'd0, sd_buff_din, nvr_wdata, nvr_rdata;
	logic [10:0] nvr_addr;
	logic [2:0] lba;
	logic [7:0] mem [2048];

	nvr_sd #(.SAVE_CLKS(2000), .BOOT_CLKS(3000)) u_sd (.clk, .rst_n, .img_mounted, .img_readonly(1'b0), .img_size,
		.sd_rd, .sd_wr, .sd_ack, .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din, .osd_open(1'b0),
		.big, .n512(1'b1), .model, .lba, .nvr_addr, .nvr_we, .nvr_wdata, .nvr_rdata, .nvr_wrote, .hold);
	always_ff @(posedge clk) begin
		if (nvr_we) mem[nvr_addr] <= nvr_wdata;
		nvr_rdata <= mem[nvr_addr];
	end

	// the slot: "R<lba>" / "W<lba>" per transfer in log
	logic [7:0] file [2560];
	string log;
	int fails = 0;
	initial forever begin
		@(negedge clk);
		if (sd_rd || sd_wr) begin
			automatic logic rd = sd_rd;
			automatic int base = 512 * lba;
			log = {log, $sformatf("%s%0d ", rd ? "R" : "W", lba)};
			repeat (3) @(negedge clk); sd_ack = 1'b1;
			if (!hold && rd) begin fails++; $display("FAIL read %0d without hold", lba); end
			for (int i = 0; i < 512; i++) begin
				@(negedge clk); sd_buff_addr = 14'(i);
				if (rd) begin
					sd_buff_dout = (base + i < img_size) ? file[base + i] : 8'hFF; sd_buff_wr = 1'b1;
					@(negedge clk); sd_buff_wr = 1'b0;
				end else begin
					@(negedge clk); @(negedge clk); file[base + i] = sd_buff_din;
				end
			end
			@(negedge clk); sd_ack = 1'b0;
		end
	end

	task automatic mkfile(input int data, input int tag);	// tag < 0: none
		for (int i = 0; i < 2560; i++) file[i] = 8'(i * 7 + data);
		img_size = 64'(data > 0 ? (tag >= 0 ? 1024 : 512) : (tag >= 0 ? 2560 : 2048));
		if (tag >= 0) begin
			automatic int t = (img_size == 64'd2560) ? 2048 : 512;
			automatic string m = "DECVTNVR";
			for (int i = 0; i < 8; i++) file[t + i] = m[i];
			file[t + 8] = 8'(tag);
		end
	endtask
	task automatic mount();
		@(negedge clk); img_mounted = 1'b1; @(negedge clk); img_mounted = 1'b0;
	endtask
	task automatic settle();	// slot idle and hold released for 50 clocks
		int t = 0, q = 0;
		repeat (20) @(negedge clk);
		while (q < 50 && t < 20000) begin
			@(negedge clk); t++;
			q = (hold || sd_rd || sd_wr || sd_ack) ? 0 : q + 1;
		end
		if (t >= 20000) begin fails++; $display("FAIL stuck: hold %b rd %b wr %b ack %b log '%s'", hold, sd_rd, sd_wr, sd_ack, log); end
	endtask
	task automatic expect_log(input string what, input string want);
		if (log != want) begin fails++; $display("FAIL %s: transfers '%s' want '%s'", what, log, want); end
		log = "";
	endtask
	task automatic expect_mem(input string what, input int seed, input int n);
		int bad = 0;
		for (int i = 0; i < n; i++) if (mem[i] !== 8'(i * 7 + seed)) bad++;
		if (bad) begin fails++; $display("FAIL %s: %0d bytes differ", what, bad); end
	endtask
	task automatic poke_save();	// firmware write, then wait past the quiet time
		mem[5] = 8'hA5;
		@(negedge clk); nvr_wrote = 1'b1; @(negedge clk); nvr_wrote = 1'b0;
		repeat (2200) @(negedge clk); settle();
	endtask
	task automatic fill(input logic [7:0] v);
		for (int i = 0; i < 2048; i++) mem[i] = v;
	endtask

	initial begin
		repeat (4) @(negedge clk); rst_n = 1'b1;
		// tagged VT420 file under VT420: tag sector, then the image; a save writes sector 0 only
		fill(8'h00); mkfile(1, 0); log = ""; mount(); settle();
		expect_log("tagged load", "R1 R0 ");
		expect_mem("tagged load", 1, 512);
		poke_save();
		expect_log("tagged save", "W0 ");
		if (file[5] !== 8'hA5 || file[512] !== "D") begin fails++; $display("FAIL tagged save contents"); end
		// switch to VT320: nothing loads, nothing saves
		fill(8'h00); model = 3'd1; settle();
		expect_log("other model", "");
		poke_save();
		expect_log("other model save", "");
		// back to VT420: reload, saves again
		model = 3'd0; settle();
		expect_log("model back", "R0 ");
		if (mem[5] !== 8'hA5) begin fails++; $display("FAIL reload"); end
		poke_save();
		expect_log("model back save", "W0 ");
		// VT340 file mounted under VT420: tag only
		fill(8'h00); mkfile(2, 5); mount(); settle();
		expect_log("wrong tag", "R1 ");
		if (mem[0] !== 8'h00) begin fails++; $display("FAIL wrong tag loaded"); end
		poke_save();
		expect_log("wrong tag save", "");
		// bad magic
		mkfile(3, 0); file[515] = "x"; mount(); settle();
		expect_log("bad magic", "R1 ");
		poke_save();
		expect_log("bad magic save", "");
		// untagged 512 bytes: bound to the model at mount
		fill(8'h00); mkfile(4, -1); mount(); settle();
		expect_log("untagged", "R0 ");
		expect_mem("untagged", 4, 512);
		model = 3'd1; settle(); poke_save();
		expect_log("untagged other model", "");
		model = 3'd0; settle(); poke_save();
		expect_log("untagged back", "R0 W0 ");
		// untagged 2 KB under a 512-byte model: refused
		fill(8'h00); mkfile(-1, -1); mount(); settle();
		expect_log("2 KB on small", "");
		poke_save();
		expect_log("2 KB on small save", "");
		// tagged VT520 file (2560 bytes) under VT520: tag at sector 4, then 0-3
		big = 1'b1; model = 3'd3; fill(8'h00); mkfile(-5, 3); mount(); settle();
		expect_log("big tagged", "R4 R0 R1 R2 R3 ");
		for (int i = 0; i < 2048; i++) if (mem[i] !== 8'(i * 7 - 5)) begin fails++; $display("FAIL big load %0d", i); break; end
		poke_save();
		expect_log("big save", "W0 W1 W2 W3 ");
		// VT525 runs: refused
		model = 3'd4; settle(); poke_save();
		expect_log("VT525 on VT520 file", "");
		// eject: no reload on a model change
		img_size = 64'd0; mount(); model = 3'd3; settle();
		expect_log("eject", "");
		if (fails == 0) $display("PASS"); else $display("FAIL %0d", fails);
		$finish;
	end
endmodule
