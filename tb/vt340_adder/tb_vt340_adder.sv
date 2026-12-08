// vt340_adder against the C model's B Adder accesses, open loop.
//   +ev=<file> lines "<us> <op> <reg> <val>" (hex reg/val): W = Adder write,
//   R = Adder read (compared), C = F072 write (chip selects, INIT on 1 -> 0).
//   +rom=<VT340.rom hex>: character ROM into the bitmap stand-in (plane 0,
//   Y 1000h-13FFh).  +mask=<hex>: STAT bits compared (default FFFF).
//   +iddok: IDD read mismatches are counted but do not fail (bitmap contents
//   from rasterops are not modelled).  Each access waits for its model time
//   and for the engine to go idle.  Prints PASS when no counted mismatch.
//   +ff=<us>: when the next access is more than <us> ahead, skip model time to
//   <us> before it (frame-paced state still runs for the last <us>).
//   +bmout=<file>: bitmap rows 0-2047 at the end, PGM 1024 x 2048, pixel * 17
//   (the model's BITMAPS format).
//   +ppm=<file> +cm0=<32 hex> +cm1=<32 hex>: the next full frame of vt340_video
//   after the stream, 800 x 500 P6, colour map bytes F080-F08F / F0A0-F0AF
//   (entry 0 first, as the model's log prints them).
//   +vt330: the VT330 grey output (two planes, levels from F080).
//   +freeze: model time and the scan stop while the engine runs (engine speed invisible).
`timescale 1ps/1ps
`default_nettype none

module tb_vt340_adder;
	logic clk = 1'b0;
	always #5769 clk = !clk;
	logic rst_n = 1'b0;

	logic [23:0] osc_acc = 24'd0, dot_acc = 24'd0;
	logic        osc_ce = 1'b0, ce_dot = 1'b0;
	logic [3:0]  us_div = 4'd0;
	longint      us = 0;
	bit freeze = 1'b0;                  // +freeze: time and scan stand still while the engine runs
	initial freeze = $test$plusargs("freeze");
	always_ff @(posedge clk) begin
		if (freeze && dut.est != 4'd0) {osc_ce, ce_dot} <= 2'b00;
		else begin
			{osc_ce, osc_acc} <= {1'b0, osc_acc} + 25'd2323014;
			{ce_dot, dot_acc} <= {1'b0, dot_acc} + 25'd6256108;
		end
		if (osc_ce) begin
			us_div <= (us_div == 4'd11) ? 4'd0 : us_div + 4'd1;
			if (us_div == 4'd11) us <= us + 1;
		end
	end

	logic        io_wr = 1'b0, io_rd = 1'b0, init = 1'b0, cs_we = 1'b0;
	logic [5:0]  io_a = 6'd0;
	logic [15:0] io_d = 16'h0, io_q;
	logic [3:0]  cs = 4'h0;
	logic        busy, intrreq, bm_req, bm_we, bm_ack = 1'b0;
	logic [19:0] bm_addr;
	logic [31:0] bm_wdata, bm_rdata;
	vt340_adder dut (
		.clk, .rst_n, .ce_dot, .io_wr, .io_rd, .io_a, .io_d, .io_q, .busy, .init, .cs_we, .cs,
		.intrreq, .hsync_n(a_hs), .vsync_n(a_vs), .hblank(a_hb), .vblank(a_vb), .dot(), .scan(a_scan),
		.d_pyof, .d_xl, .d_yl, .bm_req, .bm_we, .bm_addr, .bm_wdata, .bm_rdata, .bm_ack
	);
	logic        a_hs, a_vs, a_hb, a_vb, vid_req, vid_ack = 1'b0, v_hb, v_vb;
	logic [9:0]  a_scan;
	logic [15:0] d_pyof, d_xl, d_yl;
	logic [19:0] vid_addr;
	logic [31:0] vid_rdata;
	logic [3:0]  map_idx;
	logic [127:0] cm0 = 128'h0, cm1 = 128'h0;
	logic        vt330;
	initial vt330 = $test$plusargs("vt330");
	logic [7:0]  v_r, v_g, v_b;
	vt340_video vid (
		.clk, .rst_n, .ce_dot, .hsync_n_i(a_hs), .vsync_n_i(a_vs), .hblank_i(a_hb), .vblank_i(a_vb),
		.scan(a_scan), .pyof(d_pyof), .xl(d_xl), .yl(d_yl), .vid_req, .vid_addr, .vid_rdata, .vid_ack, .map_idx,
		.map_q({cm0[8 * (15 - map_idx) +: 8], cm1[8 * (15 - map_idx) +: 8]}), .mono(1'b0),
		.vt330, .gmap(cm0[127:120]), .r(v_r), .g(v_g), .b(v_b), .hsync_n(), .vsync_n(), .hblank(v_hb), .vblank(v_vb)
	);
`ifdef SDRAM
	// bitmap through vt340_bmem and the SDRAM bitmap port on the SDRAM model
	localparam logic [23:0] BASE = 24'h080000;
	logic clk_ram = 1'b0, ram_rst_n = 1'b0, sd_ready;
	initial begin #1733; forever #5208 clk_ram = ~clk_ram; end
	initial begin repeat (4) @(posedge clk_ram); ram_rst_n <= 1'b1; end
	logic        s_req, s_we, s_ack, s_done, s_wb_we, c_ack, c_rvalid;
	logic [23:0] s_addr;
	logic [7:0]  s_n;
	logic [6:0]  s_wb_a, s_rb_a;
	logic [35:0] s_wb_d;
	logic [31:0] s_rb_q;
	logic [15:0] c_rdata;
	vt340_bmem #(.BASE(BASE)) u_bm (
		.clk, .rst_n, .bm_req, .bm_we, .bm_addr, .bm_wdata, .bm_rdata, .bm_ack,
		.vid_req, .vid_addr, .vid_rdata, .vid_ack,
		.s_req, .s_we, .s_addr, .s_n, .s_ack, .s_done, .s_wb_we, .s_wb_a, .s_wb_d, .s_rb_a, .s_rb_q
	);
	logic [12:0] sd_a;
	logic [1:0]  sd_ba;
	logic        sd_ras_n, sd_cas_n, sd_we_n, sd_cs_n, sd_dqml, sd_dqmh, sd_clk, sd_cke;
	wire  [15:0] sd_dq;
	logic [15:0] sd_dq_i;
	longint      sd_nrd, sd_nwr, sd_nref;
	vt_sdram #(.NP(1), .BM(1'b1), .BM_PRIO(1)) u_sd (
		.clk, .rst_n(1'b1), .ready(sd_ready), .req(1'b0), .we(1'b0), .addr(24'h0), .wdata(16'h0), .wbe(2'b11),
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
	task automatic bm_set(int i, logic [31:0] d);
		u_sdr.mem[BASE + 24'(2 * i)] = d[15:0];
		u_sdr.mem[BASE + 24'(2 * i + 1)] = d[31:16];
	endtask
	// the SDRAM word pair, or the posted write still in the buffer
	function automatic logic [31:0] bm_get(int i);
		automatic logic [6:0] g = 7'(i);
		if (u_bm.wpend && 13'(i >> 7) == u_bm.wrow && g >= u_bm.wg0 && g - u_bm.wg0 <= u_bm.wn)
			return u_sd.g_bm.wbuf[g - u_bm.wg0][31:0];
		return {u_sdr.mem[BASE + 24'(2 * i + 1)], u_sdr.mem[BASE + 24'(2 * i)]};
	endfunction
`else
	logic [31:0] bmem [1 << 20];
	task automatic bm_set(int i, logic [31:0] d); bmem[i] = d; endtask
	function automatic logic [31:0] bm_get(int i); return bmem[i]; endfunction
	always_ff @(posedge clk) begin
		vid_ack <= vid_req && !vid_ack;
		if (vid_req && !vid_ack) vid_rdata <= bmem[vid_addr];
		bm_ack <= bm_req && !bm_ack;
		if (bm_req && !bm_ack) begin
			if (bm_we) bmem[bm_addr] <= bm_wdata;
			bm_rdata <= bmem[bm_addr];
		end
	end
`endif

	logic [7:0] rom [196608];
	string fn, op;
	int fd, n_r = 0, n_bad = 0, n_idd = 0, n_w = 0;
	longint n_busy = 0;
	always @(posedge clk) if (busy) n_busy++;
	longint t, skip = 0, ff = 0;
	logic [15:0] r, v, q, mask = 16'hFFFF;
	logic [7:0] f072 = 8'hFF;
	bit iddok = 1'b0;
	initial begin
		for (int i = 0; i < (1 << 20); i++) bm_set(i, 32'h0);
		if ($value$plusargs("rom=%s", fn)) begin
			$readmemh(fn, rom);
			for (int y = 0; y < 1024; y++)
				for (int xb = 0; xb < 128; xb++)
					bm_set({13'h1000 + 13'(y), 7'(xb)}, {24'h0, rom[18'h28000 + 18'(y * 32 + (xb & 31))]});
		end
		// a bitmap as +bmout writes it (P5 1024 x 2048, index * 17)
		if ($value$plusargs("bmin=%s", fn)) begin
			automatic logic [7:0] px [8];
			fd = $fopen(fn, "rb");
			void'($fgets(fn, fd)); void'($fgets(fn, fd)); void'($fgets(fn, fd));
			for (int y = 0; y < 2048; y++)
				for (int xb = 0; xb < 128; xb++) begin
					automatic logic [31:0] g = 32'h0;
					for (int i = 0; i < 8; i++) begin
						px[i] = 8'($fgetc(fd)) / 8'd17;
						for (int p = 0; p < 4; p++) g[8 * p + i] = px[i][p];
					end
					bm_set({13'(y), 7'(xb)}, g);
				end
			$fclose(fd);
		end
		void'($value$plusargs("mask=%h", mask));
		iddok = $test$plusargs("iddok");
		if (!$value$plusargs("ev=%s", fn)) $fatal(1, "+ev=");
		fd = $fopen(fn, "r");
		repeat (4) @(posedge clk);
`ifdef SDRAM
		while (!sd_ready) @(posedge clk);
`endif
		rst_n <= 1'b1;
		void'($value$plusargs("ff=%d", ff));
		while ($fscanf(fd, "%d %s %h %h", t, op, r, v) == 4) begin
			if (ff > 0 && t - (us + skip) > ff) skip = t - ff - us;
			while (us + skip < t) @(posedge clk);
			for (int k = 0; busy; k++) begin
				if (k == 50000000) begin
					$display("%0d us: engine busy for 50M clk (CMD %04X)", t, dut.adr[8]);
					$fflush(); $finish;
				end
				@(posedge clk);
			end
			// strobes change at the falling edge: one rising edge sees them
			@(negedge clk);
			io_a = r[5:0]; io_d = v;
			#1 q = io_q;                   // as the core latches it, before the read's edge
			if (op == "W") begin io_wr = 1'b1; n_w++; end
			else if (op == "R") io_rd = 1'b1;
			else begin
				cs_we = 1'b1; cs = v[3:0]; init = f072[7] && !v[7]; f072 = v[7:0];
			end
			@(negedge clk);
			if (op == "R") begin
				automatic logic [15:0] m = (r[5:0] == 6'h03) ? mask : 16'hFFFF;
				n_r++;
				if ((q & m) != (v & m)) begin
					if (r[5:0] == 6'h07) n_idd++; else n_bad++;
					if (n_bad + n_idd <= 20)
						$display("%0d us: R %02X model %04X adder %04X", t, r[5:0], v, q);
				end
			end
			io_wr = 1'b0; io_rd = 1'b0; cs_we = 1'b0; init = 1'b0;
		end
		while (busy) @(posedge clk);
		if ($value$plusargs("bmout=%s", fn)) begin
			fd = $fopen(fn, "wb");
			$fwrite(fd, "P5\n1024 2048\n255\n");
			for (int y = 0; y < 2048; y++)
				for (int x = 0; x < 1024; x++) begin
					automatic logic [31:0] g = bm_get({13'(y), 7'(x >> 3)});
					automatic logic [3:0] px = {g[24 + x % 8], g[16 + x % 8], g[8 + x % 8], g[x % 8]};
					$fwrite(fd, "%c", 8'(px) * 8'd17);
				end
			$fclose(fd);
		end
		if ($value$plusargs("ppm=%s", fn)) begin
			automatic int np = 0;
			void'($value$plusargs("cm0=%h", cm0));
			void'($value$plusargs("cm1=%h", cm1));
			fd = $fopen(fn, "wb");
			$fwrite(fd, "P6\n800 500\n255\n");
			while (!v_vb) @(posedge clk);
			while (v_vb) @(posedge clk);
			while (np < 800 * 500) begin
				@(negedge clk);
				if (ce_dot) begin
					@(negedge clk);
					if (!v_hb && !v_vb) begin $fwrite(fd, "%c%c%c", v_r, v_g, v_b); np++; end
				end
			end
			$fclose(fd);
		end
		$display("%0d writes, %0d reads: %0d STAT/other mismatches, %0d IDD mismatches",
			n_w, n_r, n_bad, n_idd);
		$display("busy %0d clk", n_busy);
		if (n_bad == 0 && (iddok || n_idd == 0)) $display("PASS");
		$finish;
	end
endmodule
