// VT340 CPU-pair bench: VT340.rom from reset, code as arrays, DRAM in the pool.
//   +rom=<hex> +krom=<LK201 ROM hex> +ms=<machine ms> +trace=<file> [+nvr=<hex 512 B>]
// The NVR is erased (FFh) without +nvr.  +arref=<file of "pc reg value"> [+arreg=7]
// (the model's B Adder reads in order) replays those values to B in place of
// the stub Adder's: each B read takes the next reference read with the same
// pc and register within ARWIN entries (else the stub value), so B follows
// the model through the Adder tests that need the I/D and ROP engines.  The character ROM goes to the pool
// through the loader tap before reset.
// trace: the C model's BUSLOG lines, "<us> <cpu> <pc> <op> <addr> <val>"
// (A/B XR XW, B AR AW CW MW, PW P1/P3 latch changes, A RS B reset, A KT
// LK201 bytes sent, - KR bytes received, - LW link level).  Time = us since
// reset; the model logs at instruction start, the bench at execution.
// LK201: the real keyboard (lk201, its ROM) on A's serial line; KR is logged
// when A's receiver sets RI, KT when A's transmitter finishes (as the model).
// -DSYS (make SYS=1): the core in vt_machines (VT340) with its line cache,
// bitmap memory and LK201, rom_sdram on the SDRAM model, firmware through
// the loader; no +instant or +arref.  +ppm=<prefix> [+fevery=N] frames
// (both forms).
// +vt330: the VT330 strap.
// +hostfile=<file> [+hostat=<ms>] [+hostlog=<file>]: a host stream on Comm1
// with XON/XOFF (see below).
// +prnlog=<file>: printer DSR on, Comm3 bytes logged (see below); with
// +hostprn=<ms> the host file starts that long after the first 2641 write
// outside its loopback self-test (the XON when the printer is ready).
// +mouse: a VSXXX mouse on B's UART (PS/2 packets from the bench).
// +loctest [+hostms=<ms>]: locator test.  350 ms after B's first T (the
// power-up locator test), or at hostms, Comm1 (19200 8N1)
// sends ESC P p R(P(I)) ESC \ (ReGIS one-shot input); once B polls the
// mouse the bench moves it 140 right and 20 down and clicks the left
// button; the terminal must answer ESC [241~ [140,20] CR.  Prints
// "loctest: PASS" or "loctest: FAIL ...".  +split=<ms> (with +mouse): at
// that ms the bench forks; this process unplugs the mouse and runs on,
// the copy waits for it to end, keeps the mouse and logs to
// <snapdir>/split.log (trace to <trace>.mouse).
`timescale 1ps/1ps
`default_nettype none
`ifdef SYS
`define D u_vm.u_vt340
`else
`define D dut
`endif

module tb_vt340;
	logic clk = 1'b0;
	always #5769 clk = !clk;            // 86.67 MHz
	logic rst_n = 1'b0;

	logic [7:0] rom [196608];
	logic       vt330;
	initial vt330 = $test$plusargs("vt330");
	// locator and Comm1 (host) lines
	logic        mouse_on = 1'b0, h_rxd = 1'b1, h_txd;
	logic [24:0] ps2m = 25'd0;
	initial mouse_on = $test$plusargs("mouse");
	// printer line and its character format
	logic        p_txd;
	logic [6:0]  p_fmt;
	int          plog = 0;
	bit          prn_on = 1'b0;
	initial begin
		string fn;
		if ($value$plusargs("prnlog=%s", fn)) begin plog = $fopen(fn, "w"); prn_on = 1'b1; end
	end

`ifndef SYS
	logic        ca_req, ca_ack, cb_req, cb_ack, pool_we, kbd_rxd, kbd_txd;
	logic [17:0] ca_addr, cb_addr;
	logic [7:0]  ca_data, cb_data, pool_d, pool_qa, pool_qb;
	logic [16:0] pool_a;
	logic        ce_osc, hsync_n, vblank, link, b_reset, ce_pix, hblank;
	logic [23:0] rgb;

	// 2681 X1 3.6864 MHz and LK201 7.3728 MHz from clk
	logic [23:0] x1_acc = 24'd0, kb_acc = 24'd0;
	logic        x1_ce = 1'b0, kb_ce = 1'b0;
	always_ff @(posedge clk) begin
		if (!`D.freeze) begin
			{x1_ce, x1_acc} <= {1'b0, x1_acc} + 25'd713627;
			{kb_ce, kb_acc} <= {1'b0, kb_acc} + 25'd1427254;
		end
	end
	logic        ld_we = 1'b0, nvr_we = 1'b0, krom_we = 1'b0;
	logic [17:0] ld_addr = 18'd0;
	logic [8:0]  nvr_addr = 9'd0;
	logic [11:0] krom_addr = 12'd0;
	logic [7:0]  ld_data = 8'd0, nvr_wdata = 8'hFF, krom_data = 8'd0;
	logic [7:0]  op;
	vt340_core #(.TVIDSTA_MODE(2), .IP6_TVSYNC(1'b0), .BENCH_INSTANT(1'b1)) dut (
		.clk, .rst_n,
		.ca_req, .ca_addr, .ca_ack, .ca_data,
		.cb_req, .cb_addr, .cb_ack, .cb_data,
		.pool_a, .pool_we, .pool_d, .pool_qa,
		.kbd_rxd, .kbd_txd,
		.loc_rxd(m_txd), .loc_txd(b_ltx),
		.x1_ce(x1_ce && !`D.freeze), .du_rxd_a(h_rxd), .du_txd_a(h_txd), .du_rxd_b(1'b1), .du_txd_b(), .ip_n(6'd0), .op,
		.fmt_a(), .fmt_b(), .prt_rxd(1'b1), .prt_txd(p_txd), .prt_dsr_n(!prn_on), .prt_dtr_n(), .prt_rts_n(), .prt_fmt(p_fmt),
		.nvr_addr, .nvr_we, .nvr_wdata, .nvr_rdata(), .nvr_wrote(),
		.ld_we, .ld_addr, .ld_data,
		.vt330, .mono(1'b0), .vid_r(rgb[23:16]), .vid_g(rgb[15:8]), .vid_b(rgb[7:0]), .ce_pix,
		.ce_osc, .hsync_n, .vsync_n(), .hblank, .vblank, .dot(), .scan(),
		.vid_req, .vid_addr, .vid_rdata, .vid_ack,
		.bm_req, .bm_we, .bm_addr, .bm_wdata, .bm_rdata, .bm_ack,
		.link, .b_reset, .dbg_a_iosel()
	);
	// VSXXX mouse; unplugged while mouse_on is low.  Runs with the CPUs:
	// stopped while +instant freezes them
	logic m_txd, b_ltx;
	vsxxx_mouse u_mouse (
		.clk, .rst_n(rst_n && mouse_on), .ce(!`D.freeze), .ps2_mouse(ps2m), .rxd(b_ltx), .txd(m_txd)
	);
	// bitmap stand-in: 4 planes x 1024 x 8192, the character ROM on plane 0
	// at Y 1000h-13FFh (32 bytes per row, repeated every 256 pixels)
	logic        bm_req, bm_we, bm_ack = 1'b0;
	logic [19:0] bm_addr;
	logic [31:0] bm_wdata, bm_rdata;
	logic [31:0] bmem [1 << 20];
	logic        vid_req, vid_ack = 1'b0;
	logic [19:0] vid_addr;
	logic [31:0] vid_rdata;
	always_ff @(posedge clk) begin
		vid_ack <= vid_req && !vid_ack;
		if (vid_req && !vid_ack) vid_rdata <= bmem[vid_addr];
		bm_ack <= bm_req && !bm_ack;
		if (bm_req && !bm_ack) begin
			if (bm_we) bmem[bm_addr] <= bm_wdata;
			bm_rdata <= bmem[bm_addr];
		end
	end
	bram_pool u_pool (
		.clk, .a_addr(pool_a), .a_we(pool_we), .a_d(pool_d), .a_q(pool_qa),
		.b_addr(17'd0), .b_q(pool_qb)
	);

	// code: 3-clock hit latency, as the line cache
	logic [1:0] wa, wb;
	always_ff @(posedge clk) begin
		ca_ack <= 1'b0; cb_ack <= 1'b0;
		if (ca_req && !ca_ack) begin
			wa <= wa + 2'd1;
			if (wa == 2'd2) begin ca_ack <= 1'b1; ca_data <= rom[ca_addr]; wa <= 2'd0; end
		end else wa <= 2'd0;
		if (cb_req && !cb_ack) begin
			wb <= wb + 2'd1;
			if (wb == 2'd2) begin cb_ack <= 1'b1; cb_data <= rom[cb_addr]; wb <= 2'd0; end
		end else wb <= 2'd0;
	end
`else
	// whole machine: vt_machines (VT340) and rom_sdram on the SDRAM model
	logic        link, b_reset, ce_osc, hsync_n;
	assign link = `D.link;
	assign b_reset = `D.b_reset;
	assign ce_osc = `D.ce_osc;
	assign hsync_n = `D.hsync_n;
	logic        ld_we = 1'b0, ld_chr = 1'b0, nvr_we = 1'b0, krom_we = 1'b0, ld_wait, ld_done = 1'b0;
	logic [24:0] ld_addr = 25'd0;
	logic [10:0] nvr_addr = 11'd0;
	logic [11:0] krom_addr = 12'd0;
	logic [7:0]  ld_data = 8'd0, nvr_wdata = 8'hFF, krom_data = 8'd0;
	logic        clk_ram = 1'b0, ram_rst_n = 1'b0, sys_rst_n = 1'b0, sd_ready;
	initial begin #1733; forever #5208 clk_ram = ~clk_ram; end
	initial begin repeat (4) @(posedge clk_ram); ram_rst_n <= 1'b1; end
	initial begin repeat (4) @(posedge clk); sys_rst_n <= 1'b1; end
	logic        m_req, m_ack, m_rvalid, chk_busy, chk_valid;
	logic [1:0]  chk_code;
	logic [14:0] m_addr;
	logic [15:0] m_rdata;
	logic        s_req, s_we, s_ack, s_done, s_wb_we;
	logic [23:0] s_addr;
	logic [7:0]  s_n;
	logic [6:0]  s_wb_a, s_rb_a;
	logic [35:0] s_wb_d;
	logic [31:0] s_rb_q;
	logic [12:0] sd_a;
	logic [1:0]  sd_ba;
	logic        sd_ras_n, sd_cas_n, sd_we_n, sd_cs_n, sd_dqml, sd_dqmh, sd_clk, sd_cke;
	wire  [15:0] sd_dq;
	logic [15:0] sd_dq_i;
	longint      sd_nrd, sd_nwr, sd_nref;
	rom_sdram u_mem (
		.clk, .rst_n(sys_rst_n), .ready(sd_ready), .clk_ram, .clk_ck(clk_ram), .rst_ram_n(ram_rst_n),
		.ld_we, .ld_addr, .ld_data, .ld_chr, .ld_wait, .ld_done,
		.kb_we(1'b0), .kb_addr(13'd0), .kb_data(8'h00), .kb_done(1'b0), .kb_sel(1'b0), .kr_busy(), .kr_we(), .kr_addr(), .kr_data(),
		.chk_busy, .chk_valid, .chk_code, .chk_txd(),
		.l_model(3'd5), .l_req(m_req), .l_addr(m_addr), .l_ack(m_ack), .l_rvalid(m_rvalid), .l_rdata(m_rdata),
		.d_req(1'b0), .d_we(1'b0), .d_addr(19'd0), .d_wdata(8'h00), .d_ack(), .d_rdata(),
		.bm_req(s_req), .bm_we(s_we), .bm_addr(s_addr), .bm_n(s_n), .bm_ack(s_ack), .bm_done(s_done),
		.bm_wb_we(s_wb_we), .bm_wb_a(s_wb_a), .bm_wb_d(s_wb_d), .bm_rb_a(s_rb_a), .bm_rb_q(s_rb_q),
		.SDRAM_CLK(sd_clk), .SDRAM_CKE(sd_cke), .SDRAM_A(sd_a), .SDRAM_BA(sd_ba), .SDRAM_DQ(sd_dq),
		.SDRAM_DQML(sd_dqml), .SDRAM_DQMH(sd_dqmh), .SDRAM_nCS(sd_cs_n), .SDRAM_nRAS(sd_ras_n),
		.SDRAM_nCAS(sd_cas_n), .SDRAM_nWE(sd_we_n)
	);
	wire sd_dq_oe = u_mem.u_sd.u_ctrl.dq_oe;
	assign sd_dq = sd_dq_oe ? 16'hzzzz : sd_dq_i;
	sdram_model u_sdr (
		.clk(clk_ram), .period(10416), .cs_n(sd_cs_n), .a(sd_a), .ba(sd_ba), .ras_n(sd_ras_n), .cas_n(sd_cas_n),
		.we_n(sd_we_n), .dqm({sd_dqmh, sd_dqml}), .dq_o(u_mem.u_sd.u_ctrl.dq_out), .dq_oe(sd_dq_oe), .dq_i(sd_dq_i),
		.n_read(sd_nrd), .n_write(sd_nwr), .n_ref(sd_nref)
	);
	logic        ce_pix, hblank, vblank;
	logic [23:0] rgb;
	vt_machines u_vm (
		.clk, .rst_n, .m320(1'b0), .m520(1'b0), .m340(1'b1), .m330(vt330),
		.bm_req(s_req), .bm_we(s_we), .bm_addr(s_addr), .bm_n(s_n), .bm_ack(s_ack), .bm_done(s_done),
		.bm_wb_we(s_wb_we), .bm_wb_a(s_wb_a), .bm_wb_d(s_wb_d), .bm_rb_a(s_rb_a), .bm_rb_q(s_rb_q),
		.d_req(), .d_we(), .d_addr(), .d_wdata(), .d_ack(1'b0), .d_rdata(8'h00),
		.m_req, .m_addr, .m_ack, .m_rvalid, .m_rdata,
		.krom_we, .krom_addr, .krom_data,
		.brom_we(ld_we && ld_addr[18:15] == 4'b0010), .brom_addr(ld_addr[14:0]), .brom_data(ld_data),
		.cfg_ww(1'b1), .cfg_x1_exact(1'b1), .cfg_mono(1'b0),
		.ce_pix, .pix(), .rgb, .hs(), .vs(), .hblank, .vblank,
		.host_rxd(h_rxd), .host_txd(h_txd), .host_cts_n(1'b0), .host_dsr_n(1'b0), .host_cd_n(1'b0), .host_rts_n(), .host_dtr_n(),
		.aux_rxd(1'b1), .aux_txd(), .aux_dsr_n(1'b0), .aux_dtr_n(),
		.c3_rxd(1'b1), .c3_txd(p_txd), .c3_dsr_n(!prn_on), .c3_dtr_n(),
		.host_fmt(), .aux_fmt(), .c3_fmt(p_fmt), .geom(), .noscr(), .sgeom(),
		.kbd_matrix(144'd0), .kbd_lk401(1'b0), .kbd_hold(1'b0), .ps2_key(11'd0), .ps2_mouse(ps2m), .mouse_en(mouse_on), .kbd_leds(), .kbd_beep(),
		.nvr_addr, .nvr_we, .nvr_wdata, .nvr_rdata(), .nvr_wrote(),
		.dbg_fetch(), .dbg_pc(), .dbg_late(), .dbg_hold(), .dbg_hit(), .dbg_miss()
	);
	// code bytes from the line cache against the image
	int n_cbad = 0;
	always_ff @(posedge clk) if (rst_n && u_vm.code_ack && u_vm.code_data !== rom[u_vm.code_addr[17:0]]) begin
		if (n_cbad < 10) $display("code %05X read %02X, ROM %02X", u_vm.code_addr, u_vm.code_data, rom[u_vm.code_addr[17:0]]);
		n_cbad <= n_cbad + 1;
	end
`endif

	// +ppm=<prefix> [+fevery=N]: 800 x 500 frames <prefix>_NNNN.ppm every N frames, <prefix>_end.ppm
	logic [23:0] fbuf [800 * 500];
	int          fx = 0, fy = 0, nfr = 0, fevery = 0;
	string       fpre = "";
	logic        ce_q = 1'b0, hb_q = 1'b1, vb_q = 1'b1;
	initial begin void'($value$plusargs("ppm=%s", fpre)); void'($value$plusargs("fevery=%d", fevery)); end
	task automatic dump(input string fn);
		int f;
		f = $fopen(fn, "wb");
		$fwrite(f, "P6\n800 500\n255\n");
		for (int i = 0; i < 800 * 500; i++) $fwrite(f, "%c%c%c", fbuf[i][23:16], fbuf[i][15:8], fbuf[i][7:0]);
		$fclose(f);
	endtask
	always_ff @(posedge clk) begin
		ce_q <= ce_pix;
		if (ce_q && rst_n) begin
			hb_q <= hblank; vb_q <= vblank;
			if (!hblank && !vblank) begin
				if (fx < 800 && fy < 500) fbuf[fy * 800 + fx] <= rgb;
				fx <= fx + 1;
			end
			if (hblank && !hb_q) begin fx <= 0; if (!vblank) fy <= fy + 1; end
			if (vblank && !vb_q) begin
				fy <= 0; nfr <= nfr + 1;
				if (fpre != "" && fevery > 0 && nfr % fevery == fevery - 1) dump($sformatf("%s_%04d.ppm", fpre, nfr));
			end
		end
	end

	// microseconds since reset
	longint us = 0;
	always_ff @(posedge clk) if (rst_n && `D.us_ce) us <= us + 1;

	// +prnlog=<file>: the printer port as Comm3 delivers it, "<us> <hex>"
	// per byte; the 2641 THR writes as "<us> W <hex>".  DSR is asserted.
	logic       p_valid;
	logic [7:0] p_data;
	vuart u_prn (
		.clk, .rst_n, .on(prn_on), .fmt(p_fmt), .line_tx(p_txd),
		.tx_valid(p_valid), .tx_data(p_data), .tx_brk(),
		.rx_valid(1'b0), .rx_data(8'h00), .rx_ready(), .rx_brk(1'b0), .line_rx()
	);
	longint     p_t0 = 0;
	always_ff @(posedge clk) if (plog != 0) begin
		if (`D.u_acia.wr && `D.u_acia.addr == 2'd0 && `D.u_acia.cr[7:6] != 2'b10 && p_t0 == 0) p_t0 <= us;
		if (p_valid) $fwrite(plog, "%0d %02X\n", us, p_data);
		if (`D.u_acia.wr && `D.u_acia.addr == 2'd0) $fwrite(plog, "%0d W %02X\n", us, `D.u_acia.wdata);
	end

	int tf = 0;
	task automatic ev(input string cpu, input logic [15:0] pc, input string op,
	                  input logic [15:0] a, input logic [15:0] v, input bit w16);
		if (tf == 0) return;
		if (w16) $fwrite(tf, "%0d %s %04X %s %04X %04X\n", us, cpu, pc, op, a, v);
		else     $fwrite(tf, "%0d %s %04X %s %04X %02X\n", us, cpu, pc, op, a, v[7:0]);
	endtask

	// pc of the instruction in execution
	logic [15:0] apc = 16'h0000, bpc = 16'h0000;
	always_ff @(posedge clk) begin
		if (`D.u_a.dbg_fetch) apc <= `D.u_a.dbg_pc;
		if (`D.u_b.dbg_fetch) bpc <= `D.u_b.dbg_pc;
	end
	// B's HSYNC self-test (1340): T0 count at 1364, 61h passes
	always_ff @(posedge clk) if (rst_n && `D.u_b.dbg_fetch && `D.u_b.dbg_pc == 16'h1364)
		$display("B HSYNC test: TL0 %02X TH0 %02X at %0d us%s", `D.u_b.u_tmr.tl0, `D.u_b.u_tmr.th0, us,
			{`D.u_b.u_tmr.th0, `D.u_b.u_tmr.tl0} == 16'h0061 ? "" : " (hangs)");
	// +pclog=FILE +pct0=US +pct1=US: "us cpu pc" per opcode fetch in the window
	int pcf = 0;
	longint pct0 = 0, pct1 = 0;
	always_ff @(posedge clk) if (pcf != 0 && us >= pct0 && us < pct1) begin
		if (`D.u_a.dbg_fetch) $fwrite(pcf, "%0d A %04X\n", us, `D.u_a.dbg_pc);
		if (`D.u_b.dbg_fetch) $fwrite(pcf, "%0d B %04X\n", us, `D.u_b.dbg_pc);
	end
	// byte in A's transmitter: logged (KT) and given to the LK201 when sent, as the model
	logic [7:0] a_tx;
	always_ff @(posedge clk) if (`D.u_a.sfr_we && `D.u_a.sfr_waddr == 8'h99) a_tx <= `D.u_a.sfr_wdata;
	wire a_sent = `D.u_a.u_uart.ti_set;

	// A I/O, SBUF writes, port latches, B reset
	logic [7:0] ap1 = 8'hFF, ap3 = 8'hFF, bp1 = 8'hFF, bp3 = 8'hFF;
	logic       brs = 1'b1, lw = 1'b1;
	always_ff @(posedge clk) if (rst_n) begin
		if (`D.a_ioack)
			ev("A", apc, `D.a_xwr ? "XW" : "XR", `D.a_xaddr, {8'h00, `D.a_xwr ? `D.a_xdout : `D.a_xdin}, 1'b0);
		if (a_sent) ev("A", apc, "KT", 16'h0000, {8'h00, a_tx}, 1'b0);
		if (`D.u_a.p1 != ap1) begin ap1 <= `D.u_a.p1; ev("A", apc, "PW", 16'h0090, {8'h00, `D.u_a.p1}, 1'b0); end
		if (`D.u_a.p3 != ap3) begin ap3 <= `D.u_a.p3; ev("A", apc, "PW", 16'h00B0, {8'h00, `D.u_a.p3}, 1'b0); end
		if (b_reset != brs) begin brs <= b_reset; ev("A", apc, "RS", 16'h0000, {15'd0, b_reset}, 1'b0); end
		if (!b_reset && `D.u_b.p1 != bp1) begin bp1 <= `D.u_b.p1; ev("B", bpc, "PW", 16'h0090, {8'h00, `D.u_b.p1}, 1'b0); end
		if (!b_reset && `D.u_b.p3 != bp3) begin bp3 <= `D.u_b.p3; ev("B", bpc, "PW", 16'h00B0, {8'h00, `D.u_b.p3}, 1'b0); end
		if (b_reset) begin bp1 <= 8'hFF; bp3 <= 8'hFF; end
		if (link != lw) begin lw <= link; ev("-", 16'h0000, "LW", 16'h0000, {15'd0, link}, 1'b0); end
	end

	// B I/O
	wire [7:0] ba = `D.b_xaddr[7:0];
	always_ff @(posedge clk) if (rst_n && `D.b_iofire) begin
		if (ba[7:6] == 2'b00 && `D.b_xwr)
			ev("B", bpc, "AW", {10'd0, ba[5:0]}, {`D.b_p1_o, `D.b_xdout}, 1'b1);
		else if (ba[7:6] != 2'b00 && `D.b_xwr)
			ev("B", bpc, ba == 8'h72 ? "CW" : ba[7:6] == 2'b10 ? "MW" : "XW", {8'hF0, ba}, {8'h00, `D.b_xdout}, 1'b0);
	end
	// B XR with the data returned (one clock later)
	always_ff @(posedge clk) if (rst_n && `D.b_ioack && `D.b_xrd) begin
		if (ba[7:6] == 2'b00) ev("B", bpc, "AR", {10'd0, ba[5:0]}, {`D.hold_hi, `D.b_iod}, 1'b1);
		else ev("B", bpc, "XR", {8'hF0, ba}, {8'h00, `D.b_iod}, 1'b0);
	end

	// ------------------------------------------------------------ LK201
`ifndef SYS
	lk201 u_kbd (
		.clk, .ce(1'b1), .rst_n, .osc_ce(kb_ce && !`D.freeze), .rom_we(krom_we), .rom_addr(krom_addr), .rom_data(krom_data),
		.lk401(1'b0), .matrix(144'd0), .rxd(kbd_txd), .txd(kbd_rxd), .leds(), .beep()
	);
`endif
	always_ff @(posedge clk) if (rst_n && `D.u_a.u_uart.ri_set)
		ev("-", 16'h0000, "KR", 16'h0000, {8'h00, `D.u_a.u_uart.rx_data}, 1'b0);

	// ------------------------------------------------ locator test
	// B's locator line: LT bytes sent (SBUF write), LR bytes received (RI)
	logic [7:0] b_tx;
	int         n_poll = 0, n_test = 0;
	longint     t_test = 0;
	always_ff @(posedge clk) if (rst_n && !b_reset && `D.u_b.sfr_we && `D.u_b.sfr_waddr == 8'h99) begin
		ev("B", bpc, "LT", 16'h0000, {8'h00, `D.u_b.sfr_wdata}, 1'b0);
		$display("%0d us locator tx %02X", us, `D.u_b.sfr_wdata);
		if (`D.u_b.sfr_wdata == 8'h50) n_poll <= n_poll + 1;
		if (`D.u_b.sfr_wdata == 8'h54) begin n_test <= n_test + 1; if (n_test == 0) t_test <= us; end
	end
	always_ff @(posedge clk) if (rst_n && !b_reset && `D.u_b.u_uart.ri_set) begin
		ev("-", 16'h0000, "LR", 16'h0000, {8'h00, `D.u_b.u_uart.rx_data}, 1'b0);
		$display("%0d us locator rx %02X", us, `D.u_b.u_uart.rx_data);
	end

	// Comm1 at 19200 baud, 8N1; time runs with the CPUs (+instant)
	localparam int HBIT = 4514;
	task automatic hwait(input int n);
		int k = 0;
		while (k < n) begin @(posedge clk); if (!`D.freeze) k++; end
	endtask
	task automatic host_send(input logic [7:0] v);
		h_rxd <= 1'b0; hwait(HBIT);
		for (int i = 0; i < 8; i++) begin h_rxd <= v[i]; hwait(HBIT); end
		h_rxd <= 1'b1; hwait(HBIT);
	endtask
	logic [7:0] hq [$];
	bit         h_on = 1'b0, h_xoff = 1'b0, h_xon = 1'b0;
	int         hlog = 0;
	// +hostfile=<file> [+hostat=<ms>]: the file on Comm1 back to back (from
	// the terminal's first XON without +hostat, or +hostprn=<ms> after the
	// printer's first write; bytes before that XON overrun), held after the
	// terminal's XOFF until XON; FFh n waits n ms.  +hostlog=<file>:
	// "<us> RX <hex>" per byte sent, "<us> TX <hex>" per byte received.
	initial begin
		string fn, hf;
		longint at;
		int f, c;
		if ($value$plusargs("hostlog=%s", fn)) hlog = $fopen(fn, "w");
		if ($value$plusargs("hostfile=%s", hf)) begin
			f = $fopen(hf, "rb");
			if (f == 0) $fatal(1, "+hostfile %s", hf);
			if ($value$plusargs("hostat=%d", at)) wait (us >= at * 1000);
			else if ($value$plusargs("hostprn=%d", at)) begin
				wait (p_t0 > 0);
				wait (us >= p_t0 + at * 1000);
			end
			else wait (h_xon);
			$display("%0d us: host file starts", us);
			for (c = $fgetc(f); c >= 0; c = $fgetc(f)) begin
				while (h_xoff) @(posedge clk);
				if (c == 255) begin
					longint t;
					c = $fgetc(f);
					t = us + longint'(c) * 1000;
					while (us < t) @(posedge clk);
					continue;
				end
				if (hlog != 0) $fwrite(hlog, "%0d RX %02X\n", us, c[7:0]);
				host_send(c[7:0]);
			end
			$display("%0d us: host file sent", us);
		end
	end
	initial forever begin
		logic [7:0] v;
		@(negedge h_txd);
		hwait(HBIT / 2);
		if (h_txd == 1'b0) begin
			for (int i = 0; i < 8; i++) begin hwait(HBIT); v[i] = h_txd; end
			hwait(HBIT);
			ev("-", 16'h0000, "HT", 16'h0000, {8'h00, v}, 1'b0);
			if (hlog != 0) $fwrite(hlog, "%0d TX %02X%s\n", us, v, h_txd ? "" : " FE");
			if (v == 8'h13) h_xoff = 1'b1;
			if (v == 8'h11) begin h_xoff = 1'b0; h_xon = 1'b1; end
			if (h_on) begin
				hq.push_back(v);
				$display("%0d us comm1 tx %02X", us, v);
			end
		end
	end
	task automatic mouse_mv(input int dx, input int dy, input logic [2:0] lmr);
		logic [8:0] x, y;
		x = 9'(dx); y = 9'(dy);
		ps2m <= {!ps2m[24], y[7:0], x[7:0], 2'b00, y[8], x[8], 1'b1, lmr[1], lmr[0], lmr[2]};
		@(posedge clk);
	endtask
	// wait for n more polls, up to ms (machine time)
	task automatic polls(input int n, input int ms, output bit ok);
		int     p0;
		longint lim;
		p0 = n_poll; lim = us + longint'(ms) * 1000;
		while (n_poll < p0 + n && us < lim) @(posedge clk);
		ok = n_poll >= p0 + n;
	endtask
	bit     lt_done = 1'b0;
	longint hostms = 0;
	initial if ($test$plusargs("loctest")) begin
		automatic string  want = {8'h1B, "[241~[140,20]", 8'h0D}, got = "";
		automatic string  req = {8'h1B, "PpR(P(I))", 8'h1B, "\\"};
		automatic bit     ok;
		automatic longint lim;
		// after the power-up locator test (B's first T) and 350 ms, as the
		// model's 16.85 s and 17.2 s, unless +hostms
		if (!$value$plusargs("hostms=%d", hostms)) begin
			wait (n_test > 0);
			hostms = (t_test + 350000) / 1000;
		end
		wait (us >= hostms * 1000);
		h_on = 1'b1;
		foreach (req[i]) host_send(req[i]);
		$display("loctest: host request sent at %0d us", us);
		polls(1, 2500, ok);
		if (!ok) begin
			$display("loctest: FAIL no locator poll in 2.5 s (mouse %0s)", mouse_on ? "on" : "off");
			lt_done = 1'b1;
		end else begin
			$display("loctest: B polls the mouse from %0d us", us);
			// the firmware drops the first report of a graphics input: move
			// once it has had a few
			polls(4, 200, ok);
			mouse_mv(200, -30, 3'b000);       // right 200, down 30 (PS/2 up is +)
			polls(2, 200, ok);
			mouse_mv(-60, 10, 3'b000);        // left 60, up 10
			polls(3, 200, ok);
			mouse_mv(0, 0, 3'b100);           // left button
			polls(2, 200, ok);
			mouse_mv(0, 0, 3'b000);
			lim = us + 1500000;
			while (hq.size() < want.len() && us < lim) @(posedge clk);
			foreach (hq[i]) got = {got, string'(hq[i])};
			if (got == want) $display("loctest: PASS report ESC [241~[140,20] CR");
			else begin
				$write("loctest: FAIL comm1 sent %0d bytes:", hq.size());
				foreach (hq[i]) $write(" %02X", hq[i]);
				$display("");
			end
			lt_done = 1'b1;
		end
	end

	logic [7:0] krom [4096];
	logic [7:0] nvimg [512];
	// ------------------------------------------------ Adder read replay
	localparam int ARWIN = 4096;
	logic [15:0] ar_pc [$];
	logic [5:0]  ar_reg [$];
	logic [15:0] ar_val [$];
	int          ar_p = 0;
	bit          ar_on = 1'b0;
	int          ar_miss = 0;
	int          ar_only = -1;          // +arreg=<hex>: replay this register only
	always @(negedge clk) if (rst_n && ar_on && `D.b_ioack && `D.b_xrd && `D.freeze &&
	                          (ar_only < 0 || int'(ba[5:0]) == ar_only)) begin
		automatic int k = -1;
		for (int i = ar_p; i < ar_pc.size() && i < ar_p + ARWIN; i++)
			if (ar_pc[i] == bpc && ar_reg[i] == ba[5:0]) begin k = i; break; end
		if (k >= 0 && ar_val[k] != {`D.hold_hi, `D.b_iod} && ar_miss < 20) begin
			ar_miss++;
			$display("arref: %0d us B %04X AR %02X model %04X bench %04X", us, bpc, ba[5:0],
				ar_val[k], {`D.hold_hi, `D.b_iod});
		end
		if (k >= 0) begin
			`D.b_iod <= ar_val[k][7:0];
			`D.hold_hi <= ar_val[k][15:8];
			ar_p = k + 1;
		end
	end
	string fn;
	longint ms_end, ms;
	initial begin
		if (!$value$plusargs("rom=%s", fn)) $fatal(1, "+rom=");
		$readmemh(fn, rom);
		if (!$value$plusargs("krom=%s", fn)) $fatal(1, "+krom=");
		$readmemh(fn, krom);
		for (int i = 0; i < 512; i++) nvimg[i] = 8'hFF;
		if ($value$plusargs("nvr=%s", fn)) $readmemh(fn, nvimg);
		if ($value$plusargs("arref=%s", fn)) begin
			automatic int fd = $fopen(fn, "r");
			automatic logic [15:0] p, v;
			automatic logic [7:0] r;
			void'($value$plusargs("arreg=%h", ar_only));
			while ($fscanf(fd, "%h %h %h", p, r, v) == 3) begin
				if (ar_only >= 0 && int'(r[5:0]) != ar_only) continue;
				ar_pc.push_back(p); ar_reg.push_back(r[5:0]); ar_val.push_back(v);
			end
			$fclose(fd);
			ar_on = 1'b1;
			if (ar_only >= 0) $display("arref: register %02X only", ar_only);
			$display("arref: %0d reads", ar_pc.size());
		end
`ifdef SYS
		// firmware through the loader (character ROM to the bitmap), self-check, LK201 ROM, NVR
		wait (sd_ready);
		@(posedge clk);
		for (int i = 0; i < 196608; i++) begin
			ld_we <= 1'b1; ld_addr <= {3'd5, 3'b000, 19'(i)}; ld_data <= rom[i]; ld_chr <= i >= 'h28000;
			@(posedge clk); ld_we <= 1'b0;
			@(posedge clk);
			while (ld_wait) @(posedge clk);
		end
		ld_done <= 1'b1; @(posedge clk); ld_done <= 1'b0; @(posedge clk);
		while (chk_busy) @(posedge clk);
		$display("sdram check: code %0d (0 = ok)", chk_code);
		for (int i = 0; i < 4096; i++) begin
			krom_we <= 1'b1; krom_addr <= 12'(i); krom_data <= krom[i];
			nvr_we <= i < 512; nvr_addr <= 11'(i[8:0]); nvr_wdata <= nvimg[i[8:0]];
			@(posedge clk);
		end
		krom_we <= 1'b0; nvr_we <= 1'b0;
`else
		for (int i = 0; i < (1 << 20); i++) bmem[i] = 32'h0;
		for (int y = 0; y < 1024; y++)
			for (int xb = 0; xb < 128; xb++)
				bmem[{13'h1000 + 13'(y), 7'(xb)}] = {24'h0, rom[18'h28000 + 18'(y * 32 + (xb & 31))]};
		// downloads while in reset: character ROM tap, NVR host port, LK201 ROM
		@(posedge clk);
		for (int i = 0; i < 32768; i++) begin
			ld_we <= 1'b1; ld_addr <= 18'h28000 + 18'(i); ld_data <= rom[18'h28000 + 18'(i)];
			nvr_we <= i < 512; nvr_addr <= 9'(i); nvr_wdata <= nvimg[i[8:0]];
			krom_we <= i < 4096; krom_addr <= 12'(i); krom_data <= krom[i[11:0]];
			@(posedge clk);
		end
		ld_we <= 1'b0; nvr_we <= 1'b0; krom_we <= 1'b0;
`endif
		if (!$value$plusargs("ms=%d", ms_end)) ms_end = 3000;
		if ($value$plusargs("trace=%s", tfn)) tf = $fopen(tfn, "w");
		if ($value$plusargs("pclog=%s", fn)) pcf = $fopen(fn, "w");
		void'($value$plusargs("pct0=%d", pct0));
		void'($value$plusargs("pct1=%d", pct1));
		repeat (300) @(posedge clk);
		rst_n <= 1'b1;
		for (ms = 1; ms <= ms_end && !lt_done; ms++) begin
			repeat (86667) @(posedge clk);
			// +split=<ms>: unplugged here, the mouse kept in the copy
			if (split_ms > 0 && ms == split_ms) begin
				if (snap_split(snapd)) begin
					if (tf != 0) begin $fclose(tf); tf = $fopen({tfn, ".mouse"}, "w"); end
					$display("split at %0d ms: mouse kept", ms);
				end else begin
					mouse_on <= 1'b0;
					$display("split at %0d ms: mouse unplugged", ms);
				end
			end
			if (ms % 100 == 0) begin
				$display("ms %0d us %0d A %04X B %04X%s", ms, us, apc, bpc, b_reset ? " (reset)" : "");
				if (tf != 0) $fflush(tf);
				if (plog != 0) $fflush(plog);
			end
			// +snapevery=<ms> +snapdir=<dir>: window end (snapfork.cpp)
			if (snap_ms > 0 && ms % snap_ms == 0 && ms < ms_end) begin
				if (tf != 0) $fflush(tf);
				snap_fork(snapd, longint'(ms));
			end
		end
		if (tf != 0) $fclose(tf);
		if (plog != 0) $fclose(plog);
		if (fpre != "") dump({fpre, "_end.ppm"});
`ifdef SYS
		$display("frames %0d, code mismatches %0d, sdram %0d reads %0d writes %0d refreshes", nfr, n_cbad, sd_nrd, sd_nwr, sd_nref);
`endif
		snap_end();
		$finish;
	end
	import "DPI-C" function void snap_fork(input string dir, input longint at_ms);
	import "DPI-C" function void snap_end();
	import "DPI-C" function int snap_split(input string dir);
	int snap_ms = 0, split_ms = 0;
	string tfn;
	string snapd = ".";
	initial begin
		void'($value$plusargs("snapevery=%d", snap_ms));
		void'($value$plusargs("snapdir=%s", snapd));
		void'($value$plusargs("split=%d", split_ms));
	end
endmodule
