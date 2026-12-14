// VT340 machine, CPU pair: two 8031s (A = E57 host side, B = E24 graphics
// side) on one 12 MHz oscillator, the shared 64 KB DRAM, the A<->B link
// wire, the E16/E78/E58 PAL decodes, the colour map and the Adder
// (vt340_adder: registers, STAT, I/D FIFO and transfers, scan timing; the
// bitmap is an external port).
//
// Clocks (clk = 86.667 MHz): ce_osc 12 MHz NCO (both CPUs), ce_dot
// 32.3174 MHz NCO (the Adder's dot clock).
//
// CPU A XDATA: 0000-EFFF DRAM; F000-FFFF I/O (E78): P1.3 (NVREN L) low 2804
// NVR (AA8-0; E10 asserts its CS on the second rising edge of NVRCLK after
// NVREN falls, reads FFh before), else AA6 = 1 SCN2681 (AA3-0), AA6 = 0 2641
// ACIA (A1-0 = AA1-0, AA4 = 1 write, 0 read).  P1.5 high resets both serial
// chips.  2681 INTRN -> A INT0, 2641 interrupt -> A INT1 (active low unless
// ACIA_INT_ACTIVE_LOW = 0).  2681 IP6 = TVSYNC (vertical blank; tied low when
// IP6_TVSYNC = 0), IP5-0 = ip_n; OP7-0 = op, OP2 = 512KROM.
// Loader tap: image bytes 28000-2FFFF (E49 character ROM) go to pool 10000h.
// CPU B XDATA: 0000-EFFF DRAM, F000-FFFF DRAM while P3.5 (LASTBANKEN L) is
// low, else I/O on BA7-0 (E16): 00-3F Adder (bits 15:8 = P1 latch on write,
// driven onto the P1 pins after a read until B writes P1 or the Adder),
// 40-6F latches, 70-7F F072 control, 80-8F / A0-AF colour map bytes 0 / 1,
// 80-9F / A0-BF read back, E0/E1 control latches.
// CODE: A {e1,e2} at image offset 0; B 0000-7FFF e3 (10000h), 8000-FFFF
// e4 (18000h) when P3.3 = 1, else e5 (20000h).
//
// Link wire = A P3.5 & B P1.1.  A P1.0 (RESET H) holds B in reset; B leaves
// reset on a us boundary.  A P1.1 = MDA, B P1.2 = MDB.  E58 (16R8 on the
// oscillator) with the E59 stage on ARD L / BRD L: while MDA is high its slot
// counter parks on B's reads and pin 13 drops CPU A oscillator pulses
// (CPUACLK = NOR(CPUCLK, pin 13)) until A's reads end in the counter's lock
// state; A T0 = HBSEL L = lock indicator.  MDA low: counter free-runs, pin 13
// low.  DRAM service is the arbiter below, not E58's slots.
// B T0 = HSYNC L, B INT0 = INTRREQ L (STAT & INT); B I/O waits while the Adder
// engine runs; B P1.0 = TVIDSTA while
// F0E0 & 50h = 50h (TVIDSTA_MODE 0: high TVIDSTA_US per frame at scan 0;
// 2: low 16670 us of every 16677 us).
//
// DRAM: pool port A (2-clock read), round-robin between the CPUs.
// Model strap (vt330, static): VT340 grounds A P1.7 and NVRCLK = P1.6; on the
// VT330 P1.7 is NVRCLK and P1.6 stays high (A stores E795 = 1: VT330 Set-Up
// title and graphics; P1.6 low gives E795 = 2, which draws no graphics), two
// planes, grey map in colour map byte 0.
`default_nettype none

module vt340_core #(
	parameter int TVIDSTA_MODE = 0,
	parameter int TVIDSTA_US   = 7,
	parameter bit USE_512KROM  = 1'b0,
	parameter bit IP6_TVSYNC   = 1'b1,
	parameter bit ACIA_INT_ACTIVE_LOW = 1'b1,
	parameter logic [23:0] OSC_INC = 24'd2323014,
	parameter logic [23:0] DOT_INC = 24'd6256108,
	// bench only: with +instant, every clock enable stops while the Adder is busy
	parameter bit BENCH_INSTANT = 1'b0
) (
	input  logic        clk,
	input  logic        rst_n,

	// code, byte offset in the 192 KB image (req/ack)
	output logic        ca_req,
	output logic [17:0] ca_addr,
	input  logic        ca_ack,
	input  logic [7:0]  ca_data,
	output logic        cb_req,
	output logic [17:0] cb_addr,
	input  logic        cb_ack,
	input  logic [7:0]  cb_data,

	// shared DRAM in the pool (port A)
	output logic [16:0] pool_a,
	output logic        pool_we,
	output logic [7:0]  pool_d,
	input  logic [7:0]  pool_qa,

	// LK201 on CPU A's UART, locator (VSXXX mouse) on B's
	input  logic        kbd_rxd,
	output logic        kbd_txd,
	input  logic        loc_rxd,
	output logic        loc_txd,

	// serial: 2681 channel A (Comm1), B (Comm2), 2641 (printer)
	input  logic        x1_ce,          // 3.6864 MHz
	input  logic        du_rxd_a,
	output logic        du_txd_a,
	input  logic        du_rxd_b,
	output logic        du_txd_b,
	input  logic [5:0]  ip_n,           // 2681 IP5-0 pins
	output logic [7:0]  op,             // 2681 OP7-0 pins
	output logic [6:0]  fmt_a,
	output logic [6:0]  fmt_b,
	input  logic        prt_rxd,
	output logic        prt_txd,
	input  logic        prt_dsr_n,      // A P1.2
	output logic        prt_dtr_n,
	output logic        prt_rts_n,
	output logic [6:0]  prt_fmt,

	// NVR host port
	input  logic [8:0]  nvr_addr,
	input  logic        nvr_we,
	input  logic [7:0]  nvr_wdata,
	output logic [7:0]  nvr_rdata,
	output logic        nvr_wrote,

	// ROM download tap (CPUs in reset)
	input  logic        ld_we,
	input  logic [17:0] ld_addr,
	input  logic [7:0]  ld_data,

	// video: RGB888 and syncs registered on ce_dot; mono = colour map mono gun
	input  logic        vt330,
	input  logic        mono,
	output logic [7:0]  vid_r,
	output logic [7:0]  vid_g,
	output logic [7:0]  vid_b,
	output logic        ce_osc,
	output logic        ce_pix,
	output logic        hsync_n,
	output logic        vsync_n,
	output logic        hblank,
	output logic        vblank,
	output logic [9:0]  dot,            // Adder timing, from hsync start
	output logic [9:0]  scan,
	// scan-out bitmap reads (same layout as bm_*); req held until ack
	output logic        vid_req,
	output logic [19:0] vid_addr,
	input  logic [31:0] vid_rdata,
	input  logic        vid_ack,

	// bitmap (4 planes x 8 pixels at {y, x[9:3]}); req held until ack
	output logic        bm_req,
	output logic        bm_we,
	output logic [19:0] bm_addr,
	output logic [31:0] bm_wdata,
	input  logic [31:0] bm_rdata,
	input  logic        bm_ack,
	output logic        link,           // wire level as both CPUs read it
	output logic        b_reset,
	output logic [2:0]  dbg_a_iosel     // {NVR, 2681, 2641} of the current A I/O access
);
	// ---------------------------------------------------------- clocks
	logic [23:0] osc_acc, dot_acc;
	logic        osc_c, dot_c;
	logic        freeze;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			osc_acc <= 24'd0; osc_c <= 1'b0; dot_acc <= 24'd0; dot_c <= 1'b0;
		end else if (!freeze) begin
			{osc_c, osc_acc} <= {1'b0, osc_acc} + {1'b0, OSC_INC};
			{dot_c, dot_acc} <= {1'b0, dot_acc} + {1'b0, DOT_INC};
		end
	end
	assign ce_osc = osc_c && !freeze;
	wire ce_dot = dot_c && !freeze;

	// microsecond tick (12 oscillator periods)
	logic [3:0] us_div;
	logic       us_ce;
	always_ff @(posedge clk) begin
		if (!rst_n) us_div <= 4'd0;
		else if (ce_osc) us_div <= (us_div == 4'd11) ? 4'd0 : us_div + 4'd1;
	end
	assign us_ce = ce_osc && us_div == 4'd11;

	// ------------------------------------------------------------ CPUs
	logic [15:0] a_pc, a_xaddr, b_pc, b_xaddr;
	logic [7:0]  a_xdout, a_xdin, b_xdout, b_xdin;
	logic        a_xwr, a_xrd, a_xack, b_xwr, b_xrd, b_xack;
	logic [7:0]  a_p1_o, a_p3_o, b_p1_o, b_p3_o, a_p3_i, b_p1_i, b_p3_i;
	logic        b_p1_wr;
	logic        hbsel_n, intrreq_n, cstatus;
	logic        t_hsync_n, t_vsync_n, t_hblank, t_vblank;   // Adder timing

	// Justification: (reg-a) B reset, released on a us boundary
	logic b_reset_q;
	always_ff @(posedge clk) begin
		if (!rst_n) b_reset_q <= 1'b1;
		else if (us_ce) b_reset_q <= a_p1_o[0];
	end
	assign b_reset = b_reset_q;
	wire b_rst_n = rst_n && !b_reset;
	logic a_osc, a_rd_n, b_rd_n, b_wr_n;

	// A: P1 = {strap (VT340 01, VT330 10), 1, 1, 1, PTRDSR L, 1, 1},
	// P3 = {1, 1, wire, HBSEL L, INT1, INT0, 1 (TXD), RXD}
	logic du_intr_n, ac_int;
	wire  ac_int_n = ACIA_INT_ACTIVE_LOW ? !ac_int : ac_int;
	assign a_p3_i = {2'b11, link, hbsel_n, ac_int_n, du_intr_n, 1'b1, kbd_rxd};

	mcs51 #(.IRAM_AW(7), .HAS_T2(1'b0), .XCH_PORT_LATCH(1'b1), .NMOS_PCON(1'b1)) u_a (
		.clk, .ce(1'b1), .rst_n, .osc_ce(a_osc),
		.code_addr(a_pc), .code_req(ca_req), .code_ack(ca_ack), .code_data(ca_data),
		.xaddr(a_xaddr), .xdout(a_xdout), .xwr(a_xwr), .xrd(a_xrd), .xack(a_xack), .xdin(a_xdin),
		.p0_i(8'hFF), .p1_i({vt330, 4'b1111, prt_dsr_n, 2'b11}), .p2_i(8'hFF), .p3_i(a_p3_i),
		.p0_o(), .p1_o(a_p1_o), .p2_o(), .p3_o(a_p3_o), .p1_wr(), .rd_n(a_rd_n), .wr_n(),
		.dbg_fetch(), .dbg_pc(), .dbg_int(), .dbg_iram_hi(), .dbg_hold()
	);
	assign ca_addr = {2'b00, a_pc};
	assign kbd_txd = a_p3_o[1];

	// B: P3 = {1, 1, LASTBANKEN, HSYNC L (T0), ROMBANK1, INTRREQ L, TXD, RXD}.
	// The self-test at 1340 counts HSYNC on T0 for 3084 cycles after an HSYNC
	// fall seen by JB and needs exactly 61h: pin reads at S5P1 (PIN_S5P1).
	assign b_p3_i = {3'b111, t_hsync_n, 1'b1, intrreq_n, 1'b1, loc_rxd};

	mcs51 #(.IRAM_AW(7), .HAS_T2(1'b0), .XCH_PORT_LATCH(1'b1), .NMOS_PCON(1'b1), .PIN_S5P1(1'b1)) u_b (
		.clk, .ce(1'b1), .rst_n(b_rst_n), .osc_ce(ce_osc),
		.code_addr(b_pc), .code_req(cb_req), .code_ack(cb_ack), .code_data(cb_data),
		.xaddr(b_xaddr), .xdout(b_xdout), .xwr(b_xwr), .xrd(b_xrd), .xack(b_xack), .xdin(b_xdin),
		.p0_i(8'hFF), .p1_i(b_p1_i), .p2_i(8'hFF), .p3_i(b_p3_i),
		.p0_o(), .p1_o(b_p1_o), .p2_o(), .p3_o(b_p3_o), .p1_wr(b_p1_wr), .rd_n(b_rd_n), .wr_n(b_wr_n),
		.dbg_fetch(), .dbg_pc(), .dbg_int(), .dbg_iram_hi(), .dbg_hold()
	);

	assign loc_txd = b_p3_o[1];

	// B code banking (ROMBANK1 L = P3.3; 512KROM = 2681 OP2, high after reset)
	wire rom512k = op[2];
	wire bank_e4 = USE_512KROM ? (b_p3_o[3] && rom512k) : b_p3_o[3];
	always_comb begin
		if (!b_pc[15])    cb_addr = {3'b010, b_pc[14:0]};
		else if (bank_e4) cb_addr = {3'b011, b_pc[14:0]};
		else              cb_addr = {3'b100, b_pc[14:0]};
	end

	// --------------------------------------------------------- decode
	wire a_req = a_xrd || a_xwr;
	wire b_req = b_xrd || b_xwr;
	wire a_io  = a_xaddr[15:12] == 4'hF;                        // AIOSEL
	wire b_io  = b_xaddr[15:12] == 4'hF && b_p3_o[5];           // BIOSEL (LASTBANKEN L high)
	wire nvren_n = a_p1_o[3];

	// E78: device selects of an A I/O cycle
	wire a_iocyc = a_req && a_io;
	assign dbg_a_iosel = {a_iocyc && !nvren_n, a_iocyc && a_xaddr[6] && nvren_n,
	                      a_iocyc && !a_xaddr[6] && nvren_n};

	// E16: B I/O selects on BA7-4
	wire [7:0] ba = b_xaddr[7:0];
	wire b_adder = ba[7:6] == 2'b00;
	wire b_cntl  = ba[7:4] == 4'h7;
	wire b_map0w = ba[7:4] == 4'h8;
	wire b_map1w = ba[7:4] == 4'hA;
	wire b_en0   = ba[7:5] == 3'b100;
	wire b_en1   = ba[7:5] == 3'b101;
	wire b_e0    = ba[7:4] == 4'hE && !ba[0];

	// ------------------------------------------------- DRAM arbiter
	// Justification: (reg-a) grant state, owner and last owner for round-robin
	typedef enum logic [1:0] {DIdle, DRam, DOut, DAck} dst_e;
	dst_e dst;
	logic d_own_b, d_last_b, a_dack, b_dack;
	logic [7:0] d_q;
	logic [16:0] arb_a;
	logic        arb_we;
	logic [7:0]  arb_d;
	wire a_dreq = a_req && !a_io && !a_xack;
	wire b_dreq = b_req && !b_io && !b_xack;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			dst <= DIdle; d_own_b <= 1'b0; d_last_b <= 1'b0; arb_we <= 1'b0;
			arb_a <= 17'd0; arb_d <= 8'h00; a_dack <= 1'b0; b_dack <= 1'b0; d_q <= 8'h00;
		end else begin
			a_dack <= 1'b0; b_dack <= 1'b0; arb_we <= 1'b0;
			unique case (dst)
				DIdle: if ((a_dreq && !a_dack) || (b_dreq && !b_dack)) begin
					logic pick_b;
					pick_b = (b_dreq && !b_dack) && (!(a_dreq && !a_dack) || !d_last_b);
					d_own_b <= pick_b; d_last_b <= pick_b;
					arb_a <= {1'b0, pick_b ? b_xaddr : a_xaddr};
					arb_d <= pick_b ? b_xdout : a_xdout;
					arb_we <= pick_b ? b_xwr : a_xwr;
					dst <= DRam;
				end
				DRam: dst <= DOut;
				DOut: dst <= DAck;
				DAck: begin
					d_q <= pool_qa;
					if (d_own_b) b_dack <= 1'b1; else a_dack <= 1'b1;
					dst <= DIdle;
				end
				default: dst <= DIdle;
			endcase
		end
	end

		// loader tap: E49 (image 28000-2FFFF) to pool 10000-17FFF
	wire ld_crom = ld_we && ld_addr[17:15] == 3'b101;
	assign pool_a  = ld_crom ? {2'b10, ld_addr[14:0]} : arb_a;
	assign pool_we = ld_crom || arb_we;
	assign pool_d  = ld_crom ? ld_data : arb_d;

// --------------------------------------------------------- A I/O
	// Strobes on the first clock of the access (a_iofire); data registered
	// then (2681, 2641) or by the NVR array, returned with the ack.
	logic       a_ioack;
	wire        a_iofire = a_req && a_io && !a_ioack && !a_xack;
	always_ff @(posedge clk) begin
		if (!rst_n) a_ioack <= 1'b0;
		else a_ioack <= a_iofire;
	end
	assign a_xack = a_ioack || a_dack;

	// E10: two flip-flops cleared while NVREN L is high, clocked by NVRCLK
	// Justification: (reg-a) E10 state and the NVRCLK level for its edge
	logic [1:0] e10;
	logic       nvrclk_q;
	wire        nvrclk = vt330 ? a_p1_o[7] : a_p1_o[6];
	always_ff @(posedge clk) begin
		if (!rst_n) begin e10 <= 2'b00; nvrclk_q <= 1'b1; end
		else begin
			nvrclk_q <= nvrclk;
			if (nvren_n) e10 <= 2'b00;
			else if (nvrclk && !nvrclk_q) e10 <= {e10[0], 1'b1};
		end
	end
	wire nvr_cs = e10[1];

	wire sel_nvr  = !nvren_n;
	wire sel_2681 = nvren_n && a_xaddr[6];
	wire sel_2641 = nvren_n && !a_xaddr[6];
	wire du_rst   = !rst_n || a_p1_o[5];
	logic [7:0] du_rdata, ac_rdata, nvr_q, a_ioq;
	logic       a_nvr_q, a_cs_q;

	scn2681 u_duart (
		.clk, .rst(du_rst), .x1_ce,
		.addr(a_xaddr[3:0]), .rd(a_iofire && a_xrd && sel_2681), .wr(a_iofire && a_xwr && sel_2681),
		.wdata(a_xdout), .rdata(du_rdata),
		.rxd_a(du_rxd_a), .rxd_b(du_rxd_b), .txd_a(du_txd_a), .txd_b(du_txd_b),
		.ip({IP6_TVSYNC ? t_vblank : 1'b0, ip_n}), .op, .intr_n(du_intr_n), .fmt_a, .fmt_b
	);
	scn2641 u_acia (
		.clk, .rst(du_rst), .x1_ce,
		.addr(a_xaddr[1:0]),
		.rd(a_iofire && a_xrd && sel_2641 && !a_xaddr[4]), .wr(a_iofire && a_xwr && sel_2641 && a_xaddr[4]),
		.wdata(a_xdout), .rdata(ac_rdata),
		.rxd(prt_rxd), .txd(prt_txd), .dtr_n(prt_dtr_n), .rts_n(prt_rts_n), .intr(ac_int),
		.fmt(prt_fmt)
	);
	x2804 u_nvr (
		.clk, .addr(a_xaddr[8:0]), .wr(a_iofire && a_xwr && sel_nvr && nvr_cs),
		.wdata(a_xdout), .q(nvr_q), .wrote(nvr_wrote),
		.h_addr(nvr_addr), .h_we(nvr_we), .h_wdata(nvr_wdata), .h_rdata(nvr_rdata)
	);
	// Justification: (reg-a) read data of the access in flight
	always_ff @(posedge clk) begin
		if (a_iofire) begin
			a_nvr_q <= sel_nvr; a_cs_q <= nvr_cs;
			a_ioq <= sel_2681 ? du_rdata : (!a_xaddr[4] ? ac_rdata : 8'hFF);
		end
	end
	assign a_xdin = a_dack ? d_q : (a_nvr_q ? (a_cs_q ? nvr_q : 8'hFF) : a_ioq);

	// ----------------------------------------------------- B I/O
	// Justification: (reg-a) Adder registers, latches, colour map
	logic [7:0]  cmap0 [16], cmap1 [16];
	logic [7:0]  f072, f0e0;
	logic        b_ioack, hold;
	logic [7:0]  hold_hi, b_iod;
	logic [15:0] adr_rd;
	logic        adr_busy, intrreq;
	// the Adder engine finishes before any further B I/O (the model's is instant)
	wire         b_iofire = b_req && b_io && !b_ioack && !b_xack && !adr_busy;
	generate if (BENCH_INSTANT) begin : g_instant
		logic en;
		initial en = $test$plusargs("instant");
		assign freeze = en && adr_busy;
	end else begin : g_timed
		assign freeze = 1'b0;
	end endgenerate

	always_ff @(posedge clk) begin
		if (!b_rst_n) begin
			b_ioack <= 1'b0; hold <= 1'b0; hold_hi <= 8'hFF; b_iod <= 8'hFF;
			f072 <= 8'hFF; f0e0 <= 8'h00;
		end else begin
			b_ioack <= b_iofire;
			if (b_p1_wr) hold <= 1'b0;
			if (b_iofire) begin
				b_iod <= 8'hFF;
				if (b_adder) begin
					if (b_xwr) hold <= 1'b0;
					else begin hold <= 1'b1; hold_hi <= adr_rd[15:8]; b_iod <= adr_rd[7:0]; end
				end else if (b_en0) b_iod <= {4'hF, cmap0[ba[3:0]][3:0]};
				else if (b_en1) b_iod <= cmap1[ba[3:0]];
				if (b_xwr && b_cntl) f072 <= b_xdout;
				if (b_xwr && b_e0) f0e0 <= b_xdout;
			end
		end
	end
	always_ff @(posedge clk) begin
		if (b_iofire && b_xwr && b_map0w) cmap0[ba[3:0]] <= b_xdout;
		if (b_iofire && b_xwr && b_map1w) cmap1[ba[3:0]] <= b_xdout;
	end

	logic [15:0] d_pyof, d_xl, d_yl;
	// Adder: reset at power-up and when F072.7 (INIT) falls
	vt340_adder u_adder (
		.clk, .rst_n, .ce_dot,
		.io_wr(b_iofire && b_xwr && b_adder), .io_rd(b_iofire && b_xrd && b_adder),
		.io_a(ba[5:0]), .io_d({b_p1_o, b_xdout}), .io_q(adr_rd), .busy(adr_busy),
		.init(b_iofire && b_xwr && b_cntl && f072[7] && !b_xdout[7]),
		.cs_we(b_iofire && b_xwr && b_cntl), .cs(b_xdout[3:0]), .intrreq,
		.hsync_n(t_hsync_n), .vsync_n(t_vsync_n), .hblank(t_hblank), .vblank(t_vblank), .dot, .scan,
		.d_pyof, .d_xl, .d_yl,
		.bm_req, .bm_we, .bm_addr, .bm_wdata, .bm_rdata, .bm_ack
	);
	logic [3:0] map_idx;
	vt340_video u_video (
		.clk, .rst_n, .ce_dot, .hsync_n_i(t_hsync_n), .vsync_n_i(t_vsync_n), .hblank_i(t_hblank),
		.vblank_i(t_vblank), .scan, .pyof(d_pyof), .xl(d_xl), .yl(d_yl), .vid_req, .vid_addr, .vid_rdata, .vid_ack,
		.map_idx, .map_q({cmap0[map_idx], cmap1[map_idx]}), .mono, .vt330,
		.gmap(cmap0[0]),
		.r(vid_r), .g(vid_g), .b(vid_b), .hsync_n, .vsync_n, .hblank, .vblank
	);
	assign ce_pix = ce_dot;
	assign intrreq_n = !intrreq;
	assign b_xack = b_ioack || b_dack;
	assign b_xdin = b_dack ? d_q : b_iod;

	// B P1 pins: {DAT15-10, DAT9 = wire, DAT8 = CSTATUS}
	logic tvidsta;
	assign cstatus = ((f0e0 & 8'h50) == 8'h50) ? tvidsta : (!hold || hold_hi[0]);
	assign b_p1_i = {hold ? hold_hi[7:2] : 6'h3F, link, cstatus};

	// ------------------------------------------------------ timing
	// TVIDSTA
	logic [14:0] tv_us;
	always_ff @(posedge clk) begin
		if (!rst_n) tv_us <= 15'd0;
		else if (TVIDSTA_MODE == 0 && ce_dot && dot == 10'd1023 && scan == 10'd525) tv_us <= 15'd0;
		else if (us_ce) begin
			if (TVIDSTA_MODE == 2 && tv_us == 15'd16676) tv_us <= 15'd0;
			else if (tv_us != 15'h7FFF) tv_us <= tv_us + 15'd1;
		end
	end
	assign tvidsta = (TVIDSTA_MODE == 2) ? tv_us >= 15'd16670 : tv_us < 15'(TVIDSTA_US);

	// --------------------------------------------------- link wire
	assign link = a_p3_o[5] && b_p1_o[1];

	// ------------------------------------------------------- E59, E58
	// Justification: (reg-a) E59 flip-flops and the E58 registered pins
	logic ards, brds, s0, mdlah, mras, mux, mcr, wds, hbsel_q, biosel_q;
	wire bale = b_rd_n && b_wr_n, mda = a_p1_o[1], mdb = b_p1_o[2];
	// PBIOSEL, BA11: B's last bus address (only used with MDA low, unobserved)
	wire pbiosel = !(!bale && b_xaddr[15:12] == 4'hF), lben = b_p3_o[5], ba11 = b_xaddr[11];
	// pin 13, next state: a high pin drops the CPU A pulse of this period.  The
	// E58/E59 terms only change on ce_osc (pulses >= 7 clk apart), so mcr_d is
	// registered every clk (MDA/MDB at most 1 clk stale).
	wire mcr_d = !(!mda || s0 && mdlah && !mux && mdb || !ards && mdb || mdb && !wds || !mdb && wds
	               || ards && !mdb);
	// Justification: (reg-b) pin 13 next state off the CPU A enable path
	logic pin13_d;
	always_ff @(posedge clk) begin
		if (!rst_n) pin13_d <= 1'b0;
		else pin13_d <= mcr_d;
	end
	assign a_osc = ce_osc && !pin13_d;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			ards <= 1'b1; brds <= 1'b1;
			s0 <= 1'b1; mdlah <= 1'b1; mras <= 1'b1; mux <= 1'b1; mcr <= 1'b1; wds <= 1'b1;
			hbsel_q <= 1'b1; biosel_q <= 1'b1;
		end else if (ce_osc) begin
			ards <= a_rd_n; brds <= b_rd_n;
			s0 <= !(s0 && brds || s0 && !mda);
			mdlah <= !(s0 && brds && !mdlah || !s0 && brds && mdlah || brds && mras
			           || s0 && !mdlah && !mda || !s0 && mdlah && !mda || mras && !mda);
			mras <= !(!brds && mda || !s0 && !mdlah || s0 && !mras);
			mux <= !(!s0 && brds && !mux || s0 && brds && mras && mux || brds && !mras && !mux
			         || !s0 && !mda && !mux || s0 && mras && !mda && mux || !mras && !mda && !mux);
			hbsel_q <= !(ards && s0 && mdlah && mda && !mux && wds || brds && mda && !hbsel_q && !mcr
			             || !bale && !mda && !pbiosel && lben && ba11);
			biosel_q <= !(!bale && !mda && !pbiosel && lben);
			mcr <= pin13_d;
			wds <= !(ards && mda || mdlah && !mda);
		end
	end
	assign hbsel_n = hbsel_q;
	/* verilator lint_off UNUSEDSIGNAL */
	// pins and latch bits for the peripherals and the Viper selects (later)
	wire unused = &{biosel_q, a_p1_o, a_p3_o, b_p3_o, f072, hold_hi[1], ld_addr[15]};
	/* verilator lint_on UNUSEDSIGNAL */
endmodule
