// vt340_bmem bench: see Makefile.
`timescale 1ps/1ps
`default_nettype none
module tb_vt340_bmem;
	localparam logic [23:0] BASE = 24'h080000;
	logic clk = 1'b0, clk_ram = 1'b0, rst_n = 1'b0, ram_rst_n = 1'b0;
	always #5769 clk = ~clk;
	initial begin #1733; forever #5208 clk_ram = ~clk_ram; end
	initial begin repeat (4) @(posedge clk_ram); ram_rst_n <= 1'b1; end
	initial begin repeat (8) @(posedge clk); rst_n <= 1'b1; end

	// clients
	logic        a_req = 1'b0, a_we = 1'b0, a_ack, v_req = 1'b0, v_ack;
	logic [19:0] a_addr = '0, v_addr = '0;
	logic [31:0] a_wdata = '0, a_rdata, v_rdata;
	logic        c_req = 1'b0, c_ack, c_rvalid, ready;
	logic [23:0] c_addr = '0;
	logic [15:0] c_rdata;
	// bmem <-> sdram
	logic        s_req, s_we, s_ack, s_done, s_wb_we;
	logic [23:0] s_addr;
	logic [7:0]  s_n;
	logic [6:0]  s_wb_a, s_rb_a;
	logic [35:0] s_wb_d;
	logic [31:0] s_rb_q;

	vt340_bmem #(.BASE(BASE)) dut (
		.clk, .rst_n, .bm_req(a_req), .bm_we(a_we), .bm_addr(a_addr), .bm_wdata(a_wdata), .bm_rdata(a_rdata),
		.bm_ack(a_ack), .vid_req(v_req), .vid_addr(v_addr), .vid_rdata(v_rdata), .vid_ack(v_ack),
		.s_req, .s_we, .s_addr, .s_n, .s_ack, .s_done, .s_wb_we, .s_wb_a, .s_wb_d, .s_rb_a, .s_rb_q
	);

	logic [12:0] sd_a;
	logic [1:0]  sd_ba;
	logic        sd_ras_n, sd_cas_n, sd_we_n, sd_cs_n, sd_dqml, sd_dqmh, sd_clk, sd_cke;
	wire  [15:0] sd_dq;
	logic [15:0] sd_dq_i;
	longint      sd_nrd, sd_nwr, sd_nref;
	vt_sdram #(.NP(1), .BM(1'b1), .BM_PRIO(1)) u_sd (
		.clk, .rst_n, .ready, .req(c_req), .we(1'b0), .addr(c_addr), .wdata(16'h0), .wbe(2'b11),
		.ack(c_ack), .rvalid(c_rvalid), .rdata(c_rdata),
		.bm_req(s_req), .bm_we(s_we), .bm_addr(s_addr), .bm_n(s_n), .bm_ack(s_ack), .bm_done(s_done),
		.bm_wb_we(s_wb_we), .bm_wb_a(s_wb_a), .bm_wb_d(s_wb_d), .bm_rb_a(s_rb_a), .bm_rb_q(s_rb_q),
		.clk_ram, .clk_ck(clk_ram), .rst_ram_n(ram_rst_n),
		.SDRAM_CLK(sd_clk), .SDRAM_CKE(sd_cke), .SDRAM_A(sd_a), .SDRAM_BA(sd_ba), .SDRAM_DQ(sd_dq),
		.SDRAM_DQML(sd_dqml), .SDRAM_DQMH(sd_dqmh), .SDRAM_nCS(sd_cs_n), .SDRAM_nRAS(sd_ras_n),
		.SDRAM_nCAS(sd_cas_n), .SDRAM_nWE(sd_we_n)
	);
	wire sd_dq_oe = u_sd.u_ctrl.dq_oe;
	assign sd_dq = sd_dq_oe ? 16'hzzzz : sd_dq_i;
	sdram_model u_sdr (
		.clk(clk_ram), .period(10416), .cs_n(sd_cs_n), .a(sd_a), .ba(sd_ba), .ras_n(sd_ras_n), .cas_n(sd_cas_n),
		.we_n(sd_we_n), .dqm({sd_dqmh, sd_dqml}), .dq_o(u_sd.u_ctrl.dq_out), .dq_oe(sd_dq_oe), .dq_i(sd_dq_i),
		.n_read(sd_nrd), .n_write(sd_nwr), .n_ref(sd_nref)
	);

	// reference bitmap: 2048 rows x 128 groups
	logic [31:0] ref_bm [1 << 18];
	function automatic logic [31:0] init_g(int i); return 32'(i) * 32'h9E3779B1 ^ 32'h5A5A0F0F; endfunction
	initial begin
		for (int i = 0; i < (1 << 18); i++) begin
			ref_bm[i] = init_g(i);
			u_sdr.mem[BASE + 24'(2 * i)]     = ref_bm[i][15:0];
			u_sdr.mem[BASE + 24'(2 * i + 1)] = ref_bm[i][31:16];
		end
		for (int i = 0; i < 65536; i++) u_sdr.mem[i] = 16'(i) ^ 16'hA5A5;
	end

	int errors = 0, n_ops = 20000, n_w = 0, n_r = 0, n_rows = 0, n_code = 0;
	longint a_clk = 0, v_clk = 0;
	initial void'($value$plusargs("ops=%d", n_ops));

	// Adder: random group writes / reads, mostly inside a small window
	int last_g = 0;
	task automatic adder_op(int fixed = -1, int fw = 0);
		int g = (fixed >= 0) ? fixed : ($urandom % 3 == 0) ? (last_g + 1) % (1 << 18) :
		        ($urandom % 4 == 0) ? ($urandom % (1 << 18)) : ($urandom % 64) + 4096;
		bit w = (fixed >= 0) ? fw[0] : $urandom % 2;
		longint t0 = $time;
		a_addr <= 20'(g); a_we <= w; a_wdata <= $urandom; a_req <= 1'b1;
		@(posedge clk);
		while (!a_ack) @(posedge clk);
		a_req <= 1'b0;
		a_clk += ($time - t0) / 11538;
		last_g = g;
		if (w) begin ref_bm[g] = a_wdata; n_w++; end
		else begin
			n_r++;
			if (a_rdata !== ref_bm[g]) begin
				errors++;
				if (errors < 10) $display("adder read %05x: %08x, expected %08x", g, a_rdata, ref_bm[g]);
			end
		end
	endtask

	// scan-out: one row, groups in order
	task automatic video_row(int y);
		longint t0 = $time;
		for (int g = 0; g < 128; g++) begin
			v_addr <= {13'(y), 7'(g)}; v_req <= 1'b1;
			@(posedge clk);
			while (!v_ack) @(posedge clk);
			v_req <= 1'b0;
			if (v_rdata !== ref_bm[y * 128 + g]) begin
				errors++;
				if (errors < 10) $display("row %0d group %0d: %08x, expected %08x", y, g, v_rdata, ref_bm[y * 128 + g]);
			end
			@(posedge clk);
		end
		v_clk += ($time - t0) / 11538;
		n_rows++;
	endtask

	initial begin
		@(posedge rst_n);
		while (!ready) @(posedge clk);
		fork
			for (int i = 0; i < n_ops; i++) adder_op();
			for (int i = 0; i < n_ops / 100; i++) begin
				video_row($urandom % 2048);
				repeat ($urandom % 300) @(posedge clk);
			end
			// code fills on port 0, above the bitmap
			for (int i = 0; i < n_ops / 50; i++) begin
				automatic logic [23:0] w = 24'(($urandom % 8192) * 8);
				c_addr <= w; c_req <= 1'b1;
				@(posedge clk);
				while (!c_ack) @(posedge clk);
				c_req <= 1'b0;
				for (int k = 0; k < 8; k++) begin
					@(posedge clk);
					while (!c_rvalid) @(posedge clk);
					if (c_rdata !== (16'(w + 24'(k)) ^ 16'hA5A5)) begin
						errors++;
						if (errors < 10) $display("code %06x: %04x", w + 24'(k), c_rdata);
					end
				end
				n_code++;
				repeat ($urandom % 400) @(posedge clk);
			end
		join
		begin
			longint t0 = $time;
			for (int y = 0; y < 64; y++) for (int g = 0; g < 128; g++) adder_op(y * 128 + g, 1);
			$display("fill: %0.1f clk per group", real'($time - t0) / 11538 / 8192);
			t0 = $time;
			for (int y = 0; y < 64; y++) for (int g = 0; g < 100; g++) begin
				adder_op((y + 2) * 128 + g, 0);
				ref_bm[y * 128 + g] = ref_bm[(y + 2) * 128 + g];
				a_wdata <= ref_bm[y * 128 + g];
				a_addr <= 20'(y * 128 + g); a_we <= 1'b1; a_req <= 1'b1;
				@(posedge clk);
				while (!a_ack) @(posedge clk);
				a_req <= 1'b0;
			end
			$display("scroll copy: %0.1f clk per group", real'($time - t0) / 11538 / 6400);
			for (int y = 0; y < 70; y++) video_row(y);
		end
		$display("adder %0d writes %0d reads, %0.1f clk per op; %0d rows, %0.0f clk per row; %0d code lines; sdram %0d rd %0d wr %0d ref",
			n_w, n_r, real'(a_clk) / (n_w + n_r), n_rows, real'(v_clk) / n_rows, n_code, sd_nrd, sd_nwr, sd_nref);
		$display("%s: %0d errors", errors == 0 ? "PASS" : "FAIL", errors);
		$finish;
	end
endmodule
