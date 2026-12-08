// VT340 Adder (address processor) subset: 64 registers, STAT and INTRREQ,
// the 64-word I/D FIFO, Viper register loads, bitmap-to-processor and
// processor-to-bitmap X-mode transfers, and the scan timing generator.
// rasterops and the vertical scroll engine (PYSC).  Z-mode transfers and
// horizontal scrolls are not here.  GPL-3.0-or-later.
//
// Bus: one access per io_wr/io_rd pulse, never while busy (the CPU stalls).
// io_q is the read data for io_a in the pulse cycle.  Writes are 16 bits.
// STAT (03): bits written 0 clear among 3F83h; any STAT write sets bit 7.
// Reset (power-up, init pulse = F072.7 falling): FIFO cleared, STAT |= 3FFFh,
// chip selects 0.  INTRREQ = |(STAT & INT).
//
// FIFO: words in from IDD writes and BTP, out by IDD reads, PTB and I/D
// loads.  An IDD write while address output is complete (STAT.4) empties it
// first.  I/D receive ready (STAT.5) and transmit ready (STAT.6) are set and
// cleared on FIFO events only.  A read of an empty FIFO returns 0.
// BTP X-mode: on the command and again whenever an IDD read leaves the FIFO
// empty, the engine fills the FIFO (one word per 8, 4 or 16 pixels by XCON
// bus width) until it is full or the source rectangle is done (STAT.3);
// address output complete (STAT.4) is set when the FIFO is then emptied.
// PTB X-mode: each IDD write runs the engine until the FIFO is empty; slow
// up-scaling (SS < 1FFFh) repeats a line's words from a line buffer.
//
// Bitmap port: 4 planes x 8 pixels per address {y[12:0], x[9:3]}, data
// {plane 3..0} bytes, pixel x[2:0] = bit; req held until ack (read data with
// ack).  The engine keeps one address cached (written back when it changes
// and when the engine stops).  Device rows y < YL at x < XL are offset to
// memory row (y + PYOF) mod YL; others map 1:1.  Writes to memory rows
// 1000h and up (character ROM) are dropped.
//
// Timing: dot counter on ce_dot, 2 dots per XCT unit; dot 0 = hsync start.
// XCT events (bits 15:11 code, 8:0 unit): 00100 hsync end, 00101 hsync
// start, 00000 hblank end, 01001 hblank start, 00110 end of line (line =
// unit + 4).  YCT (15:12 code, 9:0 scan): 1 vblank after scan, 2 vsync
// start, 3 vsync end, 0 last scan.  Missing events take the power-up table
// (1024 x 526, hsync 104 dots, 800 visible from dot 196, vblank 500-525).
// At vblank start: STAT.13, index load (O = N, N = P), STAT.1; at scan
// PSE (0 = 500): STAT.0; STAT.13 clears at scan 0.
//
// Scroll: at vblank start a valid PYSC (bit 15, set by the write) is cleared
// and, for an up scroll by n = PYSC[11:0] with Viper SC bit 5 set on any
// plane, rows [PYMN + n, PYMX) x [PXMN, PXMX) move up n rows on those
// planes, then rows [PYMX - n, PYMX) take each plane's FILL pattern (bit
// x mod 16) on every plane.  A PYSC write with bit 13 fills [PYMN, PYMX)
// instead of being stored.  A down scroll (bit 12) by n moves every device
// row [n, YL) x [0, XL) up n, except region pixels on scrolling planes, then
// fills [PYMN, PYMN + n) on those planes; with PYOF lowered by n beforehand
// the region appears to move down.  Scan-out takes the new PYOF when the
// move ends.  Group at a time (read source, read destination unless every
// lane is replaced, write), after the engine is idle; busy meanwhile.
`default_nettype none

module vt340_adder (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        ce_dot,

	input  logic        io_wr,
	input  logic        io_rd,
	input  logic [5:0]  io_a,
	input  logic [15:0] io_d,
	output logic [15:0] io_q,
	output logic        busy,
	input  logic        init,           // Adder reset pulse
	input  logic        cs_we,          // F072 write: chip selects
	input  logic [3:0]  cs,
	output logic        intrreq,

	output logic        hsync_n,
	output logic        vsync_n,
	output logic        hblank,
	output logic        vblank,
	output logic [9:0]  dot,
	output logic [9:0]  scan,
	output logic [15:0] d_pyof,         // scan-out Y offset
	output logic [15:0] d_xl,
	output logic [15:0] d_yl,

	output logic        bm_req,
	output logic        bm_we,
	output logic [19:0] bm_addr,
	output logic [31:0] bm_wdata,
	input  logic [31:0] bm_rdata,
	input  logic        bm_ack
);
	localparam logic [5:0] R_INT = 6'h02, R_STAT = 6'h03, R_IDD = 6'h07, R_CMD1 = 6'h08,
		R_MDE = 6'h09, R_CMD2 = 6'h0A, R_IDS = 6'h0C, R_ICS = 6'h0D, R_PSE = 6'h12,
		R_PYOF = 6'h13, R_PYSC = 6'h14, R_PXI = 6'h15, R_PYI = 6'h16, R_NXI = 6'h17,
		R_NYI = 6'h18, R_PXMN = 6'h0E, R_PXMX = 6'h0F, R_PYMN = 6'h10, R_PYMX = 6'h11, R_OXI = 6'h19, R_OYI = 6'h1A, R_CXMN = 6'h1B, R_CXMX = 6'h1C,
		R_CYMN = 6'h1D, R_CYMX = 6'h1E, R_FSDX = 6'h20, R_SSDY = 6'h21, R_SXO = 6'h22,
		R_SYO = 6'h23, R_DXO = 6'h24, R_DYO = 6'h25, R_FDX = 6'h26, R_FDY = 6'h27,
		R_SDX = 6'h28, R_SDY = 6'h29, R_FS = 6'h2A, R_SS = 6'h2B, R_ERR1 = 6'h2F, R_ERR2 = 6'h30,
		R_YCT0 = 6'h31, R_XCON = 6'h35, R_XL = 6'h36, R_YL = 6'h37, R_XCT0 = 6'h38;
	localparam logic [13:0] S_PC = 14'h0001, S_SC = 14'h0002, S_IC = 14'h0004, S_RC = 14'h0008,
		S_AC = 14'h0010, S_IRR = 14'h0020, S_ITR = 14'h0040, S_ISR = 14'h0080,
		S_CT = 14'h0100, S_CB = 14'h0200, S_CL = 14'h0400, S_CR = 14'h0800, S_CN = 14'h1000, S_VB = 14'h2000,
		S_W0C = 14'h3F83;

	// Justification: (reg-a) register file, STAT, FIFO, chip selects, Viper registers
	logic [15:0] adr [64];
	logic [13:0] stat;
	logic [15:0] fifo [64];
	logic [5:0]  wp, rp;
	logic [7:0]  sz;
	logic [3:0]  ucs, scs;
	logic [15:0] vdp [4][32];

	function automatic logic sext_reg(input logic [5:0] r);
		case (r)
		R_CXMN, R_CXMX, R_CYMN, R_CYMX, R_FSDX, R_SSDY, R_SXO, R_SYO, R_DXO,
			R_DYO, R_FDX, R_FDY, R_SDX, R_SDY, R_ERR1, R_ERR2: return 1'b1;
		default: return 1'b0;
		endcase
	endfunction
	function automatic logic signed [15:0] sreg(input logic [15:0] v);
		return signed'(v);
	endfunction

	// --------------------------------------------------------- timing
	localparam logic [8:0] D_HSE = 9'd16, D_HSS = 9'd476, D_HBE = 9'd62, D_HBS = 9'd462, D_END = 9'd508;
	localparam logic [9:0] D_VB = 10'd499, D_VSS = 10'd500, D_VSE = 10'd506, D_VEND = 10'd525;
	// Justification: (reg-a) decoded event times, quasi-static
	logic [8:0] t_hse, t_hss, t_hbe, t_hbs, t_end;
	logic [9:0] t_vb, t_vss, t_vse, t_vend;
	logic [8:0] hse, hss, hbe, hbs, hend;
	logic [9:0] vb, vss, vse, vend;
	always_comb begin
		hse = D_HSE; hss = D_HSS; hbe = D_HBE; hbs = D_HBS; hend = D_END;
		vb = D_VB; vss = D_VSS; vse = D_VSE; vend = D_VEND;
		for (int i = 0; i < 7; i++) begin
			case (adr[R_XCT0 + 6'(i)][15:11])
				5'b00100: hse = adr[R_XCT0 + 6'(i)][8:0];
				5'b00101: hss = adr[R_XCT0 + 6'(i)][8:0];
				5'b00000: if (adr[R_XCT0 + 6'(i)][8:0] != 9'd0) hbe = adr[R_XCT0 + 6'(i)][8:0];
				5'b01001: hbs = adr[R_XCT0 + 6'(i)][8:0];
				5'b00110: hend = adr[R_XCT0 + 6'(i)][8:0];
				default: ;
			endcase
		end
		for (int i = 0; i < 4; i++) begin
			case (adr[R_YCT0 + 6'(i)][15:12])
				4'h1: vb = adr[R_YCT0 + 6'(i)][9:0];
				4'h2: vss = adr[R_YCT0 + 6'(i)][9:0];
				4'h3: vse = adr[R_YCT0 + 6'(i)][9:0];
				4'h0: if (adr[R_YCT0 + 6'(i)][9:0] != 10'd0) vend = adr[R_YCT0 + 6'(i)][9:0];
				default: ;
			endcase
		end
	end
	always_ff @(posedge clk) begin
		t_hse <= hse; t_hss <= hss; t_hbe <= hbe; t_hbs <= hbs; t_end <= hend;
		t_vb <= vb; t_vss <= vss; t_vse <= vse; t_vend <= vend;
	end
	// units from hsync start, line length in units
	wire [8:0] hlen = t_end + 9'd4;
	function automatic logic [9:0] hdot(input logic [8:0] t, input logic [8:0] s, input logic [8:0] l);
		logic [9:0] d;
		d = {1'b0, t} - {1'b0, s};
		if (d[9]) d = d + {1'b0, l};
		return {d[8:0], 1'b0};
	endfunction
	wire [9:0] dot_last = {hlen, 1'b0} - 10'd1;
	wire [9:0] dot_hse  = hdot(t_hse, t_hss, hlen);
	wire [9:0] dot_hbe  = hdot(t_hbe, t_hss, hlen);
	wire [9:0] dot_hbs  = hdot(t_hbs, t_hss, hlen);

	logic line_ev;                      // scan advanced this clock
	always_ff @(posedge clk) begin
		if (!rst_n) begin dot <= 10'd0; scan <= 10'd0; line_ev <= 1'b0; end
		else begin
			line_ev <= 1'b0;
			if (ce_dot) begin
				if (dot >= dot_last) begin
					dot <= 10'd0; line_ev <= 1'b1;
					scan <= (scan >= t_vend) ? 10'd0 : scan + 10'd1;
				end else dot <= dot + 10'd1;
			end
		end
	end
	assign hsync_n = dot >= dot_hse;
	assign hblank  = !(dot >= dot_hbe && dot < dot_hbs);
	assign vblank  = scan > t_vb;
	assign vsync_n = !(scan >= t_vss && scan < t_vse);
	wire [9:0] pse  = (adr[R_PSE][9:0] == 10'd0) ? 10'd500 : adr[R_PSE][9:0];
	wire ev_frame = line_ev && scan == 10'd0;
	wire ev_svc   = line_ev && scan == t_vb + 10'd1;
	wire ev_pause = line_ev && scan == pse;

	// --------------------------------------------------------- engine
	typedef enum logic [3:0] {
		EIdle, EBtp, EPtb, EPtbLb, EMissWb, EMissRd, EStopWb, ERop, ESrcRd,
		EScr, EScrRs, EScrRd, EScrWr
	} est_e;
	typedef enum logic [1:0] { CNop, CBtp, CPtb } cmd_e;
	// Justification: (reg-a) engine state, command, word, cache, line buffer
	est_e        est, est_ret;
	cmd_e        cmd;
	logic [15:0] val;
	logic        have;              // val holds the word for the current PTB pixel
	logic [19:0] ctag;
	logic        cval, cdirty;
	logic [31:0] cdat;
	logic [15:0] lb [1024];
	logic [15:0] lb_q;
	logic [10:0] li;
	logic        rep;
	logic [13:0] acs;
	logic signed [15:0] org_x, org_y;   // PTB / ROP destination origin (clip, word phase)
	logic [19:0] sctag;               // ROP source group cache
	logic        scval;
	logic [31:0] scdat;
	logic [13:0] racf, racs;          // ROP fast / slow scale accumulators

	wire [3:0] xmask = (adr[R_XCON][7:6] == 2'b00) ? 4'h3 : (adr[R_XCON][7:6] == 2'b01) ? 4'h7 : 4'hF;

	// walkers: fast, slow (source for BTP, destination for PTB)
	logic               w_init, wf_step, ws_step, wf_reload, wf_zero;
	logic signed [15:0] wf_dx, wf_dy, ws_dx, ws_dy, wf_e, ws_e, wa_fdx, wa_sdy;
	logic [22:0]        w_pix0;
	logic signed [15:0] wf_x, wf_y, ws_x, ws_y;
	logic [22:0]        wf_pix, wf_pixn, ws_pix, ws_pixn;
	logic               wf_fin, ws_fin, wf_hz, wf_xneg;
	logic [15:0]        wf_xrem;
	logic [3:0]         wf_n, wf_nw, q_n;   // q_n: wf_n registered on ph 0
	logic               wbo;            // miss write-back only: the group is then written whole
	logic               b_req, b_ack;   // bitmap request / ack before dropped writes
	vt340_walk u_wf (.clk, .init(w_init), .alt(btp_setup), .dx_i(wf_dx), .dy_i(wf_dy), .err_i(wf_e),
		.dx_a(wa_fdx), .dy_a(16'sd0), .err_a(16'sd0), .pix_i(w_pix0),
		.step(wf_step), .zero(wf_zero), .reload(wf_reload), .rpix(ws_step ? ws_pixn : ws_pix),
		.x(wf_x), .y(wf_y), .pix(wf_pix), .pix_n(wf_pixn), .fin(wf_fin),
		.n(wf_nw), .nt(wf_n), .hz(wf_hz), .xneg(wf_xneg), .xrem(wf_xrem));
	vt340_walk u_ws (.clk, .init(w_init), .alt(btp_setup), .dx_i(ws_dx), .dy_i(ws_dy), .err_i(ws_e),
		.dx_a(16'sd0), .dy_a(wa_sdy), .err_a(16'sd0), .pix_i(w_pix0),
		.step(ws_step), .zero(1'b0), .reload(1'b0), .rpix(23'd0), .x(ws_x), .y(ws_y), .pix(ws_pix),
		.pix_n(ws_pixn), .fin(ws_fin),
		.n(4'd1), .nt(4'd1), .hz(), .xneg(), .xrem());
	// rasterop source 1: fast, slow
	logic               s_init, sf_step, ss_step, sf_reload, sf_zero;
	logic signed [15:0] s_fdx, s_sdy;
	logic [22:0]        s_pix0;
	logic signed [15:0] sf_x, sf_y, ss_x, ss_y;
	logic [22:0]        sf_pix, sf_pixn, ss_pix, ss_pixn;
	logic               sf_fin, ss_fin;
	vt340_walk u_sf (.clk, .init(s_init), .alt(1'b0), .dx_i(s_fdx), .dy_i(16'sd0), .err_i(16'sd0),
		.dx_a(16'sd0), .dy_a(16'sd0), .err_a(16'sd0), .pix_i(s_pix0),
		.step(sf_step), .zero(sf_zero), .reload(sf_reload), .rpix(ss_step ? ss_pixn : ss_pix),
		.x(sf_x), .y(sf_y), .pix(sf_pix), .pix_n(sf_pixn), .fin(sf_fin),
		.n(4'd1), .nt(4'd1), .hz(), .xneg(), .xrem());
	vt340_walk u_ss (.clk, .init(s_init), .alt(1'b0), .dx_i(16'sd0), .dy_i(s_sdy), .err_i(16'sd0),
		.dx_a(16'sd0), .dy_a(16'sd0), .err_a(16'sd0), .pix_i(s_pix0),
		.step(ss_step), .zero(1'b0), .reload(1'b0), .rpix(23'd0), .x(ss_x), .y(ss_y), .pix(ss_pix),
		.pix_n(ss_pixn), .fin(ss_fin),
		.n(4'd1), .nt(4'd1), .hz(), .xneg(), .xrem());
	wire unused_w = &{wf_pixn, wf_y[15], sf_x, sf_y, sf_pixn, ss_x, ss_y};

	wire hit = cval && ctag == wf_pix[22:3];

	// scroll engine
	// Justification: (reg-a) pending requests, region walk, group data
	logic        sp_pend, ep_pend;      // scroll at vblank, erase on PYSC write
	logic [11:0] sp_n;
	logic        sp_dn;
	logic        sc_era;                // fill phase
	logic        sc_dn;                 // down scroll move phase
	logic        sc_fs;                 // fill on scrolling planes only
	logic [12:0] sc_ys, sc_yd, sc_rows, sc_ery, sc_ern, sc_ry0, sc_ry1;
	logic [6:0]  sc_g, sc_g0, sc_g1, sc_rg0, sc_rg1;
	logic [7:0]  sc_gr;                 // word holding PXMX
	logic [3:0]  sc_sel, sc_vs;
	logic [31:0] sc_m;                  // per plane: pixels the group write replaces
	logic [31:0] sc_src, sc_dst;
	logic [3:0]  vsel;
	logic [31:0] sc_wd, sc_mn;
	logic        sc_full, sc_none;
	// group mask: edge words take each Viper's left / right scroll boundary (clear = in);
	// a down move writes all but the region pixels of scrolling planes
	always_comb begin
		logic [7:0] e;
		logic       in;
		in = sc_yd >= sc_ry0 && sc_yd < sc_ry1 && sc_g >= sc_rg0 && sc_g <= sc_rg1;
		for (int p = 0; p < 4; p++) begin
			e = sc_g == sc_rg0 ? ~vdp[p][5'h0C][7:0] : {1'b0, sc_g} == sc_gr ? ~vdp[p][5'h0D][7:0] : 8'hFF;
			sc_mn[8 * p +: 8] = !sc_dn ? e : (sc_vs[p] && in) ? ~e : 8'hFF;
		end
		sc_none = sc_dn && sc_mn == 32'h0;
	end
	always_comb begin
		for (int c = 0; c < 4; c++) vsel[c] = vdp[c][5'h02][5];
		sc_full = 1'b1;
		for (int p = 0; p < 4; p++) begin
			logic [7:0] m, sv;
			m = ((sc_era && !sc_fs) || sc_sel[p]) ? sc_m[8 * p +: 8] : 8'h00;
			sv = !sc_era ? sc_src[8 * p +: 8] : sc_g[0] ? vdp[p][5'h0B][15:8] : vdp[p][5'h0B][7:0];
			sc_wd[8 * p +: 8] = (sc_dst[8 * p +: 8] & ~m) | (sv & m);
			if (m != 8'hFF) sc_full = 1'b0;
		end
	end
	wire sp_trig = ev_svc && adr[R_PYSC][15] && adr[R_PYSC][11:0] != 12'd0 &&
		(adr[R_PYSC][12] || vsel != 4'h0);
	wire ep_trig = io_wr && !init && io_a == R_PYSC && io_d[13];
	wire sc_go = (sp_pend || ep_pend) && est == EIdle && !io_wr && !io_rd;
	wire [10:0] sc_x0 = {1'b0, adr[R_PXMN][9:0]}, sc_x1 = adr[R_PXMX][10] ? 11'd1024 : {1'b0, adr[R_PXMX][9:0]};
	wire signed [14:0] sc_cnt = signed'({2'b00, adr[R_PYMX][12:0]}) - signed'({2'b00, adr[R_PYMN][12:0]}) -
		signed'({3'b000, sp_n});
	// groups at x < XL; the down move rows [n, YL); the fill rows [PYMN, PYMN + n) in the region
	wire        sc_rgn = sc_x1 > sc_x0 && adr[R_PYMX][12:0] > adr[R_PYMN][12:0];
	wire [7:0]  xl_g = (adr[R_XL] >= 16'd1024) ? 8'd128 : 8'((adr[R_XL] + 16'd7) >> 3);
	/* verilator lint_off UNUSEDSIGNAL */
	wire [16:0] dn_rows = {1'b0, adr[R_YL]} - {5'h00, sp_n};
	/* verilator lint_on UNUSEDSIGNAL */
	wire [12:0] dn_fill = (13'(sp_n) < adr[R_PYMX][12:0] - adr[R_PYMN][12:0]) ? 13'(sp_n) :
		adr[R_PYMX][12:0] - adr[R_PYMN][12:0];

	// ------------------------------------------------- control (comb)
	// one FIFO operation per clock: from the bus, or from the engine
	logic        f_clr, f_push, f_pop, f_pre_clr;
	logic [15:0] f_wdata;
	logic [13:0] s_set, s_clr;
	logic        go_btp, go_ptb, cmd_nop, ld_v;
	logic [3:0]  ld_sel;
	logic [4:0]  ld_reg;
	logic [15:0] ld_val;
	logic        ld_z;
	logic        btp_setup, ptb_setup, rop_setup;

	wire [7:0]  sz_pop = (sz == 8'd0) ? 8'd0 : sz - 8'd1;
	wire [15:0] fifo_q = (sz == 8'd0) ? 16'h0000 : fifo[rp];
	wire signed [15:0] r_fdx = sreg(adr[R_FDX]), r_fsdx = sreg(adr[R_FSDX]), r_sdy = sreg(adr[R_SDY]);

	// engine per-pixel terms
	wire [3:0]  bsc   = wf_x[3:0] & xmask;
	wire        rop = est == ERop;
	wire signed [15:0] ax_abs = wf_x + org_x + (rop ? ws_x : 16'sd0);
	wire signed [15:0] ay_abs = wf_y + org_y + (rop ? ws_y : 16'sd0);
	wire [3:0]  psc   = ax_abs[3:0] & xmask;
	wire        p_need = (psc == 4'd0) || (wf_x == 16'sd0);
	wire        c_l = ax_abs < sreg(adr[R_CXMN]);
	wire        c_r = !c_l && ax_abs > sreg(adr[R_CXMX]);
	wire        c_t = ay_abs < sreg(adr[R_CYMN]);
	wire        c_b = !c_t && ay_abs > sreg(adr[R_CYMX]);
	wire        p_wr = adr[R_CMD1][10] && adr[R_MDE][7] && !(c_l || c_r || c_t || c_b);
	// the same position for the rasterop lane terms (used in ERop only): no state decode
	wire signed [15:0] ax_rop = wf_x + org_x + ws_x;
	wire signed [15:0] ay_rop = wf_y + org_y + ws_y;
	wire        r_ct = ay_rop < sreg(adr[R_CYMN]);
	wire        r_cb = !r_ct && ay_rop > sreg(adr[R_CYMX]);
	wire [15:0] p_word = (have || !p_need) ? val : fifo_q;

	logic [13:0] racf_d, racs_d;
	logic        r_done;
	logic [15:0] b_val;               // BTP word with this pixel
	always_comb begin
		logic bit_s;
		bit_s = adr[R_CMD1][11] && |({cdat[5'd24 + 5'(wf_pix[2:0])], cdat[5'd16 + 5'(wf_pix[2:0])],
			cdat[5'd8 + 5'(wf_pix[2:0])], cdat[5'(wf_pix[2:0])]} & ucs);
		b_val = ((bsc == 4'd0) ? 16'h0000 : val) | (16'(bit_s) << bsc);
	end

	// rasterop pixel: source pixel (dest cache first, so a copy sees its own writes), Viper
	// source / mask loads per CSR (internal: own plane; external: the broadcasting Viper's),
	// then per plane (bits below): m1 & m2 enable, D' = FNC[{D, S}] ? FG : BG at bit sc = fast x mod 16
	wire        r_src = adr[R_CMD1][11];
	wire [4:0]  r_csr = adr[R_CMD1][2] ? 5'h14 : 5'h10;
	wire [4:0]  r_fnc = {3'b001, adr[R_CMD1][5:4]};
	wire [19:0] sgrp  = sf_pix[22:3];
	wire        s_inc = cval && ctag == sgrp;
	wire        s_hit = s_inc || (scval && sctag == sgrp);
	wire [2:0]  sbx   = sf_pix[2:0];
	wire [3:0]  spx_c = {cdat[5'd24 + 5'(sbx)], cdat[5'd16 + 5'(sbx)], cdat[5'd8 + 5'(sbx)], cdat[5'(sbx)]};
	wire [3:0]  spx_s = {scdat[5'd24 + 5'(sbx)], scdat[5'd16 + 5'(sbx)], scdat[5'd8 + 5'(sbx)], scdat[5'(sbx)]};
	wire [3:0]  spx   = s_inc ? spx_c : spx_s;
	wire [3:0]  sc    = wf_x[3:0];
	logic        bs_v;
	logic [1:0]  bs;
	always_comb begin
		bs_v = 1'b0; bs = 2'd0;
		for (int c = 0; c < 4; c++)
			if (ucs[c] && vdp[c][r_csr][4]) begin bs_v = 1'b1; bs = 2'(c); end
	end
	// Viper SRC / MSK1 / MSK2 after this pixel's loads: whole words (register update), and
	// their bits at sc (the one pixel written when a source is used)
	logic [15:0] n_src [4], n_m1 [4], n_m2 [4];
	logic [3:0]  s_sr, s_m1, s_m2;
	always_comb begin
		logic [3:0]  csr;
		logic [15:0] ti, te;
		for (int c = 0; c < 4; c++) begin
			csr = vdp[c][r_csr][3:0];
			ti = {12'h000, spx >> c} << sc;
			te = {12'h000, spx >> bs} << sc;
			n_src[c] = vdp[c][5'h0A]; n_m1[c] = vdp[c][5'h08]; n_m2[c] = vdp[c][5'h09];
			s_sr[c] = vdp[c][5'h0A][sc]; s_m1[c] = vdp[c][5'h08][sc]; s_m2[c] = vdp[c][5'h09][sc];
			if (r_src && ucs[c]) begin
				unique case (csr[3:2])
					2'd1: begin n_src[c] = ti; s_sr[c] = spx[c]; end
					2'd2: begin n_m1[c] = ti; n_m2[c] = ti; s_m1[c] = spx[c]; s_m2[c] = spx[c]; end
					2'd3: begin n_m2[c] = ti; s_m2[c] = spx[c]; end
					default: ;
				endcase
				if (bs_v) unique case (csr[1:0])
					2'd1: begin n_src[c] = te; s_sr[c] = spx[bs]; end
					2'd2: begin n_m1[c] = te; n_m2[c] = te; s_m1[c] = spx[bs]; s_m2[c] = spx[bs]; end
					2'd3: begin n_m2[c] = te; s_m2[c] = spx[bs]; end
					default: ;
				endcase
			end
		end
	end

	// whole-group test, registered: w8_q[b] = every plane enabled with a D-independent
	// function at Viper bits b .. b+7 (mod 16).  Without a source these registers do not
	// change during a rasterop; the command write, and any write, stalls the next rasterop clock (pre_ok), so w8_q is current.
	// Justification: (reg-b) the 8-bit window test off the cache write enable path
	function automatic logic [15:0] win8(input logic [63:0] m1, input logic [63:0] m2,
		input logic [63:0] sr, input logic [63:0] fn, input logic [3:0] en);
		logic [15:0] a, f;
		logic        sb;
		a = 16'hFFFF;
		for (int c = 0; c < 4; c++) begin
			f = fn[16 * c +: 16];
			for (int k = 0; k < 16; k++) begin
				sb = sr[16 * c + k] ^ !f[6];
				if (!(en[c] && (m1[16 * c + k] ^ f[4]) && (m2[16 * c + k] ^ f[5]) &&
					f[{3'b000, sb}] == f[{3'b001, sb}])) a[k] = 1'b0;
			end
		end
		for (int b = 0; b < 16; b++) begin
			win8[b] = 1'b1;
			for (int k = 0; k < 8; k++) if (!a[(b + k) % 16]) win8[b] = 1'b0;
		end
	endfunction
	logic [15:0] w8_q;
	logic        pre_ok;
	wire  [4:0]  w8_fs = {3'b001, adr[R_CMD1][5:4]};
	always_ff @(posedge clk)
		w8_q <= win8({vdp[3][5'h08], vdp[2][5'h08], vdp[1][5'h08], vdp[0][5'h08]},
			{vdp[3][5'h09], vdp[2][5'h09], vdp[1][5'h09], vdp[0][5'h09]},
			{vdp[3][5'h0A], vdp[2][5'h0A], vdp[1][5'h0A], vdp[0][5'h0A]},
			{vdp[3][w8_fs], vdp[2][w8_fs], vdp[1][w8_fs], vdp[0][w8_fs]}, ucs);
	always_ff @(posedge clk) begin
		if (!rst_n) pre_ok <= 1'b0;
		else pre_ok <= !(init || cs_we || io_wr);
	end

	// destination-only rasterop along a horizontal fast vector: up to the rest of the group
	// per clock (lane i = pixel i along the vector); a whole group written on all planes
	// with a function that ignores D is written without reading it first
	wire        r_fast = est == ERop && !r_src && wf_hz;
	wire [3:0]  r_glen = wf_xneg ? {1'b0, wf_pix[2:0]} + 4'd1 : 4'd8 - {1'b0, wf_pix[2:0]};
	assign wf_n = !r_fast ? 4'd1 : (wf_xrem < 16'(r_glen)) ? wf_xrem[3:0] : r_glen;
	assign wf_nw = rop ? q_n : 4'd1;   // a rasterop steps on ph 1 only, with the ph 0 count
	// the lane terms below are consumed in ERop only, so they leave out the state decode
	wire        r_fl = !r_src && wf_hz;
	wire        r_n8 = r_fl && (wf_xneg ? wf_pix[2:0] == 3'd7 : wf_pix[2:0] == 3'd0) &&
		!(wf_xrem < 16'd8);
	logic [7:0]  l_wr;
	logic [3:0]  r_wen [8], r_wbit [8];
	logic [13:0] r_clips;
	logic        r_any, r_full, r_miss;
	// lane clip: x = ax_rop -/+ i (16 bits) against the bounds moved by i, as 17-bit compares;
	// ow: x wrapped (then left of CXMN going right, right of CXMX going left)
	always_comb begin
		logic signed [16:0] a, di, lo, hi;
		logic        cl, cr, lin, ow;
		r_clips = (r_ct ? S_CT : 14'h0) | (r_cb ? S_CB : 14'h0);
		a = {ax_rop[15], ax_rop};
		for (int i = 0; i < 8; i++) begin
			di = 17'(i);
			lo = wf_xneg ? {adr[R_CXMN][15], adr[R_CXMN]} + di : {adr[R_CXMN][15], adr[R_CXMN]} - di;
			hi = wf_xneg ? {adr[R_CXMX][15], adr[R_CXMX]} + di : {adr[R_CXMX][15], adr[R_CXMX]} - di;
			ow = wf_xneg ? a < -17'sd32768 + di : a > 17'sd32767 - di;
			cl = wf_xneg ? !ow && a < lo : ow || a < lo;
			cr = !cl && (wf_xneg ? ow || a > hi : !ow && a > hi);
			lin = r_fl ? (4'(i) < r_glen && 16'(i) < wf_xrem) : i == 0;
			l_wr[i] = lin && adr[R_CMD1][10] && adr[R_MDE][7] && !(cl || cr || r_ct || r_cb);
			if (lin) r_clips = r_clips | (cl ? S_CL : 14'h0) | (cr ? S_CR : 14'h0);
		end
		r_any  = |l_wr;
		r_full = r_n8 && ucs == 4'hF && &l_wr && w8_q[sc - {1'b0, wf_pix[2:0]}];
		r_miss = r_any && !hit && !(r_full && !cdirty);
	end
	// per cache bit j: the lane on it, its Viper bit index, and the new pixel per plane
	always_comb begin
		logic [2:0]  ln;
		logic [3:0]  sci;
		logic        jw, m1, m2, sr, sb, d;
		logic [15:0] fnc;
		for (int j = 0; j < 8; j++) begin
			ln  = wf_xneg ? wf_pix[2:0] - 3'(j) : 3'(j) - wf_pix[2:0];
			jw  = (wf_xneg ? 3'(j) <= wf_pix[2:0] : 3'(j) >= wf_pix[2:0]) && l_wr[ln];
			sci = sc + 4'(j) - {1'b0, wf_pix[2:0]};
			for (int c = 0; c < 4; c++) begin
				fnc = vdp[c][r_fnc];
				m1 = r_src ? s_m1[c] : vdp[c][5'h08][sci];
				m2 = r_src ? s_m2[c] : vdp[c][5'h09][sci];
				sr = r_src ? s_sr[c] : vdp[c][5'h0A][sci];
				sb = sr ^ !fnc[6];
				d  = cdat[8 * c + j];
				r_wen[j][c]  = jw && ucs[c] && (m1 ^ fnc[4]) && (m2 ^ fnc[5]);
				r_wbit[j][c] = fnc[{2'b00, d, sb}] ? vdp[c][5'h0F][sci] : vdp[c][5'h0E][sci];
			end
		end
	end

	// rasterop step plan: the walkers, scale accumulators and FSM hold between ph 0 and
	// ph 1, so the step decision is made on ph 0 from registers and applied on ph 1
	logic        rp_sf_step, rp_wf_step, rp_ss_step, rp_ws_step, rp_sf_reload, rp_wf_reload;
	logic        rp_sf_zero, rp_wf_zero, rp_done;
	logic [13:0] rp_racf, rp_racs;
	always_comb begin
		logic [13:0] fa, sa;
		logic        lin, scl, fs13, ss13, cs_f, cd, wrap, stp;
		rp_sf_step = 1'b0; rp_wf_step = 1'b0; rp_ss_step = 1'b0; rp_ws_step = 1'b0;
		rp_sf_reload = 1'b0; rp_wf_reload = 1'b0; rp_sf_zero = 1'b0; rp_wf_zero = 1'b0;
		rp_done = 1'b0; rp_racf = racf; rp_racs = racs;
		cs_f = 1'b0; cd = 1'b0; wrap = 1'b0; stp = 1'b0;
		lin = adr[R_MDE][1:0] == 2'd2;
		scl = adr[R_FS][12:0] != 13'h1FFF || adr[R_SS][12:0] != 13'h1FFF;
		fs13 = adr[R_FS][13]; ss13 = adr[R_SS][13];
		fa = racf + {1'b0, adr[R_FS][12:0]} + 14'd1;
		sa = racs + {1'b0, adr[R_SS][12:0]} + 14'd1;
		if (lin) begin
			if (scl) begin rp_sf_step = r_src && (fs13 || fa[13]); rp_racf = fa & 14'h1FFF; end
			else rp_sf_step = r_src;
			rp_wf_step = 1'b1;
			if (wf_fin) begin
				rp_ws_step = 1'b1;
				if (ws_fin) rp_done = 1'b1;
				else begin
					rp_wf_reload = 1'b1;
					if (r_src) begin
						stp = 1'b1;
						if (scl) begin stp = ss13 || sa[13]; rp_racs = sa & 14'h1FFF; rp_racf = 14'd0; end
						rp_ss_step = stp; rp_sf_reload = 1'b1;
					end
				end
			end
		end else if (r_src && scl) begin
			cs_f = fs13 || fa[13]; cd = !fs13 || fa[13];
			rp_sf_step = cs_f; rp_wf_step = cd;
			wrap = (cs_f && sf_fin) || (cd && wf_fin);
			rp_racf = fa & 14'h1FFF;
			if (wrap) begin
				rp_racs = sa & 14'h1FFF; rp_racf = 14'd0;
				if (ss13 || sa[13]) begin rp_ss_step = 1'b1; if (ss_fin) rp_done = 1'b1; end
				rp_sf_zero = 1'b1; rp_sf_reload = 1'b1;
				if (cd) begin rp_ws_step = 1'b1; if (ws_fin) rp_done = 1'b1; end
				rp_wf_zero = 1'b1; rp_wf_reload = 1'b1;
			end
		end else if (r_src) begin
			rp_sf_step = 1'b1; rp_wf_step = 1'b1;
			if (sf_fin) begin
				rp_ss_step = 1'b1;
				if (ss_fin) rp_done = 1'b1; else rp_sf_reload = 1'b1;
			end
			if (wf_fin) begin
				rp_ws_step = 1'b1;
				if (ws_fin) rp_done = 1'b1; else rp_wf_reload = 1'b1;
			end
		end else begin
			rp_wf_step = 1'b1;
			if (wf_fin) begin
				rp_ws_step = 1'b1;
				if (ws_fin) rp_done = 1'b1; else rp_wf_reload = 1'b1;
			end
		end
	end

	// two clocks per PTB / rasterop pixel: ph 0 registers the clip, cache hit and rasterop
	// pixel terms, ph 1 acts on them (the walkers and the cache hold between the two)
	// Justification: (reg-b) clip / hit / pixel / step decisions off the walker step path
	logic        ph, q_hit, q_pwr, q_cl, q_cr, q_ct, q_cb, q_smiss, q_miss, q_full, q_any;
	logic [13:0] q_clips;
	logic [3:0]  q_wen [8], q_wbit [8];
	logic        rq_sf_step, rq_wf_step, rq_ss_step, rq_ws_step, rq_sf_reload, rq_wf_reload;
	logic        rq_sf_zero, rq_wf_zero, rq_done;
	logic [13:0] rq_racf, rq_racs;
	always_ff @(posedge clk) begin
		if (!rst_n) ph <= 1'b0;
		else ph <= !ph && ((est == ERop && pre_ok) || est == EPtb);
	end
	always_ff @(posedge clk) begin
		if (!ph) begin
			q_hit <= hit; q_pwr <= p_wr; q_cl <= c_l; q_cr <= c_r; q_ct <= c_t; q_cb <= c_b;
			q_smiss <= r_src && !s_hit; q_miss <= r_miss; q_full <= r_full; q_any <= r_any;
			q_clips <= r_clips; q_wen <= r_wen; q_wbit <= r_wbit; q_n <= wf_n;
			rq_sf_step <= rp_sf_step; rq_wf_step <= rp_wf_step; rq_ss_step <= rp_ss_step;
			rq_ws_step <= rp_ws_step; rq_sf_reload <= rp_sf_reload; rq_wf_reload <= rp_wf_reload;
			rq_sf_zero <= rp_sf_zero; rq_wf_zero <= rp_wf_zero; rq_done <= rp_done;
			rq_racf <= rp_racf; rq_racs <= rp_racs;
		end
	end

	// Justification: (reg-a) bus command decode result for the next clock
	always_comb begin
		f_clr = 1'b0; f_push = 1'b0; f_pop = 1'b0; f_pre_clr = 1'b0; f_wdata = io_d;
		s_set = 14'h0; s_clr = 14'h0;
		go_btp = 1'b0; go_ptb = 1'b0; cmd_nop = 1'b0;
		ld_v = 1'b0; ld_sel = ucs; ld_reg = io_d[4:0]; ld_val = fifo_q; ld_z = io_d[5];
		btp_setup = 1'b0; ptb_setup = 1'b0; rop_setup = 1'b0;
		wf_step = 1'b0; ws_step = 1'b0; wf_reload = 1'b0; wf_zero = 1'b0;
		sf_step = 1'b0; ss_step = 1'b0; sf_reload = 1'b0; sf_zero = 1'b0;
		racf_d = racf; racs_d = racs; r_done = 1'b0;
		if (ev_frame) s_clr = s_clr | S_VB;
		if (ev_svc) s_set = s_set | S_VB | S_SC;
		if (ev_pause) s_set = s_set | S_PC;
		if (init) begin
			f_clr = 1'b1; s_set = s_set | 14'h3FFF;
		end else if (io_wr) begin
			unique case (io_a)
				R_STAT: begin s_clr = s_clr | (~io_d[13:0] & S_W0C); s_set = s_set | S_ISR; end
				R_IDD: begin
					f_pre_clr = stat[4]; f_push = 1'b1;
					if (cmd == CPtb) go_ptb = 1'b1;
				end
				R_CMD1, R_CMD2: begin
					unique case (io_d[10:8])
						3'd0: begin cmd_nop = 1'b1; f_clr = 1'b1; s_set = s_set | S_IC | S_RC | S_AC; end
						3'd1: begin
							f_pop = 1'b1;
							if (io_d[7]) ld_v = 1'b1;
						end
						3'd3: begin
							f_clr = 1'b1; s_set = s_set | S_IC; s_clr = s_clr | S_AC | S_RC;
							if (io_d[6]) begin btp_setup = 1'b1; go_btp = 1'b1; end
							else cmd_nop = 1'b1;
						end
						3'd6: if (adr[R_MDE][1:0] == 2'd0 || adr[R_MDE][1:0] == 2'd2) begin
							cmd_nop = 1'b1; f_clr = 1'b1; rop_setup = 1'b1;
							s_set = s_set | S_IC; s_clr = s_clr | S_AC | S_RC;
						end else if (adr[R_MDE][1:0] == 2'd3) begin
							// fill: completes at once (not modelled)
							cmd_nop = 1'b1; f_clr = 1'b1; s_set = s_set | S_IC | S_AC | S_RC;
						end
						3'd7: begin
							f_clr = 1'b1; s_set = s_set | S_IC; s_clr = s_clr | S_AC | S_RC;
							if (io_d[6]) ptb_setup = 1'b1;
							else cmd_nop = 1'b1;
						end
						default: ;
					endcase
				end
				R_ICS: if (io_d[10:8] == 3'd1 && io_d[7]) begin
					ld_v = 1'b1; ld_sel = scs; ld_val = adr[R_IDS];
				end
				default: ;
			endcase
		end else if (io_rd && io_a == R_IDD) begin
			f_pop = 1'b1;
			if (cmd == CBtp && sz_pop == 8'd0) begin
				if (stat[3]) begin s_set = s_set | S_AC; cmd_nop = 1'b1; end
				else go_btp = 1'b1;
			end
		end

		// engine
		unique case (est)
			EBtp: if (bsc == 4'd0 && !stat[6]) ;
				else if (adr[R_CMD1][11] && !hit) ;
				else begin
					wf_step = 1'b1;
					if (bsc == xmask || wf_fin) begin f_push = 1'b1; f_wdata = b_val; end
					if (wf_fin) begin
						ws_step = 1'b1;
						if (ws_fin) s_set = s_set | S_RC;
						else wf_reload = 1'b1;
					end
				end
			EPtb: if (!ph) ;
				else if (p_need && !have && !(rep && !li[10]) && !stat[5]) ;
				else if (p_need && !have && rep && !li[10]) ;
				else if (q_pwr && !q_hit) ;
				else begin
					if (p_need && !have) f_pop = 1'b1;
					s_set = s_set | (q_cl ? S_CL : 14'h0) | (q_cr ? S_CR : 14'h0) |
						(q_ct ? S_CT : 14'h0) | (q_cb ? S_CB : 14'h0);
					wf_step = 1'b1;
					if (wf_fin) begin
						ws_step = 1'b1;
						if (ws_fin) s_set = s_set | S_AC | S_RC;
						else wf_reload = 1'b1;
					end
				end
			ERop: if (ph && !q_smiss && !q_miss) begin
				s_set = s_set | q_clips;
				sf_step = rq_sf_step; wf_step = rq_wf_step; ss_step = rq_ss_step; ws_step = rq_ws_step;
				sf_reload = rq_sf_reload; wf_reload = rq_wf_reload; sf_zero = rq_sf_zero;
				wf_zero = rq_wf_zero; racf_d = rq_racf; racs_d = rq_racs; r_done = rq_done;
				if (r_done) begin
					s_set = s_set | S_AC | S_RC;
					if (((stat | s_set) & (S_CT | S_CB | S_CL | S_CR)) == 14'h0) s_set = s_set | S_CN;
				end
			end
			default: ;
		endcase
	end

	// walker set-up from the registers at the command
	always_comb begin
		logic signed [22:0] so, dof;
		so = 23'(sreg(adr[R_SXO])) + (23'(sreg(adr[R_SYO])) <<< 10);
		if (adr[R_MDE][5]) so = so + 23'(sreg(adr[R_NXI])) + (23'(sreg(adr[R_NYI])) <<< 10);
		dof = 23'(sreg(adr[R_DXO])) + (23'(sreg(adr[R_DYO])) <<< 10);
		if (adr[R_MDE][6]) dof = dof + 23'(sreg(adr[R_NXI])) + (23'(sreg(adr[R_NYI])) <<< 10);
		if (adr[R_MDE][1:0] == 2'd0) begin
			s_fdx = (r_fsdx < 0 && r_fdx > 0) ? -r_fdx : r_fdx;
			s_sdy = (sreg(adr[R_SSDY]) < 0 && r_sdy > 0) ? -r_sdy : r_sdy;
		end else begin
			s_fdx = r_fsdx; s_sdy = sreg(adr[R_SSDY]);
		end
		s_pix0 = so;
		s_init = rop_setup;
		w_init = btp_setup || ptb_setup || rop_setup;
		// BTP: the alternate set (the walkers select it at init)
		wf_dx = r_fdx; wf_dy = sreg(adr[R_FDY]); ws_dx = sreg(adr[R_SDX]); ws_dy = r_sdy;
		wf_e = sreg(adr[R_ERR2]); ws_e = sreg(adr[R_ERR1]);
		wa_fdx = s_fdx; wa_sdy = s_sdy;
		w_pix0 = btp_setup ? so : dof;
	end

	// --------------------------------------------------- engine state
	wire stop_btp = est == EBtp && ((bsc == 4'd0 && !stat[6]) ||
		(!(adr[R_CMD1][11] && !hit) && wf_fin && ws_fin));
	wire ptb_take = est == EPtb && ph && !(p_need && !have && !(rep && !li[10]) && !stat[5]) &&
		!(p_need && !have && rep && !li[10]) && !(q_pwr && !q_hit);
	wire stop_ptb = (est == EPtb && ph && p_need && !have && !(rep && !li[10]) && !stat[5]) ||
		(ptb_take && wf_fin && ws_fin);
	wire need_btp = est == EBtp && !(bsc == 4'd0 && !stat[6]) && adr[R_CMD1][11] && !hit;
	wire need_ptb = est == EPtb && ph && !(p_need && !have && !(rep && !li[10]) && !stat[5]) &&
		!(p_need && !have && rep && !li[10]) && q_pwr && !q_hit;
	wire [19:0] want = wf_pix[22:3];
	wire rop_take = est == ERop && ph && !q_smiss && !q_miss;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			est <= EIdle; est_ret <= EIdle; cmd <= CNop; cval <= 1'b0; cdirty <= 1'b0; wbo <= 1'b0;
			b_req <= 1'b0; bm_we <= 1'b0; have <= 1'b0; val <= 16'h0000;
			li <= 11'd0; rep <= 1'b0; acs <= 14'd0; scval <= 1'b0; racf <= 14'd0; racs <= 14'd0;
			sp_pend <= 1'b0; ep_pend <= 1'b0; sc_dn <= 1'b0;
		end else begin
			if (sp_trig) begin sp_pend <= 1'b1; sp_n <= adr[R_PYSC][11:0]; sp_dn <= adr[R_PYSC][12]; end
			if (ep_trig) ep_pend <= 1'b1;
			if (sc_go) begin
				// an empty column range or an empty fill leaves the bitmap as it is
				est <= (sc_x1 > sc_x0 || (!ep_pend && sp_dn)) ? EScr : EIdle;
				sc_gr <= sc_x1[10:3];
				sc_g0 <= sc_x0[9:3]; sc_g <= sc_x0[9:3]; sc_g1 <= 7'(({1'b0, sc_x1} - 12'd1) >> 3);
				sc_rg0 <= sc_x0[9:3]; sc_rg1 <= 7'(({1'b0, sc_x1} - 12'd1) >> 3);
				sc_ry0 <= adr[R_PYMN][12:0]; sc_ry1 <= sc_rgn ? adr[R_PYMX][12:0] : adr[R_PYMN][12:0];
				sc_dn <= 1'b0; sc_fs <= 1'b0; sc_vs <= vsel;
				if (ep_pend) begin
					ep_pend <= 1'b0; sc_era <= 1'b1; sc_sel <= 4'hF; sc_yd <= adr[R_PYMN][12:0];
					sc_rows <= (adr[R_PYMX][12:0] > adr[R_PYMN][12:0]) ?
						adr[R_PYMX][12:0] - adr[R_PYMN][12:0] : 13'd0;
					sc_ern <= 13'd0;
				end else if (sp_dn) begin
					sp_pend <= 1'b0; sc_era <= 1'b0; sc_dn <= 1'b1; sc_fs <= 1'b1; sc_sel <= 4'hF;
					sc_g0 <= 7'd0; sc_g <= 7'd0; sc_g1 <= 7'(xl_g - 8'd1);
					sc_yd <= 13'd0; sc_ys <= 13'(sp_n);
					sc_rows <= (!dn_rows[16] && xl_g != 8'd0) ? 13'(dn_rows) : 13'd0;
					sc_ery <= adr[R_PYMN][12:0]; sc_ern <= sc_rgn ? dn_fill : 13'd0;
				end else begin
					sp_pend <= 1'b0; sc_era <= 1'b0; sc_sel <= vsel;
					sc_yd <= adr[R_PYMN][12:0]; sc_ys <= adr[R_PYMN][12:0] + 13'(sp_n);
					sc_rows <= sc_cnt > 15'sd0 ? 13'(sc_cnt) : 13'd0;
					sc_ery <= adr[R_PYMX][12:0] - 13'(sp_n); sc_ern <= 13'(sp_n);
				end
			end

			if (cmd_nop) cmd <= CNop;
			if (btp_setup) cmd <= CBtp;
			if (rop_setup) begin
				est <= ERop; racf <= 14'd0; racs <= 14'd0; scval <= 1'b0;
				org_x <= sreg(adr[R_DXO]) + (adr[R_MDE][6] ? sreg(adr[R_NXI]) : 16'sd0);
				org_y <= sreg(adr[R_DYO]) + (adr[R_MDE][6] ? sreg(adr[R_NYI]) : 16'sd0);
			end
			if (ptb_setup) begin
				cmd <= CPtb; val <= 16'h0000; have <= 1'b0; li <= 11'd0; rep <= 1'b0; acs <= 14'd0;
				org_x <= sreg(adr[R_DXO]) + (adr[R_MDE][6] ? sreg(adr[R_NXI]) : 16'sd0);
				org_y <= sreg(adr[R_DYO]) + (adr[R_MDE][6] ? sreg(adr[R_NYI]) : 16'sd0);
			end
			if (go_btp) est <= EBtp;
			if (go_ptb) begin est <= EPtb; have <= 1'b0; end
			unique case (est)
				EBtp: begin
					if (!(bsc == 4'd0 && !stat[6]) && !(adr[R_CMD1][11] && !hit)) val <= b_val;
					if (need_btp) begin est <= cdirty ? EMissWb : EMissRd; est_ret <= EBtp; end
					else if (stop_btp) est <= EStopWb;
				end
				EPtb: if (ph) begin
					if (p_need && !have && rep && !li[10]) begin
						est <= EPtbLb; li <= li + 11'd1;
					end else if (need_ptb) begin
						est <= cdirty ? EMissWb : EMissRd; est_ret <= EPtb;
					end else if (ptb_take) begin
						have <= 1'b0;
						if (p_need && !have) begin val <= fifo_q; if (!li[10]) li <= li + 11'd1; end
						if (q_pwr) begin
							cdirty <= 1'b1;
							for (int j = 0; j < 8; j++)
								for (int p = 0; p < 4; p++)
									if (ucs[p] && 3'(j) == wf_pix[2:0]) cdat[8 * p + j] <= p_word[psc];
						end
						if (wf_fin && !ws_fin) begin
							li <= 11'd0; rep <= 1'b0;
							if (adr[R_SS][13:0] < 14'h1FFF) begin
								rep <= !acs[13] && !(acs + {1'b0, adr[R_SS][12:0]} + 14'd1 >= 14'h2000);
								acs <= (acs + {1'b0, adr[R_SS][12:0]} + 14'd1) & 14'h1FFF;
							end
						end
						if (stop_ptb) begin est <= EStopWb; cmd <= CNop; end
					end else if (stop_ptb) est <= EStopWb;
				end
				EPtbLb: begin val <= lb_q; have <= 1'b1; est <= EPtb; end
				ERop: begin
					if (!ph) ;
					else if (q_smiss) est <= ESrcRd;
					else if (q_miss) begin
						est <= cdirty ? EMissWb : EMissRd; est_ret <= ERop; wbo <= q_full;
					end else begin
						racf <= racf_d; racs <= racs_d;
						if (q_any) begin
							cdirty <= 1'b1;
							if (!q_hit) begin ctag <= want; cval <= 1'b1; end
							for (int j = 0; j < 8; j++)
								for (int p = 0; p < 4; p++)
									if (q_wen[j][p]) cdat[8 * p + j] <= q_wbit[j][p];
							if (sctag == want) scval <= 1'b0;
						end
						if (r_done) est <= EStopWb;
					end
				end
				ESrcRd: begin
					b_req <= 1'b1; bm_we <= 1'b0;
					if (b_req && b_ack) begin
						b_req <= 1'b0; scdat <= bm_rdata; sctag <= sgrp; scval <= 1'b1; est <= ERop;
					end
				end
				EMissWb: begin
					b_req <= 1'b1; bm_we <= 1'b1;
					if (b_req && b_ack) begin
						b_req <= 1'b0; bm_we <= 1'b0; cdirty <= 1'b0; wbo <= 1'b0;
						if (wbo) begin cval <= 1'b0; est <= est_ret; end
						else est <= EMissRd;
					end
				end
				EMissRd: begin
					b_req <= 1'b1; bm_we <= 1'b0;
					if (b_req && b_ack) begin
						b_req <= 1'b0; cdat <= bm_rdata; ctag <= want; cval <= 1'b1; est <= est_ret;
					end
				end
				EScr: begin
					sc_m <= sc_mn;
					if (sc_rows != 13'd0 && sc_none) begin
						// a down move leaves region words alone
						if (sc_g == sc_g1) begin
							sc_g <= sc_g0; sc_yd <= sc_yd + 13'd1; sc_ys <= sc_ys + 13'd1;
							sc_rows <= sc_rows - 13'd1;
						end else sc_g <= sc_g + 7'd1;
					end else if (sc_rows != 13'd0) est <= sc_era ? EScrRd : EScrRs;
					else if (!sc_era && sc_ern != 13'd0) begin
						sc_era <= 1'b1; sc_yd <= sc_ery; sc_rows <= sc_ern; sc_ern <= 13'd0;
						sc_g0 <= sc_rg0; sc_g <= sc_rg0; sc_g1 <= sc_rg1; sc_dn <= 1'b0;
						if (sc_dn) sc_sel <= sc_vs;
					end else begin est <= EIdle; sc_dn <= 1'b0; end
				end
				EScrRs: begin
					b_req <= 1'b1; bm_we <= 1'b0;
					if (b_req && b_ack) begin
						b_req <= 1'b0; sc_src <= bm_rdata; est <= sc_full ? EScrWr : EScrRd;
					end
				end
				EScrRd: begin
					if (sc_full) est <= EScrWr;
					else begin
						b_req <= 1'b1; bm_we <= 1'b0;
						if (b_req && b_ack) begin b_req <= 1'b0; sc_dst <= bm_rdata; est <= EScrWr; end
					end
				end
				EScrWr: begin
					b_req <= 1'b1; bm_we <= 1'b1;
					if (b_req && b_ack) begin
						b_req <= 1'b0; bm_we <= 1'b0; est <= EScr;
						if (sc_g == sc_g1) begin
							sc_g <= sc_g0; sc_yd <= sc_yd + 13'd1; sc_ys <= sc_ys + 13'd1;
							sc_rows <= sc_rows - 13'd1;
						end else sc_g <= sc_g + 7'd1;
					end
				end
				EStopWb: begin
					if (!cdirty) begin cval <= 1'b0; est <= EIdle; end
					else begin
						b_req <= 1'b1; bm_we <= 1'b1;
						if (b_req && b_ack) begin b_req <= 1'b0; bm_we <= 1'b0; cdirty <= 1'b0; end
					end
				end
				default: ;
			endcase
		end
	end
	// device to memory address, registered: each state's address is ready before its request
	function automatic logic [19:0] mem_a(input logic [19:0] a, input logic [15:0] of,
		input logic [15:0] xl, input logic [15:0] yl);
		/* verilator lint_off UNUSEDSIGNAL */
		logic [17:0] y, w;              // y + PYOF, and less YL: two parallel adders
		/* verilator lint_on UNUSEDSIGNAL */
		y = {5'h00, a[19:7]} + {2'b00, of};
		w = {5'h00, a[19:7]} + {2'b00, of} - {2'b00, yl};
		return ({3'b000, a[19:7]} < yl && {6'b000000, a[6:0], 3'b000} < xl) ?
			{w[17] ? y[12:0] : w[12:0], a[6:0]} : a;
	endfunction
	logic [19:0] d_addr;
	always_comb begin
		unique case (est)
			EMissRd: d_addr = want;
			ESrcRd:  d_addr = sgrp;
			EScrRs:  d_addr = {sc_ys, sc_g};
			EScrRd, EScrWr: d_addr = {sc_yd, sc_g};
			default: d_addr = ctag;
		endcase
	end
	always_ff @(posedge clk) bm_addr <= mem_a(d_addr, adr[R_PYOF], adr[R_XL], adr[R_YL]);
	wire bm_drop = bm_we && bm_addr[19];
	assign bm_req = b_req && !bm_drop;
	assign b_ack  = bm_ack || (b_req && bm_drop);

	// scan-out offset: at vblank, or when a down move ends
	wire dn_run = (sp_trig && adr[R_PYSC][12]) || (sp_pend && sp_dn) || sc_dn;
	always_ff @(posedge clk) begin
		if (!rst_n) d_pyof <= 16'h0000;
		else if ((est == EScr && sc_dn && sc_rows == 13'd0) || (ev_svc && !dn_run)) d_pyof <= adr[R_PYOF];
	end
	assign d_xl = adr[R_XL];
	assign d_yl = adr[R_YL];
	assign bm_wdata = (est == EScrWr) ? sc_wd : cdat;
	assign busy = est != EIdle || sp_pend || ep_pend;

	// PTB line buffer: word li of the current source line (registered read)
	always_ff @(posedge clk) begin
		if (ptb_take && p_need && !have && !li[10])
			lb[li[9:0]] <= fifo_q;
		lb_q <= lb[li[9:0]];
	end

	// ------------------------------------------------ STAT and FIFO
	logic [13:0] stat_d;
	logic [7:0]  sz_d;
	logic [5:0]  wp_d, rp_d, wa;
	always_comb begin
		stat_d = (stat | s_set) & ~s_clr;
		sz_d = sz; wp_d = wp; rp_d = rp;
		if (f_clr || (f_push && f_pre_clr)) begin
			wp_d = 6'd0; rp_d = 6'd0; sz_d = 8'd0;
			stat_d = (stat_d | S_ITR) & ~S_IRR;
		end
		wa = wp_d;
		if (f_push) begin
			wp_d = wp_d + 6'd1; sz_d = sz_d + 8'd1;
			stat_d = stat_d | S_IRR;
			stat_d = (sz_d < 8'd64) ? (stat_d | S_ITR) : (stat_d & ~S_ITR);
		end else if (f_pop && sz != 8'd0) begin
			rp_d = rp + 6'd1; sz_d = sz - 8'd1;
			stat_d = stat_d | S_ITR;
			stat_d = (sz_d != 8'd0) ? (stat_d | S_IRR) : (stat_d & ~S_IRR);
		end
	end
	always_ff @(posedge clk) begin
		if (!rst_n) begin stat <= 14'h3FFF; wp <= 6'd0; rp <= 6'd0; sz <= 8'd0; end
		else begin stat <= stat_d; wp <= wp_d; rp <= rp_d; sz <= sz_d; end
	end
	always_ff @(posedge clk) if (f_push) fifo[wa] <= f_wdata;
	assign intrreq = |({2'b00, stat} & adr[R_INT]);
	always_comb begin
		unique case (io_a)
			R_STAT:  io_q = {2'b00, stat};
			R_IDD:   io_q = fifo_q;
			default: io_q = adr[io_a];
		endcase
	end

	// ------------------------------------------------ register file
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			for (int i = 0; i < 64; i++) adr[i] <= 16'h0000;
		end else begin
			if (ev_svc) begin
				adr[R_OXI] <= adr[R_NXI]; adr[R_OYI] <= adr[R_NYI];
				adr[R_NXI] <= adr[R_PXI]; adr[R_NYI] <= adr[R_PYI];
			end
			if (ev_svc && adr[R_PYSC][15]) adr[R_PYSC] <= 16'h0000;
			if (io_wr && !init && io_a != R_STAT) begin
				if (io_a == R_PYSC) begin
					if (!io_d[13]) adr[R_PYSC] <= io_d | 16'h8000;
				end else if (io_a == R_CMD2) adr[R_CMD1] <= io_d;
				else if (sext_reg(io_a)) adr[io_a] <= {{2{io_d[13]}}, io_d[13:0]};
				else adr[io_a] <= io_d;
			end
		end
	end

	// chip selects and Viper registers
	always_ff @(posedge clk) begin
		if (!rst_n) begin ucs <= 4'h0; scs <= 4'h0; end
		else if (cs_we) begin ucs <= cs; scs <= cs; end
		else if (init) begin ucs <= 4'h0; scs <= 4'h0; end
		else if (io_wr && (io_a == R_CMD1 || io_a == R_CMD2) && io_d[10:8] == 3'd1 && !io_d[7]) begin
			if (io_d[7:0] == 8'h40) scs <= fifo_q[3:0];
			if (io_d[7:0] == 8'h60) ucs <= fifo_q[3:0];
		end else if (io_wr && io_a == R_ICS && io_d[10:8] == 3'd1 && !io_d[7]) begin
			if (io_d[7:0] == 8'h40) scs <= adr[R_IDS][3:0];
			if (io_d[7:0] == 8'h60) ucs <= adr[R_IDS][3:0];
		end
	end
	always_ff @(posedge clk) begin
		if (ld_v) begin
			for (int c = 0; c < 4; c++) if (ld_sel[c]) begin
				if (ld_z) unique case (ld_reg[3:2])
					2'd0: vdp[c][5'h0A] <= {16{ld_val[c]}};
					2'd1: vdp[c][5'h0F] <= {16{ld_val[c]}};
					2'd2: vdp[c][5'h0B] <= {16{ld_val[c]}};
					default: vdp[c][5'h0E] <= {16{ld_val[c]}};
				endcase
				else vdp[c][ld_reg] <= ld_val;
			end
		end else if (rop_take && r_src) begin
			for (int c = 0; c < 4; c++) begin
				vdp[c][5'h0A] <= n_src[c]; vdp[c][5'h08] <= n_m1[c]; vdp[c][5'h09] <= n_m2[c];
			end
		end
	end
	wire unused = &{vdp[0][0], vdp[1][0], vdp[2][0], vdp[3][0], ld_reg};
endmodule
