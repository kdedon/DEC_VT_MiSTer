// VT420 system module: 8031 at 14.44 MHz, 128 KB banked firmware ROM
// (external, through the shared line cache), DC7166 (64 KB VRAM, 32 KB
// SRAM in the shared block-RAM pool, registers, raster) and SCN2681 DUART.
// The ER5911 NVR (DUART OP4-6 / IP3-4) and the LK201 are outside, shared
// with the other machines.
//
// One clock domain, clk = 86.67 MHz:
//   ce_cpu  clk/6   8031 XTAL (14.44 MHz, MC = 72 clk)
//   ce_dot  clk/2   dot clock (43.33 MHz)
//   ce_x1   NCO     DUART X1 3.6864 MHz
//
// XDATA map (MOVX):
//   0000-7DFF VRAM (7FF3.4 swaps CPU pages 02/03), 7E00-7FDF VRAM,
//   7FE0-7FEF DUART, 7FF0-7FFF DC7166 registers,
//   8000-FFFF SRAM, or VRAM 8000-FFFF when 7FF5.5 = 1.
// CODE (PSEN): ROM[{7FF5.2, addr}]; a
// cache miss can hold the 8031's oscillator.
// Pool map: 00000-0FFFF VRAM, 10000-17FFF SRAM.
`default_nettype none

module vt420_core #(
	parameter int VA0 = 114
) (
	input  logic        clk,
	input  logic        rst_n,

	// firmware code bus (line cache): {slot, bank, addr}
	output logic        c_req,
	output logic [18:0] c_addr,
	input  logic        c_ack,
	input  logic [7:0]  c_data,

	// block-RAM pool: port A CPU (data 2 clocks after the address), port B video (1 clock)
	output logic [16:0] pool_a,
	output logic        pool_we,
	output logic [7:0]  pool_d,
	input  logic [7:0]  pool_q,
	output logic [16:0] pool_b,
	input  logic [7:0]  vram_qb,

	// configuration
	input  logic        cfg_ww,         // P1.6: 1 worldwide, 0 North American
	input  logic        cfg_x1_exact,   // DUART X1: 1 = 3.6864 MHz, 0 = OSC/12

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
	// printer / second host (DUART B)
	input  logic        aux_rxd,
	output logic        aux_txd,
	input  logic        aux_dsr_n,
	output logic        aux_dtr_n,
	output logic [6:0]  host_fmt,       // DUART line formats (scn2681 fmt_a/b)
	output logic [6:0]  aux_fmt,
	output logic [63:0] geom,           // {rows, columns} per comm port, port 0 low, 0 = unknown
	output logic [1:0]  noscr,          // comm port without a session (the printer port)
	output logic [127:0] sgeom,         // Comm1 TD/SMP sessions 1-4 (1 = S1, 2 = S2)

	// LK201 line (8031 UART)
	input  logic        kbd_rxd,
	output logic        kbd_txd,

	// ER5911
	output logic        nvr_cs,
	output logic        nvr_sk,
	output logic        nvr_di,
	input  logic        nvr_do,
	input  logic        nvr_rdy,

	// debug
	output logic        ce_cpu,
	output logic        dbg_fetch,
	output logic [16:0] dbg_pc,
	output logic        dbg_late,
	output logic        dbg_hold        // 8031 oscillator period held by a miss
);

	// ---------------------------------------------------------- enables
	logic [2:0] div6;
	logic       div2;
	always_ff @(posedge clk) begin
		if (!rst_n) begin div6 <= 3'd0; div2 <= 1'b0; end
		else begin
			div6 <= (div6 == 3'd5) ? 3'd0 : div6 + 3'd1;
			div2 <= !div2;
		end
	end
	assign ce_cpu = div6 == 3'd5;
	wire ce_dot = div2;
	assign ce_pix = ce_dot;

	// NCO from 86.6667 MHz: 3.6864 MHz = 0.042535 * 2^24
	// OSC/12 = 3.61 MHz option: 43.333/12 / 86.6667 = 1/24
	logic [23:0] nco_x1;
	wire  [23:0] x1_inc = cfg_x1_exact ? 24'd713627 : 24'd699051;
	wire  [24:0] x1_sum = {1'b0, nco_x1} + {1'b0, x1_inc};
	always_ff @(posedge clk) begin
		if (!rst_n) nco_x1 <= 24'd0;
		else nco_x1 <= x1_sum[23:0];
	end
	wire ce_x1 = x1_sum[24];

	// --------------------------------------------------------------- CPU
	logic [15:0] code_addr, xaddr;
	logic        code_req, code_ack, xwr, xrd, xack;
	logic [7:0]  code_data, xdout, xdin;
	logic [7:0]  p0_o, p1_o, p2_o, p3_o;
	logic [7:0]  p1_i, p3_i;
	logic        cpu_fetch;
	logic [15:0] cpu_pc;
	logic        rom_bank, map_vram, swizzle, hz70;

	mcs51 #(.IRAM_AW(7), .HAS_T2(1'b0)) u_cpu (
		.clk, .ce(1'b1), .rst_n, .osc_ce(ce_cpu),
		.code_addr, .code_req, .code_ack, .code_data,
		.xaddr, .xdout, .xwr, .xrd, .xack, .xdin,
		.p0_i(8'hFF), .p1_i, .p2_i(8'hFF), .p3_i,
		.p0_o, .p1_o, .p2_o, .p3_o, .p1_wr(), .rd_n(), .wr_n(),
		.dbg_fetch(cpu_fetch), .dbg_pc(cpu_pc), .dbg_int(), .dbg_iram_hi(), .dbg_hold
	);
	assign dbg_fetch = cpu_fetch;
	assign dbg_pc = {rom_bank, cpu_pc};

	assign c_req = code_req;
	assign c_addr = {2'b00, rom_bank, code_addr};
	assign code_ack = c_ack;
	assign code_data = c_data;

	// --------------------------------------------------------- XDATA bus
	wire sel_duart = xaddr[15:4] == 12'h7FE;
	wire sel_regs  = xaddr[15:4] == 12'h7FF;
	wire sel_sram  = xaddr[15] && !map_vram;
	// one strobe per access; data and xack two clocks later
	logic xp1;
	wire xstb = (xrd || xwr) && !xp1 && !xack;
	wire [15:0] vaddr_a = (!xaddr[15] && swizzle && xaddr[15:9] == 7'b0000001) ? (xaddr ^ 16'h0100) : xaddr;

	typedef enum logic [1:0] {TVram, TSram, TDuart, TRegs} tgt_e;
	tgt_e tgt_q;
	logic [7:0] io_q;
	logic [7:0] duart_rdata, regs_rdata;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			xp1 <= 1'b0; xack <= 1'b0; tgt_q <= TVram; io_q <= 8'h00;
		end else begin
			xp1 <= xstb;
			xack <= xp1;
			if (xstb) begin
				tgt_q <= sel_duart ? TDuart : (sel_regs ? TRegs : (sel_sram ? TSram : TVram));
				io_q <= sel_duart ? duart_rdata : regs_rdata;
			end
		end
	end

	// block-RAM pool: port A CPU (VRAM or SRAM), port B video (VRAM)
	logic [15:0] vb_addr;
	assign pool_we = xstb && xwr && !sel_duart && !sel_regs;
	assign pool_a = sel_sram ? {2'b10, xaddr[14:0]} : {1'b0, vaddr_a};
	assign pool_d = xdout;
	assign pool_b = {1'b0, vb_addr};
	wire [7:0] pool_qa = pool_q;

	always_comb begin
		unique case (tgt_q)
			TVram, TSram: xdin = pool_qa;
			default: xdin = io_q;
		endcase
	end

	// ------------------------------------------------------- DC7166
	logic [3:0] signature;
	logic [7:0] r3_live, r4_live;
	logic [7:0] d_r0, d_r1, d_r2, d_r3, d_r4, d_r6_s1, d_r6_s2, d_rc_s1, d_rc_s2;
	dc7166_regs u_regs (
		.clk, .rst_n, .wr(xstb && xwr && sel_regs), .addr(xaddr[3:0]), .wdata(xdout), .rdata(regs_rdata),
		.signature, .rom_bank, .map_vram, .swizzle, .hz70, .r3_live, .r4_live,
		.d_r0, .d_r1, .d_r2, .d_r3, .d_r4, .d_r6_s1, .d_r6_s2, .d_rc_s1, .d_rc_s2
	);

	// Lines per screen per session from the firmware's Set-Up copies, VRAM
	// 019E (S1) and 01AF (S2) bits 3:2: 0 = 24, 1 = 36, 2 = 48.  Without a
	// split both 7FF6 copies hold the displayed session's row height.
	// Justification: (reg-a) lines codes as last written
	logic [1:0] lines_1, lines_2;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			lines_1 <= 2'd0; lines_2 <= 2'd0;
		end else if (pool_we && pool_a == 17'h0019E) lines_1 <= pool_d[3:2];
		else if (pool_we && pool_a == 17'h001AF) lines_2 <= pool_d[3:2];
	end
	function automatic logic [3:0] rh_of(input logic [1:0] code);
		unique case (code)
			2'd0:    return 4'd0;            // 16 scan lines per row: 24 lines
			2'd1:    return 4'd10;
			2'd2:    return 4'd8;
			default: return 4'd15;           // unknown
		endcase
	endfunction

	logic [63:0] ses_geom;
	dc7166_geom u_geom (.clk, .rst_n, .blank(d_r3[5]), .c132_1(d_r3[0]), .c132_2(d_r4[0]),
		.rh_1(rh_of(lines_1)), .rh_2(rh_of(lines_2)), .geom(ses_geom));

	// Global Set-Up comm item, the firmware's copy of NVR byte 01 at VRAM
	// 0181 (bits 1:0): 0 S1=Comm1, 1 Sessions on Comm1 (TD/SMP), 2
	// S1=Comm1,S2=Comm2, 3 S1=Comm2,S2=Comm1.  Comm2 is the printer port in
	// modes 0 and 1.
	// Justification: (reg-a) comm item as last written
	logic [1:0] comm_sel;
	always_ff @(posedge clk) begin
		if (!rst_n) comm_sel <= 2'd0;
		else if (pool_we && pool_a == 17'h00181) comm_sel <= pool_d[1:0];
	end
	always_comb begin
		geom = {32'd0, ses_geom[31:0]}; noscr = 2'b10; sgeom = '0;
		unique case (comm_sel)
			2'd1: sgeom = {64'd0, ses_geom};
			2'd2: begin geom = ses_geom; noscr = 2'b00; end
			2'd3: begin geom = {ses_geom[31:0], ses_geom[63:32]}; noscr = 2'b00; end
			default: ;
		endcase
	end

	logic sg_rq, sg_gnt, sg_rvalid;
	logic [15:0] sg_addr;
	dc7166_sig u_sig (
		.clk, .rst_n, .r3(r3_live), .r4(r4_live),
		.rq(sg_rq), .raddr(sg_addr), .gnt(sg_gnt), .rvalid(sg_rvalid), .rdata(vram_qb),
		.signature
	);

	logic csync_n;
	dc7166_video #(.VA0(VA0)) u_video (
		.clk, .rst_n, .ce_dot, .hz70,
		.d_r0, .d_r1, .d_r2, .d_r3, .d_r4, .d_r6_s1, .d_r6_s2, .d_rc_s1, .d_rc_s2,
		.vb_addr, .vb_q(vram_qb),
		.sg_rq, .sg_addr, .sg_gnt, .sg_rvalid,
		.csync_n, .pix, .hs, .vs, .hblank, .vblank, .frame_start(), .dbg_late
	);

	// -------------------------------------------------------- DUART
	logic [7:0] op;
	logic       intr_n;
	wire duart_rst = !rst_n || p1_o[4];
	scn2681 u_duart (
		.clk, .rst(duart_rst), .x1_ce(ce_x1),
		.addr(xaddr[3:0]), .rd(xstb && xrd && sel_duart), .wr(xstb && xwr && sel_duart),
		.wdata(xdout), .rdata(duart_rdata),
		.rxd_a(host_rxd), .rxd_b(aux_rxd), .txd_a(host_txd), .txd_b(aux_txd),
		.ip({host_cd_n, aux_dsr_n, nvr_rdy, nvr_do, 1'b1, host_dsr_n, host_cts_n}),
		.op, .intr_n, .fmt_a(host_fmt), .fmt_b(aux_fmt)
	);
	assign host_rts_n = op[0];
	assign host_dtr_n = op[1] & op[3];
	assign aux_dtr_n = op[7];

	assign nvr_cs = op[4];
	assign nvr_sk = op[5];
	assign nvr_di = op[6];

	// ---------------------------------------------------- 8031 port pins
	assign p1_i = {1'b1, cfg_ww, 6'b111111};
	assign p3_i = {2'b11, 1'b1, csync_n, intr_n, 1'b1, 1'b1, kbd_rxd};
	assign kbd_txd = p3_o[1];

	logic unused;
	assign unused = ^{p0_o, p2_o, p1_o[7:5], p1_o[3:0], p3_o[7:2], p3_o[0], op[2]};

endmodule
