// VT520 machine: 80C32, banked 512 KB ROM, 384 KB DRAM, the gate array's
// register file at 7F80-7FFF, 24C16 NVR on P1.1/P1.2.
//
// Clocks (clk = 86.67 MHz):
//   ce_cpu  clk x 3/13 (4 or 5 clk apart): 80C32 XTAL 20 MHz, MC = 52 clk
//   ce_dot  clk/2  43.33 MHz raster (vt520_video); 1133 dots per line
//                  drive T0 (P3.4, 38.2 kHz), 531 lines per frame set the
//                  frame flag (7FFB b4, INT0) at 72 Hz.
//
// CPU XDATA map:
//   0000-0FFF  DRAM page 4 at (7FBB << 11) + a      (session window)
//   1000-17FF  DRAM page 4 at (7FBF << 11) + a-1000 (comm port window)
//   1800-7F7F  DRAM page 4
//   7F80-7FFF  gate-array registers
//   8000-FFFF  DRAM page 7FB6 (pages 0-11 fitted, VT525 0-15 and 20-23; others and b7: FFh)
// DRAM reads (including absent pages) are pipelined: MOVX returns the byte
// of the previous DRAM read, the firmware reads twice.  Register reads and
// 8000-FFFF with 7FB6 b7 are direct.
// CODE: ROM {P1[6:4], pc}.  P1.0 = blitter idle, P1.1 SCL, P1.2 SDA,
// P1.3 strap (1).  P3.2 INT0 = frame | keyboard, P3.3 INT1 = comm.
// Tone: B3 control, B4 pitch (VT510: D0 b7:4) into vt5xx_tone.
//
// DRAM: byte port, d_addr held with d_req until d_ack (read data with it).
//
// VT510 (vt510, VT520 datapaths):
//   ce_cpu  clk x 12/65 (5 or 6 clk apart): XTAL 16 MHz, MC = 65 clk
//   ce_dot  VT510 raster (vt520_video): 1320 dots, hsync on P3.4 / T0,
//           547 lines (7FCF b7, 60 Hz) or 456 (72 Hz)
//   7F80-7FBF DRAM page 4; 7FC0-7FFF registers, as VT520 except:
//   C9 window page (b1:0; b3 ROM), D5 cell command (98/9A/B8 = 9C/9E/BC),
//   C8 b7:4 row lines - 1, CF b4 132 columns, b3 blink; FC-FE parallel
//   port (VT520 AD-AF); DA/DB b3 transmitter room, b2 empty (0 while the
//   channel's control b0 is clear).  P1.0 reads 0 for 8 MC after a D5
//   write.  ROM bank {P1.5, P1.6, P1.7}; line table at page 4 0000.
//   Page 2 (window and linear blits) is the low 32 KB (page 4).
//   No channel 1: Comm2 (line 1) is channel 2, line 2 is unused.
//   After reset the CPU waits while DRAM pages 0-4 are zeroed: the
//   firmware reads Set-Up row buffers in page 4 before writing them.
`default_nettype none

module vt520_core (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        vt525,          // VT525: RAMDAC, colour, DRAM pages 0-15 and 20-23
	input  logic        vt510,          // VT510: register map at 7FC0, own timing (see below)

	// firmware: byte address {bank, pc}
	output logic        c_req,
	output logic [18:0] c_addr,
	input  logic        c_ack,
	input  logic [7:0]  c_data,

	// DRAM (12 x 32 KB)
	output logic        d_req,
	output logic        d_we,
	output logic [19:0] d_addr,         // 5-bit physical page, offset
	output logic [7:0]  d_wdata,
	input  logic        d_ack,
	input  logic [7:0]  d_rdata,

	// NVR host port
	input  logic [10:0] nvr_addr,
	input  logic        nvr_we,
	input  logic [7:0]  nvr_wdata,
	output logic [7:0]  nvr_rdata,
	output logic        nvr_wrote,

	// Comm1-Comm3 lines (index 0 = Comm1); fmt per vuart
	output logic [2:0]  com_txd,
	input  logic [2:0]  com_rxd,
	output logic [2:0]  com_rts_n,
	output logic [2:0]  com_dtr_n,
	input  logic [2:0]  com_cts_n,
	input  logic [2:0]  com_dsr_n,
	input  logic [2:0]  com_dcd_n,
	input  logic [2:0]  com_ri_n,
	output logic [20:0] com_fmt,

	// keyboard: scan set 3 code, make / break
	input  logic        key_stb,
	input  logic [7:0]  key_code,
	input  logic        key_make,
	output logic [2:0]  kbd_leds,

	// font RAM in the shared pool
	output logic [16:0] pool_a,
	output logic        pool_we,
	output logic [7:0]  pool_d,
	output logic [16:0] pool_b,
	input  logic [7:0]  pool_qb,

	// raster: 802 x 480 of 1133 x 531 (VT510 802 x 432 of 1320 x 547 or 456)
	output logic        ce_pix,
	output logic [1:0]  pix,
	output logic [17:0] rgb,            // VT525: RAMDAC output, 6 bits per component
	output logic        hs,
	output logic        vs,
	output logic        hblank,
	output logic        vblank,
	output logic        tall,           // VT510 13-line rows: lines 547/456 taller on the tube
	output logic [95:0] geom,           // {rows, columns} per comm port, port 0 low, 0 = unknown
	output logic [2:0]  noscr,          // comm port without a session
	output logic [383:0] sgeom,         // TD/SMP sessions by wire ID, 4 x 32 bits per port

	// tone generator (vt5xx_tone), signed
	output logic [15:0] snd,

	output logic        ce_cpu,
	output logic        dbg_fetch,
	output logic [18:0] dbg_pc,
	output logic        dbg_hold,
	// register access trace: pulse, write, offset from 7F80, data
	output logic        dbg_reg,
	output logic        dbg_reg_wr,
	output logic [6:0]  dbg_reg_a,
	output logic [7:0]  dbg_reg_d
);
	// ---------------------------------------------------------- clocks
	// CPU enable: clk x 3/13 (VT510 12/65) by a remainder accumulator
	// Justification: (reg-a) divider remainder, dot divider; ce_cpu registered
	logic [6:0] cacc;
	logic       div2, ce_q;
	wire  [6:0] cnum = vt510 ? 7'd12 : 7'd3;
	wire  [6:0] cden = vt510 ? 7'd65 : 7'd13;
	wire  [6:0] cnxt = cacc + cnum;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			cacc <= 7'd0; div2 <= 1'b0; ce_q <= 1'b0;
		end else begin
			div2 <= !div2;
			ce_q <= cnxt >= cden;
			cacc <= cnxt >= cden ? cnxt - cden : cnxt;
		end
	end
	assign ce_cpu = ce_q;
	wire ce_dot = div2;

	assign ce_pix = ce_dot;
	logic t0_pin, frame_set;

	// ------------------------------------------------------------ CPU
	logic [15:0] pc_addr, xaddr;
	logic [7:0]  xdout, xdin, p1_o, p3_o;
	logic        code_req, xwr, xrd, xack;
	logic        blt_idle, sda_oe, int0_n, int1_n;
	logic [15:0] cpu_pc;
	logic [2:0]  bank;

	logic      b510;
	wire [7:0] p1_i = {4'hF, 1'b1, !sda_oe, 1'b1, blt_idle && !b510};
	wire [7:0] p3_i = {2'b11, 1'b1, t0_pin, int1_n, int0_n, 2'b11};

	logic clr_on, cpu_rst_n;
	always_ff @(posedge clk) cpu_rst_n <= rst_n && !clr_on;
	mcs51 #(.IRAM_AW(8), .HAS_T2(1'b1)) u_cpu (
		.clk, .ce(1'b1), .rst_n(cpu_rst_n), .osc_ce(ce_cpu),
		.code_addr(pc_addr), .code_req, .code_ack(c_ack), .code_data(c_data),
		.xaddr, .xdout, .xwr, .xrd, .xack, .xdin,
		.p0_i(8'hFF), .p1_i, .p2_i(8'hFF), .p3_i,
		.p0_o(), .p1_o, .p2_o(), .p3_o, .p1_wr(), .rd_n(), .wr_n(),
		.dbg_fetch, .dbg_pc(cpu_pc), .dbg_int(), .dbg_iram_hi(), .dbg_hold
	);
	assign bank = vt510 ? {p1_o[5], p1_o[6], p1_o[7]} : p1_o[6:4];
	assign c_req = code_req;
	assign c_addr = {bank, pc_addr};
	assign dbg_pc = {bank, cpu_pc};

	// ------------------------------------------------------- registers
	// asic_q: last value written (0 after reset), read back except where noted
	logic [127:0][7:0] regs;
	logic [7:0] r_bb, r_bf, r_page;
	// Justification: (reg-a) video control as the video block reads it (VT510: from C8/CF)
	logic [7:0] v_ctl, v_fmt, v_rf1, v_cf;
	// Justification: (reg-a) tone control (B3, VT510 D0) and pitch (B4), cleared by reset
	logic [7:0] snd_ctl, snd_div;

	wire        x_asic = vt510 ? xaddr[15:6] == 10'h1FF : xaddr[15:7] == 9'h0FF;
	wire        x_win  = xaddr[15];
	wire [6:0]  ra     = xaddr[6:0];
	// DRAM page -> {fitted, physical page}: VT520 pages 0-11; VT525 0-15 and
	// 20-23 (physical 16-19); VT510 page 2 is the low 32 KB (physical 4)
	function automatic logic [5:0] ppage(input logic [7:0] p, input logic c, input logic v);
		if (v && p == 8'd2) return {2'b10, 4'd4};
		if (p[7:4] == 4'd0 && (c || p[3:0] < 4'd12)) return {2'b10, p[3:0]};
		if (c && p[7:2] == 6'b001000) return {1'b1, 3'b100, p[1:0]};
		return 6'd0;
	endfunction
	wire [5:0]  pg_map = ppage(r_page, vt525, vt510);
	wire        pg_ok  = pg_map[5];

	logic [14:0] low_a;
	always_comb begin
		if (xaddr[15:12] == 4'h0) low_a = {r_bb[3:0], 11'd0} + {3'b000, xaddr[11:0]};
		else if (xaddr[15:11] == 5'b00010) low_a = {r_bf[3:0], 11'd0} + {4'h0, xaddr[10:0]};
		else low_a = xaddr[14:0];
	end

	// comm channel registers: field per offset (vt520_comm), 13 per channel
	localparam logic [6:0] CREG [3][13] = '{
		'{7'h6B, 7'h6C, 7'h6D, 7'h6E, 7'h6F, 7'h70, 7'h71, 7'h59, 7'h72, 7'h73, 7'h74, 7'h75, 7'h5B},
		'{7'h10, 7'h11, 7'h12, 7'h13, 7'h14, 7'h15, 7'h16, 7'h17, 7'h18, 7'h19, 7'h1A, 7'h1B, 7'h1C},
		'{7'h60, 7'h61, 7'h62, 7'h63, 7'h64, 7'h65, 7'h66, 7'h58, 7'h67, 7'h68, 7'h69, 7'h6A, 7'h5A}};
	logic       c_hit;
	logic [1:0] c_ch;
	logic [3:0] c_f;
	always_comb begin
		c_hit = 1'b0; c_ch = 2'd0; c_f = 4'd0;
		for (int n = 0; n < 3; n++)
			for (int k = 0; k < 13; k++)
				if (ra == CREG[n][k]) begin c_hit = 1'b1; c_ch = 2'(n); c_f = 4'(k); end
	end
	logic [7:0] cm_intr [3], cm_modem [3], cm_rxst [3], cm_stat2 [3];
	logic [2:0] cm_int, cm_wr, dma_req, dma_ack;
	logic [14:0] dma_a [3];
	logic [7:0]  dma_d [3];
	// Channel <-> line: the VT510 has no channel 1 (7F90); its Comm2 is
	// channel 2.  Channel 1 then sees an idle line: its ring page is never
	// set, so received bytes would land on the line table at page 4 0000.
	logic [2:0]  ch_txd, ch_rxd, ch_rts_n, ch_dtr_n, ch_cts_n, ch_dsr_n, ch_dcd_n, ch_ri_n;
	logic [20:0] ch_fmt;
	logic [2:0]  rxd_q;
	always_ff @(posedge clk) rxd_q <= com_rxd;
	assign ch_rxd    = vt510 ? {rxd_q[1], 1'b1, rxd_q[0]} : rxd_q;
	assign ch_cts_n  = vt510 ? {com_cts_n[1], 1'b1, com_cts_n[0]} : com_cts_n;
	assign ch_dsr_n  = vt510 ? {com_dsr_n[1], 1'b1, com_dsr_n[0]} : com_dsr_n;
	assign ch_dcd_n  = vt510 ? {com_dcd_n[1], 1'b1, com_dcd_n[0]} : com_dcd_n;
	assign ch_ri_n   = vt510 ? {com_ri_n[1], 1'b1, com_ri_n[0]} : com_ri_n;
	assign com_txd   = vt510 ? {1'b1, ch_txd[2], ch_txd[0]} : ch_txd;
	assign com_rts_n = vt510 ? {1'b1, ch_rts_n[2], ch_rts_n[0]} : ch_rts_n;
	assign com_dtr_n = vt510 ? {1'b1, ch_dtr_n[2], ch_dtr_n[0]} : ch_dtr_n;
	assign com_fmt   = vt510 ? {ch_fmt[13:7], ch_fmt[20:14], ch_fmt[6:0]} : ch_fmt;
	genvar gn;
	generate
		for (gn = 0; gn < 3; gn++) begin : g_comm
			vt520_comm u_comm (
				.clk, .rst_n, .wr(cm_wr[gn]), .f(c_f), .wdata(xdout),
				.r_intr(cm_intr[gn]), .r_modem(cm_modem[gn]), .r_rxst(cm_rxst[gn]), .r_stat2(cm_stat2[gn]),
				.int_req(cm_int[gn]),
				.dma_req(dma_req[gn]), .dma_addr(dma_a[gn]), .dma_data(dma_d[gn]), .dma_ack(dma_ack[gn]),
				.txd(ch_txd[gn]), .rxd(ch_rxd[gn]), .rts_n(ch_rts_n[gn]), .dtr_n(ch_dtr_n[gn]),
				.cts_n(ch_cts_n[gn]), .dsr_n(ch_dsr_n[gn]), .dcd_n(ch_dcd_n[gn]), .ri_n(ch_ri_n[gn]),
				.vt510, .fmt(ch_fmt[7*gn +: 7])
			);
		end
	endgenerate

	typedef enum logic [1:0] {XIdle, XDram, XDone} xs_e;
	xs_e xs;

	// RAMDAC (VT525, Bt471 class): A0 write address, A1 data (R, G, B,
	// 6 bits; the entry is written with B), A2 pixel mask, A3 read address
	logic [17:0] dac [256];
	logic [7:0]  dac_wa, dac_ra, dac_mask;
	logic [1:0]  dac_wn, dac_rn;
	logic [11:0] dac_rg;
	logic [17:0] dac_rq;
	logic [6:0]  cix;
	wire         dac_acc = x_asic && xs == XIdle && vt525;
	wire         dac_we  = dac_acc && xwr && ra == 7'h21 && dac_wn == 2'd2;
	always_ff @(posedge clk) begin
		if (dac_we) dac[dac_wa] <= {dac_rg, xdout[5:0]};
		dac_rq <= dac[dac_ra];
		rgb <= dac[{1'b0, cix} & dac_mask];
	end
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			dac_wa <= 8'd0; dac_ra <= 8'd0; dac_mask <= 8'hFF; dac_wn <= 2'd0; dac_rn <= 2'd0; dac_rg <= 12'd0;
		end else if (dac_acc && xwr) begin
			case (ra)
				7'h20: begin dac_wa <= xdout; dac_wn <= 2'd0; end
				7'h21:
					if (dac_wn == 2'd2) begin dac_wa <= dac_wa + 8'd1; dac_wn <= 2'd0; end
					else begin dac_rg <= {dac_rg[5:0], xdout[5:0]}; dac_wn <= dac_wn + 2'd1; end
				7'h22: dac_mask <= xdout;
				7'h23: begin dac_ra <= xdout; dac_rn <= 2'd0; end
				default: ;
			endcase
		end else if (dac_acc && xrd && ra == 7'h21) begin
			if (dac_rn == 2'd2) begin dac_ra <= dac_ra + 8'd1; dac_rn <= 2'd0; end
			else dac_rn <= dac_rn + 2'd1;
		end
	end

	// register read values
	logic [7:0] rv;
	always_comb begin
		rv = regs[ra];
		if (c_hit)
			case (c_f)
				4'd5:  rv = cm_intr[c_ch];
				4'd10: rv = cm_modem[c_ch];
				4'd11: rv = cm_rxst[c_ch];
				4'd12: rv = cm_stat2[c_ch];
				default: ;
			endcase
		case (ra)
			7'h2E: rv = 8'h1F;                    // printer ready
			7'h56: rv = 8'h80;                    // video memory test passed
			7'h7A, 7'h7B: rv = kbd_q;
			7'h21: if (vt525) rv = {2'b00, dac_rn == 2'd0 ? dac_rq[17:12] : dac_rn == 2'd1 ? dac_rq[11:6] : dac_rq[5:0]};
			default: ;
		endcase
		if (vt510)
			case (ra)
				7'h7D: rv = 8'h1F;                // printer ready
				7'h5B: rv = (cm_stat2[0] & 8'hF3) | (regs[7'h6D][0] ? {4'd0, !cm_stat2[0][6], cm_stat2[0][2], 2'd0} : 8'h00);
				7'h5A: rv = (cm_stat2[2] & 8'hF3) | (regs[7'h62][0] ? {4'd0, !cm_stat2[2][6], cm_stat2[2][2], 2'd0} : 8'h00);
				default: ;
			endcase
	end

	// VT510 window page (C9) and cell command (D5) as their VT520 values
	wire [7:0] pg510   = xdout[3] ? 8'h80 : {6'd0, xdout[1:0]};
	wire [7:0] cmd     = (vt510 && xdout[3:2] == 2'b10) ? xdout | 8'h04 : xdout;
	wire [6:0] ra_page = vt510 ? 7'h49 : 7'h36;
	wire [6:0] ra_cmd  = vt510 ? 7'h55 : 7'h49;
	function automatic logic [3:0] rh510m2(input logic [3:0] f);
		return f < 4'd7 ? 4'd6 : f - 4'd1;
	endfunction

	// keyboard port
	logic [7:0] kbd_q;
	logic       kbd_int, kbd_wr;
	vt520_kbd u_kbd (
		.clk, .rst_n, .wr(kbd_wr), .a(ra[1:0]), .wdata(xdout), .rdata(kbd_q),
		.frame(frame_set), .int_req(kbd_int),
		.key_stb, .key_code, .key_make, .leds(kbd_leds)
	);

	// XDATA sequencer
	logic        cpu_dreq, cpu_dwe, cpu_dack;
	logic [19:0] cpu_da;
	logic [7:0]  cpu_dd;
	logic [7:0]  rd_latch;              // DRAM read pipeline: a read returns the previous one
	always_ff @(posedge clk) begin
		xack <= 1'b0;
		dbg_reg <= 1'b0;
		kbd_wr <= 1'b0;
		cm_wr <= 3'b000;
		if (!rst_n) begin
			xs <= XIdle; cpu_dreq <= 1'b0; cpu_dwe <= 1'b0; cpu_da <= 20'd0; cpu_dd <= 8'h00;
			r_bb <= 8'h00; r_bf <= 8'h02; r_page <= 8'h05; xdin <= 8'hFF; rd_latch <= 8'h00;
			v_ctl <= 8'h00; v_fmt <= 8'h00; v_rf1 <= 8'h00; v_cf <= 8'h00;
			dbg_reg_wr <= 1'b0; dbg_reg_a <= 7'd0; dbg_reg_d <= 8'h00;
			snd_ctl <= 8'h00; snd_div <= 8'h00;
			regs <= '0;
		end else begin
			case (xs)
				XIdle:
					if (xrd || xwr) begin
						if (x_asic) begin
							xdin <= rv; xack <= 1'b1; xs <= XDone;
							dbg_reg <= 1'b1; dbg_reg_wr <= xwr; dbg_reg_a <= ra; dbg_reg_d <= xwr ? xdout : rv;
							if (xwr) begin
								regs[ra] <= xdout;
								if (!vt510)
									case (ra)
										7'h3B: r_bb <= xdout;
										7'h3F: r_bf <= xdout;
										7'h36: r_page <= xdout;
										7'h31: v_ctl <= xdout;
										7'h32: v_fmt <= xdout;
										7'h38: v_rf1 <= xdout;
										7'h4F: v_cf <= xdout;
										7'h33: snd_ctl <= xdout;
										7'h34: snd_div <= xdout;
										default: ;
									endcase
								else
									case (ra)
										7'h49: r_page <= pg510;
										7'h50: snd_ctl <= xdout;
										7'h48: begin
											v_rf1 <= {4'd0, xdout[7:4]};
											v_fmt <= {rh510m2(xdout[7:4]), regs[7'h4F][4], 3'd0};
										end
										7'h4F: begin
											v_cf <= xdout;
											v_fmt <= {rh510m2(regs[7'h48][7:4]), xdout[4], 3'd0};
											v_ctl <= {4'd0, xdout[3], 3'd0};
										end
										default: ;
									endcase
								if (ra[6:2] == 5'b11110) kbd_wr <= 1'b1;
								if (c_hit) cm_wr[c_ch] <= 1'b1;
							end
						end else if (x_win && r_page[7]) begin
							xdin <= 8'hFF; xack <= 1'b1; xs <= XDone;
						end else if (x_win && !pg_ok) begin
							xack <= 1'b1; xs <= XDone;
							if (xrd) begin xdin <= rd_latch; rd_latch <= 8'hFF; end
						end else begin
							cpu_dreq <= 1'b1; cpu_dwe <= xwr; cpu_dd <= xdout;
							cpu_da <= x_win ? {pg_map[4:0], xaddr[14:0]} : {5'd4, low_a};
							xs <= XDram;
						end
					end
				XDram:
					if (cpu_dack) begin
						cpu_dreq <= 1'b0; xack <= 1'b1; xs <= XDone;
						if (!cpu_dwe) begin xdin <= rd_latch; rd_latch <= d_rdata; end
					end
				XDone: xs <= XIdle;   // the CPU drops xrd/xwr after xack
				default: xs <= XIdle;
			endcase
		end
	end

	vt5xx_tone u_tone (.clk, .rst_n, .vt510, .ctl(snd_ctl), .div(snd_div), .snd);

	// cell commands go to the video block
	wire cell_go = x_asic && xwr && xs == XIdle && ra == ra_cmd
	               && (cmd == 8'h9C || cmd == 8'hDC || cmd == 8'hBC || cmd == 8'hFC
	                   || cmd == 8'h9E || cmd == 8'h9D || cmd == 8'h8D);
	logic vid_busy;

	// Blitter: linear DRAM moves 13h (ascending) / 03h (descending) of
	// 10000h - {C7, C6} bytes from {C2, C1, C0[6:0]} to {C5, C4, C3[6:0]}
	// (page, offset); an absent source page reads FFh, an absent
	// destination page is skipped.
	logic        blt_on, blt_down, blt_wph, blt_req, blt_we, blt_ack;
	logic [22:0] blt_s, blt_d;
	logic [16:0] blt_n;
	logic [7:0]  blt_dat;
	wire         blt_go = x_asic && xwr && xs == XIdle && ra == ra_cmd
	                      && (cmd == 8'h13 || cmd == 8'h03);
	wire  [5:0]  s_map = ppage(blt_s[22:15], vt525, vt510);
	wire  [5:0]  d_map = ppage(blt_d[22:15], vt525, vt510);
	wire         s_ok = s_map[5];
	wire         d_ok = d_map[5];
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			blt_on <= 1'b0; blt_down <= 1'b0; blt_wph <= 1'b0; blt_req <= 1'b0; blt_we <= 1'b0;
			blt_s <= 23'd0; blt_d <= 23'd0; blt_n <= 17'd0; blt_dat <= 8'hFF;
		end else if (blt_go) begin
			blt_on <= 1'b1; blt_down <= !xdout[4]; blt_wph <= 1'b0;
			blt_s <= {regs[7'h42], regs[7'h41], regs[7'h40][6:0]};
			blt_d <= {regs[7'h45], regs[7'h44], regs[7'h43][6:0]};
			blt_n <= 17'h10000 - {1'b0, regs[7'h47], regs[7'h46]};
		end else if (blt_on && !blt_req) begin
			if (blt_n == 17'd0) blt_on <= 1'b0;
			else if (!blt_wph) begin
				if (s_ok) begin blt_req <= 1'b1; blt_we <= 1'b0; end
				else blt_dat <= 8'hFF;
				blt_wph <= 1'b1;
			end else begin
				if (d_ok) begin blt_req <= 1'b1; blt_we <= 1'b1; end
				blt_wph <= 1'b0;
				blt_s <= blt_down ? blt_s - 23'd1 : blt_s + 23'd1;
				blt_n <= blt_n - 17'd1;
			end
		end else if (blt_ack) begin
			blt_req <= 1'b0;
			if (!blt_we) blt_dat <= d_rdata;
			else blt_d <= blt_down ? blt_d - 23'd1 : blt_d + 23'd1;
		end
		// a skipped destination still advances
		if (blt_on && !blt_req && blt_wph && !d_ok && !blt_go) blt_d <= blt_down ? blt_d - 23'd1 : blt_d + 23'd1;
	end

	// DRAM port: CPU first, then comm DMA, then the blitter
	logic [1:0] own;                     // 0 CPU, 1-3 comm channel
	logic       own_b, own_f, own_c;
	logic [17:0] clr_a;
	logic        fnt_req, fnt_ack;
	logic [18:0] fnt_a;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			d_req <= 1'b0; d_we <= 1'b0; d_addr <= 20'd0; d_wdata <= 8'h00; own <= 2'd0; own_b <= 1'b0;
			own_f <= 1'b0; own_c <= 1'b0; clr_on <= vt510; clr_a <= 18'd0;
		end else if (d_req) begin
			if (d_ack) begin
				d_req <= 1'b0;
				if (own_c) begin
					own_c <= 1'b0; clr_a <= clr_a + 18'd1;
					if (clr_a == 18'h27FFF) clr_on <= 1'b0;
				end
			end
		end else if (clr_on) begin
			d_req <= 1'b1; d_we <= 1'b1; d_addr <= {2'b00, clr_a}; d_wdata <= 8'h00; own <= 2'd0;
			own_b <= 1'b0; own_f <= 1'b0; own_c <= 1'b1;
		end else if (cpu_dreq && !cpu_dack) begin
			d_req <= 1'b1; d_we <= cpu_dwe; d_addr <= cpu_da; d_wdata <= cpu_dd; own <= 2'd0; own_b <= 1'b0;
			own_f <= 1'b0;
		end else if (dma_req == 3'b000 && blt_req && !blt_ack) begin
			d_req <= 1'b1; d_we <= blt_we; d_wdata <= blt_dat; own <= 2'd0; own_b <= 1'b1; own_f <= 1'b0;
			d_addr <= blt_we ? {d_map[4:0], blt_d[14:0]} : {s_map[4:0], blt_s[14:0]};
		end else if (dma_req != 3'b000) begin
			for (int n = 2; n >= 0; n--)
				if (dma_req[n] && !dma_ack[n]) begin
					d_req <= 1'b1; d_we <= 1'b1; d_addr <= {5'd4, dma_a[n]}; d_wdata <= dma_d[n]; own <= 2'(n + 1);
					own_b <= 1'b0; own_f <= 1'b0;
				end
		end else if (fnt_req && !fnt_ack) begin
			d_req <= 1'b1; d_we <= 1'b0; d_addr <= {1'b0, fnt_a}; own <= 2'd0; own_b <= 1'b0; own_f <= 1'b1;
		end
	end
	assign cpu_dack = d_ack && own == 2'd0 && !own_b && !own_f && !own_c;
	assign fnt_ack = d_ack && own_f;
	assign blt_ack = d_ack && own_b;
	assign dma_ack = {d_ack && own == 2'd3, d_ack && own == 2'd2, d_ack && own == 2'd1};

	// VT510 busy pulse on P1.0 after a cell command write: 8 MC
	// Justification: (reg-a) busy time left in oscillator clocks
	logic [6:0] b510n;
	always_ff @(posedge clk) begin
		if (!rst_n) b510n <= 7'd0;
		else if (vt510 && x_asic && xwr && xs == XIdle && ra == 7'h55) b510n <= 7'd96;
		else if (ce_cpu && b510n != 7'd0) b510n <= b510n - 7'd1;
	end
	assign b510 = b510n != 7'd0;

	assign blt_idle = !blt_on && !blt_go && !cell_go && !vid_busy;
	assign int0_n = !kbd_int;
	assign int1_n = !(|cm_int);

	// screen size, VT520/VT525: each session's from the firmware's session blocks
	logic [95:0]  geom_ses;
	logic [2:0]   noscr_ses;
	logic [383:0] sgeom_ses;
	vt5xx_geom u_sgeom (.clk, .rst_n, .en(!vt510), .we(d_req && d_we && d_ack), .wa(d_addr), .wd(d_wdata),
		.geom(geom_ses), .noscr(noscr_ses), .sgeom(sgeom_ses));
	// VT510 (one session, Comm1): 7FB2 b3 = 132 columns, 7FB8 b3:0 = row height - 1
	// (16 = 24 lines, 10 = 36, 8 = 48)
	logic [63:0] geom_both;
	dc7166_geom u_geom (.clk, .rst_n, .blank(1'b0), .c132_1(v_fmt[3]), .c132_2(1'b0),
		.rh_1(v_rf1[3:0] + 4'd1), .rh_2(4'd0), .geom(geom_both));
	assign geom = vt510 ? {64'd0, geom_both[31:0]} : geom_ses;
	assign noscr = vt510 ? 3'b000 : noscr_ses;
	assign sgeom = vt510 ? 384'd0 : sgeom_ses;

	// ---------------------------------------------------------- video
	vt520_video u_video (
		.clk, .rst_n, .ce_dot, .vt525, .vt510,
		.r_ctl(v_ctl), .r_fmt(v_fmt), .r_rf1(v_rf1), .r_rf2(regs[7'h3C]), .r_bbs({regs[7'h3E][0], regs[7'h3A][0]}),
		.r_ssc(regs[7'h4A]), .r_scrb(regs[7'h4B]), .r_scra(regs[7'h4C]),
		.o_c0(regs[7'h40]), .o_c1(regs[7'h41]), .o_c3(regs[7'h43]), .o_c4(regs[7'h44]),
		.o_c6(regs[7'h46]), .o_c7(regs[7'h47]), .o_cd(regs[7'h4D]), .o_ce(regs[7'h4E]), .o_cf(v_cf),
		.blt_go(cell_go), .blt_cmd(cmd), .busy(vid_busy),
		.snp_we(d_req && d_we && d_ack && !d_addr[19]), .snp_a(d_addr[18:0]), .snp_d(d_wdata),
		.pg_wr(x_asic && xwr && xs == XIdle && ra == ra_page), .pg_old(r_page), .pg_new(vt510 ? pg510 : xdout),
		.f_req(fnt_req), .f_addr(fnt_a), .f_ack(fnt_ack), .f_rdata(d_rdata),
		.pool_a, .pool_we, .pool_d, .pool_b, .pool_qb,
		.t0_pin, .frame_set, .pix, .cix, .hs, .vs, .hblank, .vblank, .tall
	);

	// ------------------------------------------------------------ NVR
	i2c_24c16 u_nvr (
		.clk, .rst_n, .scl(p1_o[1]), .sda(p1_o[2]), .sda_oe, .wrote(nvr_wrote),
		.h_addr(nvr_addr), .h_we(nvr_we), .h_wdata(nvr_wdata), .h_rdata(nvr_rdata)
	);

	logic unused;
	assign unused = ^{p3_o, p1_o[7], p1_o[3], p1_o[0], r_page[6:4], r_bb[7:4], r_bf[7:4], geom_both[63:32]};
endmodule
