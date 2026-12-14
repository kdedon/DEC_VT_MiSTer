// VT320 system module: 8031 at 13.18 MHz, 64 KB firmware ROM (external,
// through the shared line cache), DC7081 video/memory chip (8K x 16 SRAM as
// two byte planes in the block-RAM pool, write-only registers, raster) and
// SCN2681 DUART.  The ER5911 NVR (DUART OP4-6 / IP3-4) and the LK201 are
// outside, shared with the other machines.
//
// One clock domain, clk = 86.67 MHz:
//   ce_dot  NCO        26.366 MHz dot clock (DC7081 crystal)
//   ce_cpu  ce_dot / 2 8031 XTAL (CPUCLK), machine cycle = 24 dots
//   ce_x1   NCO 3.6864 MHz, or OSC/7 = 3.767 MHz (DUART X1)
//
// XDATA map (MOVX):
//   0000-7FFF SRAM: A14 = plane (0 A, 1 B), A12-A0 = word, A13 ignored.
//             A read returns the byte latched by the previous SRAM read,
//             then latches the addressed byte (DC7081 read pipeline);
//             writes leave the latch alone.
//   8000-CFFF nothing (FF)
//   D000-DFFF DUART (A3-A0)
//   E000 scroll, E800 scroll-region top, F000 its end, F800 (FC00) mode;
//             write only, reads FF.  E000 bits 5-4 pick what CMMCLK (DUART
//             X1 and P3.5) carries: 11 the X1 clock, 10 HSYNC, 00 VIDEO1,
//             01 VIDEO2 (power-up tests count it on T1).  Here the DUART
//             always gets the X1 clock.
// Board: international (P1.1 open): P1.5 RS232EN picks DB25 (DTR on OP1)
// or MMJ (DTR on P1.7); IP2 speed indicator off; printer DTR held on.
// Pool map: 0000-1FFF plane A, 2000-3FFF plane B.
`default_nettype none

module vt320_core (
	input  logic        clk,
	input  logic        rst_n,

	// firmware code bus (line cache)
	output logic        code_req,
	output logic [15:0] code_addr,
	input  logic        code_ack,
	input  logic [7:0]  code_data,

	// block-RAM pool: port A CPU (data 2 clocks after the address), port B video (1 clock)
	output logic [13:0] pool_a,
	output logic        pool_we,
	output logic [7:0]  pool_d,
	input  logic [7:0]  pool_q,
	output logic [13:0] vb_addr,
	input  logic [7:0]  vb_q,

	input  logic        cfg_x1_exact,   // DUART X1: 1 = 3.6864 MHz, 0 = OSC/7

	// video
	output logic        ce_pix,
	output logic [1:0]  pix,
	output logic        hs,
	output logic        vs,
	output logic        hblank,
	output logic        vblank,

	// host port (DUART A)
	input  logic        host_rxd,
	output logic        host_txd,
	input  logic        host_cts_n,
	input  logic        host_dsr_n,
	input  logic        host_cd_n,
	output logic        host_rts_n,
	output logic        host_dtr_n,
	// printer (DUART B)
	input  logic        aux_rxd,
	output logic        aux_txd,
	input  logic        aux_dsr_n,
	output logic        aux_dtr_n,
	output logic [6:0]  host_fmt,
	output logic [6:0]  aux_fmt,
	output logic [63:0] geom,           // {rows, columns} for Comm1 (low word), 0 = unknown

	// LK201 line (8031 UART)
	input  logic        kbd_rxd,
	output logic        kbd_txd,

	// ER5911
	output logic        nvr_cs,
	output logic        nvr_sk,
	output logic        nvr_di,
	input  logic        nvr_do,
	input  logic        nvr_rdy,

	output logic        ce_cpu,
	output logic        dbg_fetch,
	output logic [15:0] dbg_pc,
	output logic        dbg_hold
);

	// ---------------------------------------------------------- enables
	// 26.366 MHz = 5104016 / 2^24 of 86.6667 MHz; 3.6864 MHz = 713627 / 2^24
	logic [23:0] nco_dot, nco_x1;
	logic        cpu_ph;
	logic [2:0]  div7;
	wire  [24:0] dot_sum = {1'b0, nco_dot} + 25'd5104016;
	wire  [24:0] x1_sum = {1'b0, nco_x1} + 25'd713627;
	wire         ce_dot = dot_sum[24];
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			nco_dot <= 24'd0; nco_x1 <= 24'd0; cpu_ph <= 1'b0; div7 <= 3'd0;
		end else begin
			nco_dot <= dot_sum[23:0];
			nco_x1 <= x1_sum[23:0];
			if (ce_dot) begin
				cpu_ph <= !cpu_ph;
				div7 <= (div7 == 3'd6) ? 3'd0 : div7 + 3'd1;
			end
		end
	end
	assign ce_cpu = ce_dot && cpu_ph;
	assign ce_pix = ce_dot;
	wire ce_x1 = cfg_x1_exact ? x1_sum[24] : (ce_dot && div7 == 3'd6);

	// --------------------------------------------------------------- CPU
	logic [15:0] xaddr;
	logic        xwr, xrd, xack;
	logic [7:0]  xdout, xdin;
	logic [7:0]  p0_o, p1_o, p2_o, p3_o;
	logic [7:0]  p1_i, p3_i;

	mcs51 #(.IRAM_AW(7), .HAS_T2(1'b0)) u_cpu (
		.clk, .ce(1'b1), .rst_n, .osc_ce(ce_cpu),
		.code_addr, .code_req, .code_ack, .code_data,
		.xaddr, .xdout, .xwr, .xrd, .xack, .xdin,
		.p0_i(8'hFF), .p1_i, .p2_i(8'hFF), .p3_i,
		.p0_o, .p1_o, .p2_o, .p3_o, .p1_wr(), .rd_n(), .wr_n(),
		.dbg_fetch, .dbg_pc, .dbg_int(), .dbg_iram_hi(), .dbg_hold
	);

	// --------------------------------------------------------- XDATA bus
	wire sel_ram   = !xaddr[15];
	wire sel_duart = xaddr[15:12] == 4'hD;
	wire sel_regs  = xaddr[15:13] == 3'b111;
	// one strobe per access; data and xack two clocks later
	logic xp1;
	wire  xstb = (xrd || xwr) && !xp1 && !xack;
	logic ram_rd_q;
	logic [7:0] io_q, rd_latch, duart_rdata;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			xp1 <= 1'b0; xack <= 1'b0; ram_rd_q <= 1'b0; io_q <= 8'hFF; rd_latch <= 8'hFF;
		end else begin
			xp1 <= xstb;
			xack <= xp1;
			if (xstb) begin
				ram_rd_q <= sel_ram && xrd;
				io_q <= sel_duart ? duart_rdata : 8'hFF;
			end
			if (xack && ram_rd_q) rd_latch <= pool_q;
		end
	end
	assign xdin = ram_rd_q ? rd_latch : io_q;

	assign pool_a  = {xaddr[14], xaddr[12:0]};
	assign pool_we = xstb && xwr && sel_ram;
	assign pool_d  = xdout;

	// DC7081 registers
	logic [7:0] r_scroll, r_top, r_bot, r_mode;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			r_scroll <= 8'hF0; r_top <= 8'h00; r_bot <= 8'h19; r_mode <= 8'h10;
		end else if (xstb && xwr && sel_regs) begin
			unique case (xaddr[12:11])
				2'd0: r_scroll <= xdout;
				2'd1: r_top <= xdout;
				2'd2: r_bot <= xdout;
				2'd3: r_mode <= xdout;
			endcase
		end
	end

	// ------------------------------------------------------------ video
	logic vsync_cpu, hsync_cpu;
	dc7081_video u_video (
		.clk, .rst_n, .ce_dot,
		.scroll(r_scroll), .top(r_top), .bot(r_bot), .mode(r_mode),
		.vb_addr, .vb_q,
		.pix, .hs, .vs, .hblank, .vblank, .vsync_cpu, .hsync_cpu
	);

	logic [63:0] geom_both;
	dc7166_geom u_geom (.clk, .rst_n, .blank(r_mode[4]), .c132_1(r_mode[0]), .c132_2(1'b0),
		.rh_1(4'd0), .rh_2(4'd0), .geom(geom_both));
	assign geom = {32'd0, geom_both[31:0]};

	// -------------------------------------------------------- DUART
	logic [7:0] op;
	logic       intr_n;
	wire duart_rst = !rst_n || p1_o[3];
	scn2681 u_duart (
		.clk, .rst(duart_rst), .x1_ce(ce_x1),
		.addr(xaddr[3:0]), .rd(xstb && xrd && sel_duart), .wr(xstb && xwr && sel_duart),
		.wdata(xdout), .rdata(duart_rdata),
		.rxd_a(host_rxd), .rxd_b(aux_rxd), .txd_a(host_txd), .txd_b(aux_txd),
		.ip({host_cd_n, aux_dsr_n, nvr_rdy, nvr_do, 1'b1, host_dsr_n, host_cts_n}),
		.op, .intr_n, .fmt_a(host_fmt), .fmt_b(aux_fmt)
	);
	assign host_rts_n = op[0];
	assign host_dtr_n = p1_o[5] ? op[1] : p1_o[7];
	assign aux_dtr_n = 1'b0;
	assign nvr_cs = op[4];
	assign nvr_sk = op[5];
	assign nvr_di = op[6];

	// ---------------------------------------------------- 8031 port pins
	// P1.4 strap = 0; P1.1 reads 1 (the ROM checksum needs it).
	// P3.5 = CMMCLK.
	// X1 square wave: one falling edge per ce_x1
	wire x1_lvl = cfg_x1_exact ? nco_x1[23] : div7 < 3'd4;
	wire video1 = pix == 2'd1 || pix == 2'd2;
	wire cmclk = r_scroll[5] ? (r_scroll[4] ? x1_lvl : hsync_cpu) : (r_scroll[4] ? pix[1] : video1);
	assign p1_i = 8'b1110_1111;
	assign p3_i = {2'b11, cmclk, 1'b1, intr_n, vsync_cpu, 1'b1, kbd_rxd};
	assign kbd_txd = p3_o[1];

	logic unused;
	assign unused = ^{p0_o, p2_o, p1_o[6], p1_o[4], p1_o[2:0], p3_o[7:2], p3_o[0], op[7], op[3:2], geom_both[63:32]};

endmodule
