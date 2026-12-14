// The terminal machines and the parts they share: firmware line cache,
// block-RAM pool, ER5911 NVR and LK201 / LK401 keyboard.  m320 / m520 / m340 pick
// the machine (VT420 when none; m330 with m340 = the VT330 strap); the
// others are held in reset and their outputs are not used.  The selects must only change while rst_n is low.
`default_nettype none

module vt_machines #(
	parameter int CACHE_IW = 8,       // ROM cache: 2^CACHE_IW lines of 16 bytes
	parameter int VA0 = 114,
	parameter int NVR_BUSY_CLKS = 346667
) (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        m320,
	input  logic        m520,
	input  logic        m525,       // with m520: VT525 (colour)
	input  logic        m510,       // with m520: VT510
	input  logic        m340,
	input  logic        m330,

	// VT340 bitmap (vt_sdram bitmap port)
	output logic        bm_req,
	output logic        bm_we,
	output logic [23:0] bm_addr,
	output logic [7:0]  bm_n,
	input  logic        bm_ack,
	input  logic        bm_done,
	output logic        bm_wb_we,
	output logic [6:0]  bm_wb_a,
	output logic [35:0] bm_wb_d,
	output logic [6:0]  bm_rb_a,
	input  logic [31:0] bm_rb_q,

	// VT520 DRAM (SDRAM)
	output logic        d_req,
	output logic        d_we,
	output logic [19:0] d_addr,
	output logic [7:0]  d_wdata,
	input  logic        d_ack,
	input  logic [7:0]  d_rdata,

	// firmware ROM lines: {slot, bank, addr[15:4]}
	output logic        m_req,
	output logic [14:0] m_addr,
	input  logic        m_ack,
	input  logic        m_rvalid,
	input  logic [15:0] m_rdata,

	// LK201 ROM loading
	input  logic        krom_we,
	input  logic [11:0] krom_addr,
	input  logic [7:0]  krom_data,

	// VT340 CPU B ROM (e3, image 10000h-17FFFh) loading
	input  logic        brom_we,
	input  logic [14:0] brom_addr,
	input  logic [7:0]  brom_data,

	input  logic        cfg_ww,
	input  logic        cfg_x1_exact,
	input  logic        cfg_mono,       // VT340: monochrome monitor

	output logic        ce_pix,
	output logic [1:0]  pix,
	output logic [23:0] rgb,            // VT525 RAMDAC, VT340 colour map
	output logic        hs,
	output logic        vs,
	output logic        hblank,
	output logic        vblank,
	output logic        tall,           // VT510 13-line rows: lines 547/456 taller on the tube

	input  logic        host_rxd,
	output logic        host_txd,
	input  logic        host_cts_n,
	input  logic        host_dsr_n,
	input  logic        host_cd_n,
	output logic        host_rts_n,
	output logic        host_dtr_n,
	input  logic        aux_rxd,
	output logic        aux_txd,
	input  logic        aux_dsr_n,
	output logic        aux_dtr_n,
	input  logic        c3_rxd,         // Comm3 (VT520)
	output logic        c3_txd,
	input  logic        c3_dsr_n,
	output logic        c3_dtr_n,
	output logic [6:0]  host_fmt,
	output logic [6:0]  aux_fmt,
	output logic [6:0]  c3_fmt,
	output logic [95:0] geom,           // {rows, columns} per comm port, 0 = unknown
	output logic [2:0]  noscr,          // comm port without a session (printer port)
	output logic [383:0] sgeom,         // TD/SMP sessions by wire ID, 4 x 32 bits per port

	input  logic [143:0] kbd_matrix,
	input  logic        kbd_lk401,      // LK401 board; the keyboard restarts when it changes
	input  logic        kbd_hold,       // keyboard held in reset (its ROM being written)
	input  logic [10:0] ps2_key,        // hps_io, VT520 keyboard
	input  logic [24:0] ps2_mouse,      // hps_io, VT340 locator
	input  logic        mouse_en,       // VT340: VSXXX mouse plugged in
	output logic [3:0]  kbd_leds,
	output logic [2:0]  pc_leds,        // VT520 keyboard: Caps, Num, Scroll
	output logic [3:0]  kbd_beep,
	output logic [15:0] snd5xx,         // VT5xx tone generator, signed

	input  logic [10:0] nvr_addr,       // VT420: [6:0], VT340: [8:0]
	input  logic        nvr_we,
	input  logic [7:0]  nvr_wdata,
	output logic [7:0]  nvr_rdata,
	output logic        nvr_wrote,

	output logic        dbg_fetch,
	output logic [16:0] dbg_pc,
	output logic        dbg_late,
	output logic        dbg_hold,
	output logic        dbg_hit,
	output logic        dbg_miss
);
	wire rst420_n = rst_n && !m320 && !m520 && !m340;
	wire rst340_n = rst_n && m340;
	wire rst520_n = rst_n && m520;
	wire rst320_n = rst_n && m320;

	// ------------------------------------------------------ shared parts
	logic        code_req, code_ack;
	logic [18:0] code_addr;
	logic [7:0]  code_data;
	rom_cache #(.AW(19), .IW(CACHE_IW)) u_cache (
		.clk, .rst_n,
		.c_req(code_req), .c_addr(code_addr), .c_ack(code_ack), .c_data(code_data),
		.m_req, .m_addr, .m_ack, .m_rvalid, .m_rdata,
		.dbg_hit, .dbg_miss
	);

	logic [16:0] pool_a, pool_b;
	logic        pool_we;
	logic [7:0]  pool_d, pool_qa, pool_qb;
	bram_pool #(.WORDS(98304)) u_pool (
		.clk, .a_addr(pool_a), .a_we(pool_we), .a_d(pool_d), .a_q(pool_qa), .b_addr(pool_b), .b_q(pool_qb)
	);

	logic nvr_cs, nvr_sk, nvr_di, nvr_do, nvr_rdy, nvr_wrote_a, nvr_wrote_e;
	logic [7:0] nvr_rdata_a, nvr_rdata_e;
	logic [7:0] nvr_rdata_v;
	logic       nvr_wrote_v;
	assign nvr_rdata = m520 ? nvr_rdata_e : m340 ? nvr_rdata_v : nvr_rdata_a;
	assign nvr_wrote = m520 ? nvr_wrote_e : m340 ? nvr_wrote_v : nvr_wrote_a;
	er5911 #(.BUSY_CLKS(NVR_BUSY_CLKS)) u_nvr (
		.clk, .rst_n, .cs(nvr_cs), .sk(nvr_sk), .di(nvr_di), .dout(nvr_do), .rdy(nvr_rdy), .wrote(nvr_wrote_a),
		.h_addr(nvr_addr[6:0]), .h_we(nvr_we && !m520 && !m340), .h_wdata(nvr_wdata), .h_rdata(nvr_rdata_a)
	);

	// LK201 crystal 7.3728 MHz = 1427254 / 2^24 of 86.6667 MHz
	logic [23:0] nco_kb;
	wire  [24:0] kb_sum = {1'b0, nco_kb} + 25'd1427254;
	always_ff @(posedge clk) begin
		if (!rst_n) nco_kb <= 24'd0;
		else nco_kb <= kb_sum[23:0];
	end
	// Justification: (reg-a) kbd_lk401 last clock; a change holds the keyboard in reset.
	logic kb401_q;
	always_ff @(posedge clk) kb401_q <= kbd_lk401;
	wire  rstkb_n = rst_n && !kbd_hold && kbd_lk401 == kb401_q;
	logic k_rxd, kbd_txd;
	lk201 u_kbd (
		.clk, .ce(1'b1), .rst_n(rstkb_n), .osc_ce(kb_sum[24]), .lk401(kb401_q), .rom_we(krom_we), .rom_addr(krom_addr), .rom_data(krom_data),
		.matrix(kbd_matrix), .rxd(k_rxd), .txd(kbd_txd), .leds(kbd_leds), .beep(kbd_beep)
	);

	// ------------------------------------------------------------ VT420
	logic        a_creq, a_we, a_cs, a_sk, a_di, a_ktx, a_ce, a_fetch, a_hold, a_late;
	logic [18:0] a_caddr;
	logic [16:0] a_pa, a_pb, a_pc;
	logic [7:0]  a_pd;
	logic        a_cepix, a_hs, a_vs, a_hb, a_vb, a_htx, a_rts, a_dtr, a_atx, a_adtr;
	logic [1:0]  a_pix;
	logic [6:0]  a_hfmt, a_afmt;
	logic [63:0] a_geom;
	logic [1:0]  a_noscr;
	logic [127:0] a_sgeom;
	vt420_core #(.VA0(VA0)) u_vt420 (
		.clk, .rst_n(rst420_n),
		.c_req(a_creq), .c_addr(a_caddr), .c_ack(code_ack && !m320 && !m520 && !m340), .c_data(code_data),
		.pool_a(a_pa), .pool_we(a_we), .pool_d(a_pd), .pool_q(pool_qa), .pool_b(a_pb), .vram_qb(pool_qb),
		.cfg_ww, .cfg_x1_exact,
		.ce_pix(a_cepix), .pix(a_pix), .hs(a_hs), .vs(a_vs), .hblank(a_hb), .vblank(a_vb),
		.host_rxd, .host_txd(a_htx), .host_cts_n, .host_dsr_n, .host_cd_n, .host_rts_n(a_rts), .host_dtr_n(a_dtr),
		.aux_rxd, .aux_txd(a_atx), .aux_dsr_n, .aux_dtr_n(a_adtr), .host_fmt(a_hfmt), .aux_fmt(a_afmt), .geom(a_geom), .noscr(a_noscr), .sgeom(a_sgeom),
		.kbd_rxd(kbd_txd), .kbd_txd(a_ktx),
		.nvr_cs(a_cs), .nvr_sk(a_sk), .nvr_di(a_di), .nvr_do, .nvr_rdy,
		.ce_cpu(a_ce), .dbg_fetch(a_fetch), .dbg_pc(a_pc), .dbg_late(a_late), .dbg_hold(a_hold)
	);

	// ------------------------------------------------------------ VT320
	logic        b_creq, b_we, b_cs, b_sk, b_di, b_ktx, b_ce, b_fetch, b_hold;
	logic [15:0] b_caddr, b_pc;
	logic [13:0] b_pa, b_pb;
	logic [7:0]  b_pd;
	logic        b_cepix, b_hs, b_vs, b_hb, b_vb, b_htx, b_rts, b_dtr, b_atx, b_adtr;
	logic [1:0]  b_pix;
	logic [6:0]  b_hfmt, b_afmt;
	logic [63:0] b_geom;
	vt320_core u_vt320 (
		.clk, .rst_n(rst320_n),
		.code_req(b_creq), .code_addr(b_caddr), .code_ack(code_ack && m320), .code_data,
		.pool_a(b_pa), .pool_we(b_we), .pool_d(b_pd), .pool_q(pool_qa), .vb_addr(b_pb), .vb_q(pool_qb),
		.cfg_x1_exact,
		.ce_pix(b_cepix), .pix(b_pix), .hs(b_hs), .vs(b_vs), .hblank(b_hb), .vblank(b_vb),
		.host_rxd, .host_txd(b_htx), .host_cts_n, .host_dsr_n, .host_cd_n, .host_rts_n(b_rts), .host_dtr_n(b_dtr),
		.aux_rxd, .aux_txd(b_atx), .aux_dsr_n, .aux_dtr_n(b_adtr), .host_fmt(b_hfmt), .aux_fmt(b_afmt), .geom(b_geom),
		.kbd_rxd(kbd_txd), .kbd_txd(b_ktx),
		.nvr_cs(b_cs), .nvr_sk(b_sk), .nvr_di(b_di), .nvr_do, .nvr_rdy,
		.ce_cpu(b_ce), .dbg_fetch(b_fetch), .dbg_pc(b_pc), .dbg_hold(b_hold)
	);

	// ------------------------------------------------------------ VT520
	// NVR: the shell's host port, 2 KB.
	logic        e_creq, e_ce, e_fetch, e_hold, e_cepix, e_hs, e_vs, e_hb, e_vb, e_tall;
	logic [18:0] e_caddr, e_pc;
	logic [1:0]  e_pix;
	logic [2:0]  e_txd, e_rts, e_dtr;
	logic [20:0] e_fmt;
	logic [95:0] e_geom;
	logic [2:0]  e_noscr;
	logic [383:0] e_sgeom;
	logic [17:0] e_rgb;
	logic [16:0] e_pa, e_pb;
	logic        e_we;
	logic [7:0]  e_pd;
	logic       k3_stb, k3_make;
	logic [7:0] k3_code;
	ps2_set3 u_set3 (
		.clk, .rst_n(rst520_n), .ps2_key, .key_stb(k3_stb), .key_code(k3_code), .key_make(k3_make)
	);
	vt520_core u_vt520 (
		.clk, .rst_n(rst520_n),
		.vt525(m525), .vt510(m510), .c_req(e_creq), .c_addr(e_caddr), .c_ack(code_ack && m520), .c_data(code_data),
		.d_req, .d_we, .d_addr, .d_wdata, .d_ack, .d_rdata,
		.nvr_addr, .nvr_we(nvr_we && m520), .nvr_wdata, .nvr_rdata(nvr_rdata_e), .nvr_wrote(nvr_wrote_e),
		.com_txd(e_txd), .com_rxd({c3_rxd, aux_rxd, host_rxd}), .com_rts_n(e_rts), .com_dtr_n(e_dtr),
		.com_cts_n({1'b0, 1'b0, host_cts_n}), .com_dsr_n({c3_dsr_n, aux_dsr_n, host_dsr_n}),
		.com_dcd_n({1'b0, 1'b0, host_cd_n}), .com_ri_n(3'b111), .com_fmt(e_fmt),
		.key_stb(k3_stb), .key_code(k3_code), .key_make(k3_make), .kbd_leds({pc_leds[0], pc_leds[1], pc_leds[2]}),
		.pool_a(e_pa), .pool_we(e_we), .pool_d(e_pd), .pool_b(e_pb), .pool_qb(pool_qb),
		.ce_pix(e_cepix), .pix(e_pix), .rgb(e_rgb), .hs(e_hs), .vs(e_vs), .hblank(e_hb), .vblank(e_vb), .tall(e_tall), .geom(e_geom), .noscr(e_noscr), .sgeom(e_sgeom),
		.snd(snd5xx),
		.ce_cpu(e_ce), .dbg_fetch(e_fetch), .dbg_pc(e_pc), .dbg_hold(e_hold),
		.dbg_reg(), .dbg_reg_wr(), .dbg_reg_a(), .dbg_reg_d()
	);

	// ------------------------------------------------------------ VT340
	// Both CPUs' code through the line cache: the owner changes when its
	// fetch is acked (to the other CPU if it waits) or while it has none.
	// Comm1 = 2681 A, Comm2 = 2681 B (DEC-423 or 232 DTR), Comm3 = printer.
	logic        v_careq, v_cbreq, v_cown, v_ktx, v_ce, v_cepix, v_hs_n, v_vs_n, v_hb, v_vb;
	logic        v_htx, v_atx, v_ptx, v_pdtr, v_vreq, v_vack, v_breq, v_bwe, v_back, v_we;
	logic [17:0] v_caddr, v_cbaddr;
	logic [16:0] v_pa;
	logic [7:0]  v_pd, v_op, v_r, v_g, v_b;
	logic [6:0]  v_hfmt, v_afmt, v_pfmt;
	logic [19:0] v_vaddr, v_baddr;
	logic [31:0] v_vdata, v_bwdata, v_brdata;
	// CPU B's e3 from its own block RAM, the rest through the line cache
	(* ramstyle = "M10K, no_rw_check" *) logic [7:0] brom [32768];
	logic [7:0] brom_q;
	logic       bl_rd, bl_ack;
	wire  b_loc = v_cbaddr[17:15] == 3'b010;
	wire  v_cbreq_c = v_cbreq && !b_loc;
	always_ff @(posedge clk) begin
		if (brom_we) brom[brom_addr] <= brom_data;
		brom_q <= brom[v_cbaddr[14:0]];
	end
	always_ff @(posedge clk) begin
		if (!rst340_n) begin
			bl_rd <= 1'b0; bl_ack <= 1'b0;
		end else begin
			bl_rd <= v_cbreq && b_loc && !bl_rd && !bl_ack;
			bl_ack <= bl_rd;
		end
	end
	wire v_creq = v_cown ? v_cbreq_c : v_careq;
	wire v_coth = v_cown ? v_careq : v_cbreq_c;
	always_ff @(posedge clk) begin
		if (!rst340_n) v_cown <= 1'b0;
		else if (code_ack ? v_coth : !v_creq && v_coth) v_cown <= !v_cown;
	end
	// 2681 X1 3.6864 MHz = 713627 / 2^24 of 86.6667 MHz
	logic [23:0] nco_x1;
	wire  [24:0] x1_sum = {1'b0, nco_x1} + 25'd713627;
	always_ff @(posedge clk) begin
		if (!rst340_n) nco_x1 <= 24'd0;
		else nco_x1 <= x1_sum[23:0];
	end
	vt340_core #(.TVIDSTA_MODE(2)) u_vt340 (
		.clk, .rst_n(rst340_n),
		.ca_req(v_careq), .ca_addr(v_caddr), .ca_ack(code_ack && m340 && !v_cown), .ca_data(code_data),
		.cb_req(v_cbreq), .cb_addr(v_cbaddr), .cb_ack(b_loc ? bl_ack : code_ack && m340 && v_cown),
		.cb_data(bl_ack ? brom_q : code_data),
		.pool_a(v_pa), .pool_we(v_we), .pool_d(v_pd), .pool_qa,
		.kbd_rxd(kbd_txd), .kbd_txd(v_ktx),
		.loc_rxd(m_txd), .loc_txd(v_ltx),
		.x1_ce(x1_sum[24]), .du_rxd_a(host_rxd), .du_txd_a(v_htx), .du_rxd_b(aux_rxd), .du_txd_b(v_atx),
		.ip_n({aux_dsr_n, aux_dsr_n, host_cd_n, 1'b0, host_dsr_n, host_cts_n}), .op(v_op),
		.fmt_a(v_hfmt), .fmt_b(v_afmt),
		.prt_rxd(c3_rxd), .prt_txd(v_ptx), .prt_dsr_n(c3_dsr_n), .prt_dtr_n(v_pdtr), .prt_rts_n(), .prt_fmt(v_pfmt),
		.nvr_addr(nvr_addr[8:0]), .nvr_we(nvr_we && m340), .nvr_wdata, .nvr_rdata(nvr_rdata_v), .nvr_wrote(nvr_wrote_v),
		.ld_we(1'b0), .ld_addr(18'd0), .ld_data(8'h00),
		.vt330(m330), .mono(cfg_mono), .vid_r(v_r), .vid_g(v_g), .vid_b(v_b), .ce_osc(v_ce), .ce_pix(v_cepix),
		.hsync_n(v_hs_n), .vsync_n(v_vs_n), .hblank(v_hb), .vblank(v_vb), .dot(), .scan(),
		.vid_req(v_vreq), .vid_addr(v_vaddr), .vid_rdata(v_vdata), .vid_ack(v_vack),
		.bm_req(v_breq), .bm_we(v_bwe), .bm_addr(v_baddr), .bm_wdata(v_bwdata), .bm_rdata(v_brdata), .bm_ack(v_back),
		.link(), .b_reset(), .dbg_a_iosel()
	);
	// VSXXX mouse on B's UART; unplugged (line idle high) while off
	logic m_txd, v_ltx;
	vsxxx_mouse u_mouse (
		.clk, .rst_n(rst340_n && mouse_en), .ce(1'b1), .ps2_mouse, .rxd(v_ltx), .txd(m_txd)
	);
	// bitmap: SDRAM model field 6 (byte 24 MB, 4 MB)
	vt340_bmem #(.BASE(24'hC00000)) u_bmem (
		.clk, .rst_n(rst340_n),
		.bm_req(v_breq), .bm_we(v_bwe), .bm_addr(v_baddr), .bm_wdata(v_bwdata), .bm_rdata(v_brdata), .bm_ack(v_back),
		.vid_req(v_vreq), .vid_addr(v_vaddr), .vid_rdata(v_vdata), .vid_ack(v_vack),
		.s_req(bm_req), .s_we(bm_we), .s_addr(bm_addr), .s_n(bm_n), .s_ack(bm_ack), .s_done(bm_done),
		.s_wb_we(bm_wb_we), .s_wb_a(bm_wb_a), .s_wb_d(bm_wb_d), .s_rb_a(bm_rb_a), .s_rb_q(bm_rb_q)
	);
	// RAMDAC 6-bit guns to 8 bits: top bits repeated
	assign rgb = m340 ? {v_r, v_g, v_b} :
	             {e_rgb[17:12], e_rgb[17:16], e_rgb[11:6], e_rgb[11:10], e_rgb[5:0], e_rgb[5:4]};

	// --------------------------------------------------------- selection
	logic ce_cpu;
	always_comb begin
		if (m340) begin
			code_req = v_creq; code_addr = {1'b0, v_cown ? v_cbaddr : v_caddr};
			pool_a = v_pa; pool_we = v_we; pool_d = v_pd; pool_b = 17'd0;
			nvr_cs = 1'b0; nvr_sk = 1'b0; nvr_di = 1'b0; k_rxd = v_ktx; ce_cpu = v_ce;
			ce_pix = v_cepix; pix = 2'd0; hs = !v_hs_n; vs = !v_vs_n; hblank = v_hb; vblank = v_vb;
			host_txd = v_htx; host_rts_n = v_op[0]; host_dtr_n = v_op[1]; aux_txd = v_atx; aux_dtr_n = v_op[7] && v_op[4];
			host_fmt = v_hfmt; aux_fmt = v_afmt; geom = 96'd0; noscr = 3'b100; sgeom = 384'd0;
			dbg_fetch = 1'b0; dbg_pc = 17'd0; dbg_late = 1'b0; dbg_hold = 1'b0;
		end else if (m520) begin
			code_req = e_creq; code_addr = e_caddr;
			pool_a = e_pa; pool_we = e_we; pool_d = e_pd; pool_b = e_pb;
			nvr_cs = 1'b0; nvr_sk = 1'b0; nvr_di = 1'b0; k_rxd = 1'b1; ce_cpu = e_ce;
			ce_pix = e_cepix; pix = e_pix; hs = e_hs; vs = e_vs; hblank = e_hb; vblank = e_vb;
			host_txd = e_txd[0]; host_rts_n = e_rts[0]; host_dtr_n = e_dtr[0]; aux_txd = e_txd[1]; aux_dtr_n = e_dtr[1];
			host_fmt = e_fmt[6:0]; aux_fmt = e_fmt[13:7]; geom = e_geom; noscr = e_noscr; sgeom = e_sgeom;
			dbg_fetch = e_fetch; dbg_pc = e_pc[16:0]; dbg_late = 1'b0; dbg_hold = e_hold;
		end else if (m320) begin
			code_req = b_creq; code_addr = {3'b000, b_caddr};
			pool_a = {3'b000, b_pa}; pool_we = b_we; pool_d = b_pd; pool_b = {3'b000, b_pb};
			nvr_cs = b_cs; nvr_sk = b_sk; nvr_di = b_di; k_rxd = b_ktx; ce_cpu = b_ce;
			ce_pix = b_cepix; pix = b_pix; hs = b_hs; vs = b_vs; hblank = b_hb; vblank = b_vb;
			host_txd = b_htx; host_rts_n = b_rts; host_dtr_n = b_dtr; aux_txd = b_atx; aux_dtr_n = b_adtr;
			host_fmt = b_hfmt; aux_fmt = b_afmt; geom = {64'd0, b_geom[31:0]}; noscr = 3'b010; sgeom = 384'd0;
			dbg_fetch = b_fetch; dbg_pc = {1'b0, b_pc}; dbg_late = 1'b0; dbg_hold = b_hold;
		end else begin
			code_req = a_creq; code_addr = a_caddr;
			pool_a = a_pa; pool_we = a_we; pool_d = a_pd; pool_b = a_pb;
			nvr_cs = a_cs; nvr_sk = a_sk; nvr_di = a_di; k_rxd = a_ktx; ce_cpu = a_ce;
			ce_pix = a_cepix; pix = a_pix; hs = a_hs; vs = a_vs; hblank = a_hb; vblank = a_vb;
			host_txd = a_htx; host_rts_n = a_rts; host_dtr_n = a_dtr; aux_txd = a_atx; aux_dtr_n = a_adtr;
			host_fmt = a_hfmt; aux_fmt = a_afmt; geom = {32'd0, a_geom}; noscr = {1'b0, a_noscr};
			sgeom = {256'd0, a_sgeom};
			dbg_fetch = a_fetch; dbg_pc = a_pc; dbg_late = a_late; dbg_hold = a_hold;
		end
	end

	logic unused;
	assign tall = m520 && m510 && e_tall;
	assign c3_txd = m520 ? e_txd[2] : m340 ? v_ptx : 1'b1;
	assign c3_dtr_n = m520 ? e_dtr[2] : m340 ? v_pdtr : 1'b1;
	assign c3_fmt = m340 ? v_pfmt : e_fmt[20:14];
	assign unused = ^{ce_cpu, e_rts[2:1], e_pc[18:17], v_op[6:2], b_geom[63:32]};
endmodule
