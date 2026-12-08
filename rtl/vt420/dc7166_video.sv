// DC7166 raster: sync generator (CSYNC for the 8031 T0/P3.4), row walker,
// line prefetch and character generator.
//
// Dot clock 43.33 MHz (ce_dot = clk/2), 1160 dots per line (37.36 kHz).
// Frame: 625 lines (59.8 Hz) or 536 (69.7 Hz, 7FF4.4).
// CSYNC (active low on P3.4): a normal line is high, then low for its last
// 128 dots.  Vsync lines 0..15 are inverted (low, high for the last 128
// dots); line 0 also carries a 64-dot equalising notch at dot 512.  So every
// line has exactly one falling edge (T0 counts 625/536 per frame), and the
// only low run of 14..34 machine cycles followed by a long high is the last
// vsync line: wait_for_vsync returns early in line 16.  The firmware's frame
// test needs 625 edges and 0x4E/0x43 x 256 machine cycles per frame, which
// holds at any sampling phase for 1156..1164 dots per line (1152 fails one
// time in four at 70 Hz).
// Active area: 800 dots from dot HA0, 417 lines from line VA0.
//
// Picture model (reproduces the reference emulator's frame):
//   * table entries are walked from 0; an entry with byte 0 = 0 is skipped;
//     a set attribute bit 1 swaps screen 1/2 parameters;
//   * rows fill active lines 0..399 in order; the status entry (row count
//     rule: 400 lines of row heights, rh1 then rh2 after a swap bit, plus
//     one) is drawn at line 400 in 132 columns, font bank 0, 12 lines (16 if
//     its screen's row height is 16), underline on its last line;
//   * smooth scroll (7FF2 != 0): the entry at 7FF0 starts 7FF2 lines into
//     its glyph, the entry at 7FF1 shows 7FF2 lines.
// The planner prepares each line during the preceding horizontal blank:
// it walks the table as needed and copies the row page (codes 0..107 and
// 128..220, attributes 221..254) into a line buffer.  During the line each
// cell takes its code and attribute from the buffer and one or two font
// bytes from VRAM.
//
// VRAM port B priority: pixel fetch > planner > signature sequencer.  Data
// returns one clock after the grant, tagged with the requester.
`default_nettype none

module dc7166_video #(
	parameter int HA0 = 160,
	parameter int VA0 = 114
) (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        ce_dot,
	input  logic        hz70,

	input  logic [7:0]  d_r0, d_r1, d_r2, d_r3, d_r4,
	input  logic [7:0]  d_r6_s1, d_r6_s2, d_rc_s1, d_rc_s2,

	output logic [15:0] vb_addr,
	input  logic [7:0]  vb_q,

	input  logic        sg_rq,
	input  logic [15:0] sg_addr,
	output logic        sg_gnt,
	output logic        sg_rvalid,

	output logic        csync_n,
	output logic [1:0]  pix,          // 0 background, 1 normal, 2 bold
	output logic        hs,
	output logic        vs,
	output logic        hblank,
	output logic        vblank,
	output logic        frame_start,
	output logic        dbg_late      // a line's plan was not ready in time
);

	localparam int HTOT = 1160;
	localparam int HSYNC = 128;           // at the end of the line
	localparam int HAW = 800;
	localparam int HLATCH = HA0 - 16;     // line parameters taken here
	localparam int HPRE = HA0 - 8;        // first cell fetched here

	// ------------------------------------------------------------ counters
	logic [10:0] hc;
	logic [9:0]  vc;
	wire  [9:0]  vtot = hz70 ? 10'd536 : 10'd625;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			hc <= 11'd0; vc <= 10'd0;
		end else if (ce_dot) begin
			if (hc == 11'(HTOT - 1)) begin
				hc <= 11'd0;
				vc <= (vc >= vtot - 10'd1) ? 10'd0 : vc + 10'd1;
			end else begin
				hc <= hc + 11'd1;
			end
		end
	end
	wire in_vs = vc < 10'd16;
	wire in_hs = hc >= 11'(HTOT - HSYNC);
	wire notch = vc == 10'd0 && hc >= 11'd512 && hc < 11'd576;
	always_ff @(posedge clk) begin
		if (!rst_n) csync_n <= 1'b1;
		else csync_n <= in_vs ? (in_hs || notch) : !in_hs;
	end

	wire [9:0]  vact = vc - 10'(VA0);
	wire        v_on = vc >= 10'(VA0) && vc < 10'(VA0 + 417);
	wire [10:0] hx = hc - 11'(HA0);
	wire        h_on = hc >= 11'(HA0) && hc < 11'(HA0 + HAW);

	// ---------------------------------------------------------- port B
	logic        px_rq, pl_rq;
	logic [15:0] px_addr, pl_addr;
	logic [1:0]  gsel, gsel_q;        // 0 pixel, 1 planner, 2 signature, 3 none
	always_comb begin
		if (px_rq) begin gsel = 2'd0; vb_addr = px_addr; end
		else if (pl_rq) begin gsel = 2'd1; vb_addr = pl_addr; end
		else if (sg_rq) begin gsel = 2'd2; vb_addr = sg_addr; end
		else begin gsel = 2'd3; vb_addr = 16'h0000; end
	end
	always_ff @(posedge clk) begin
		if (!rst_n) gsel_q <= 2'd3;
		else gsel_q <= gsel;
	end
	assign sg_gnt = gsel == 2'd2;
	assign sg_rvalid = gsel_q == 2'd2;
	wire pl_gnt = gsel == 2'd1;
	wire pl_rvalid = gsel_q == 2'd1;

	// ----------------------------------------------------- line buffer
	logic [7:0] lbuf [256];
	logic       lb_we;
	logic [7:0] lb_waddr, lb_raddr, lb_q;
	always_ff @(posedge clk) begin
		if (lb_we) lbuf[lb_waddr] <= vb_q;
		lb_q <= lbuf[lb_raddr];
	end

	// ------------------------------------------------ frame parameters
	function automatic logic [4:0] nib_h(input logic [3:0] n);
		return (n == 4'd0) ? 5'd16 : {1'b0, n};
	endfunction
	wire [4:0] rh1 = nib_h(d_r6_s1[3:0]);
	wire [4:0] rh2 = nib_h(d_r6_s2[3:0]);
	wire [3:0] ul1 = d_r6_s1[7:4];
	wire [3:0] ul2 = d_r6_s2[7:4];
	wire smooth_on = d_r2 != 8'h00;

	// ---------------------------------------------------------- planner
	typedef enum logic [3:0] {
		PIdle, PCnt, PCntW, PE0, PE0W, PE1, PE1W, PRow, PFetch
	} pst_e;
	pst_e pst;

	typedef struct packed {
		logic        on;
		logic        status;
		logic        c132;
		logic        dw;
		logic        inv;
		logic        scr2;
		logic [3:0]  gy;              // glyph line
		logic        ul;              // this is the underline line
		logic [14:0] font;            // font bank offset, bytes
	} line_t;
	line_t nx, cur;
	logic  nx_done;

	logic        f_valid;             // status entry known
	logic [6:0]  f_status;
	logic [6:0]  cnt_i;
	logic [8:0]  cnt_rem;
	logic [4:0]  cnt_rh;

	logic [6:0]  ent;                 // entry being fetched / next to fetch
	logic        rows_done;           // no more normal rows this frame
	logic        scr2;                // current screen
	logic        row_act;             // a row is being displayed
	logic        row_st;              // ... and it is the status row
	logic [4:0]  row_h, row_y, row_start;
	logic [7:0]  row_page;
	logic [1:0]  row_geom;
	logic        row_scr2;
	logic        want_st;             // walking towards the status entry
	logic [7:0]  e0;
	logic [8:0]  pf_i, pf_rx;

	wire [7:0] pf_off = (pf_i < 9'd108) ? pf_i[7:0] : pf_i[7:0] + 8'd20;    // 0..107, 128..254
	wire [7:0] pf_rx_off = (pf_rx < 9'd108) ? pf_rx[7:0] : pf_rx[7:0] + 8'd20;

	wire line_end = ce_dot && hc == 11'(HA0 + HAW);
	wire [9:0] next_act = (vc == 10'(VA0 - 1)) ? 10'd0 : vact + 10'd1;
	wire next_on = (vc == 10'(VA0 - 1)) || (v_on && vact < 10'd416);
	wire frame_kick = ce_dot && hc == 11'd0 && vc == 10'(VA0 - 1);
	assign frame_start = frame_kick;
	logic [9:0] pl_line;

	// entry just read: e0 = byte 0, vb_q = attribute byte (in PE1W)
	wire       e_scr2 = scr2 ^ vb_q[1];
	wire [4:0] e_h = e_scr2 ? rh2 : rh1;
	wire       sm_in = smooth_on && {1'b0, ent} >= d_r0 && {1'b0, ent} <= d_r1;
	wire       sm_first = sm_in && {1'b0, ent} == d_r0;
	wire       sm_last = sm_in && !sm_first && {1'b0, ent} == d_r1;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			pst <= PIdle; nx <= '0; nx_done <= 1'b1;
			f_valid <= 1'b0; f_status <= 7'd0; cnt_i <= 7'd0; cnt_rem <= 9'd0; cnt_rh <= 5'd0;
			ent <= 7'd0; rows_done <= 1'b1; scr2 <= 1'b0; row_act <= 1'b0; row_st <= 1'b0;
			row_h <= 5'd0; row_y <= 5'd0; row_start <= 5'd0; row_page <= 8'd0; row_geom <= 2'd0;
			row_scr2 <= 1'b0; want_st <= 1'b0; e0 <= 8'd0; pf_i <= 9'd0; pf_rx <= 9'd0; pl_line <= 10'd0;
		end else begin
			unique case (pst)
				PIdle: begin
					if (frame_kick) begin
						f_valid <= 1'b0;
						scr2 <= d_r3[3];
						ent <= 7'd0; rows_done <= 1'b1; row_act <= 1'b0; row_st <= 1'b0;
						if (d_r6_s1[7:4] == 4'hF || d_r6_s2[7:4] == 4'hF) begin
							f_valid <= 1'b0;
						end else if (d_r6_s1 == d_r6_s2 &&
						             (d_r6_s1[7:4] == 4'hD || d_r6_s1[7:4] == 4'h9 || d_r6_s1[7:4] == 4'h7)) begin
							f_valid <= 1'b1; rows_done <= 1'b0;
							f_status <= (d_r6_s1[7:4] == 4'hD ? 7'd25 : (d_r6_s1[7:4] == 4'h9 ? 7'd40 : 7'd50)) +
							            (smooth_on ? 7'd1 : 7'd0);
						end else begin
							cnt_i <= 7'd0; cnt_rem <= 9'd400; cnt_rh <= rh1;
							pst <= PCnt;
						end
					end else if (line_end) begin
						pl_line <= next_act;
						nx_done <= 1'b0;
						nx.on <= 1'b0;
						if (!next_on || !f_valid) begin
							nx_done <= 1'b1;
						end else if (next_act == 10'd400) begin
							row_act <= 1'b0;
							want_st <= 1'b1;
							pst <= PE0;
						end else if (row_act && row_y < row_h) begin
							pst <= PRow;
						end else if (next_act < 10'd400 && !rows_done) begin
							row_act <= 1'b0;
							pst <= PE0;
						end else begin
							row_act <= row_act && row_y < row_h;
							nx_done <= 1'b1;
						end
					end
				end
				// --------------------------------- row count (frame start)
				PCnt: if (pl_gnt) pst <= PCntW;
				PCntW: if (pl_rvalid) begin
					cnt_i <= cnt_i + 7'd1;
					if (vb_q[1]) cnt_rh <= rh2;
					if (cnt_rem <= {4'd0, vb_q[1] ? rh2 : cnt_rh}) begin
						f_valid <= 1'b1; rows_done <= 1'b0;
						f_status <= cnt_i + 7'd1 + (smooth_on ? 7'd1 : 7'd0);
						pst <= PIdle;
					end else begin
						cnt_rem <= cnt_rem - {4'd0, vb_q[1] ? rh2 : cnt_rh};
						pst <= (cnt_i == 7'd99) ? PIdle : PCnt;
					end
				end
				// --------------------------------- table entry
				PE0: if (pl_gnt) pst <= PE0W;
				PE0W: if (pl_rvalid) begin e0 <= vb_q; pst <= PE1; end
				PE1: if (pl_gnt) pst <= PE1W;
				PE1W: if (pl_rvalid) begin
					ent <= ent + 7'd1;
					if (want_st && ent != f_status) begin
						// entries the display did not reach: apply their swaps
						if (e0 != 8'h00) scr2 <= e_scr2;
						pst <= (ent == 7'd127) ? PIdle : PE0;
						if (ent == 7'd127) begin want_st <= 1'b0; nx_done <= 1'b1; end
					end else if (e0 == 8'h00) begin
						if (want_st) begin
							want_st <= 1'b0; nx_done <= 1'b1; pst <= PIdle;
						end else if (ent + 7'd1 == f_status || ent == 7'd127) begin
							rows_done <= 1'b1; nx_done <= 1'b1; pst <= PIdle;
						end else begin
							pst <= PE0;
						end
					end else begin
						scr2 <= e_scr2;
						row_scr2 <= e_scr2;
						row_page <= {1'b0, e0[7:1]};
						row_geom <= vb_q[3:2];
						row_y <= 5'd0;
						row_act <= 1'b1;
						if (want_st) begin
							want_st <= 1'b0;
							row_st <= 1'b1;
							row_h <= (e_h == 5'd16) ? 5'd16 : 5'd12;
							row_start <= 5'd0;
						end else begin
							row_st <= 1'b0;
							if (ent + 7'd1 == f_status) rows_done <= 1'b1;
							if (sm_first) begin
								row_start <= d_r2[4:0]; row_h <= e_h - d_r2[4:0];
							end else if (sm_last) begin
								row_start <= 5'd0; row_h <= d_r2[4:0];
							end else begin
								row_start <= 5'd0; row_h <= e_h;
							end
						end
						pst <= PRow;
					end
				end
				PRow: begin
					if (row_h == 5'd0) begin
						row_act <= 1'b0;
						if (!rows_done) pst <= PE0;
						else begin nx_done <= 1'b1; pst <= PIdle; end
					end else begin
						logic [4:0] y;
						/* verilator lint_off UNUSEDSIGNAL */
						logic [4:0] g;
						/* verilator lint_on UNUSEDSIGNAL */
						logic [3:0] ulr;
						y = row_y;
						if (row_geom == 2'd2) y = {1'b0, row_y[4:1]};
						else if (row_geom == 2'd3) y = {1'b0, row_y[4:1]} + {1'b0, row_h[4:1]};
						g = y + row_start;   // glyph lines 0..15 (bit 4 dropped)
						ulr = row_st ? 4'(row_h - 5'd1) : (row_scr2 ? ul2 : ul1);
						nx.on <= 1'b1;
						nx.status <= row_st;
						nx.c132 <= row_st | (row_scr2 ? d_r4[0] : d_r3[0]);
						nx.dw <= row_geom != 2'd0;
						nx.inv <= row_scr2 ? d_r4[1] : d_r3[1];
						nx.scr2 <= row_scr2;
						nx.gy <= g[3:0];
						nx.ul <= g[3:0] == ulr;
						nx.font <= row_st ? 15'h0000 :
						           ({(row_scr2 ? d_rc_s2[7:4] : d_rc_s1[7:4]), 11'h000} +
						            ((row_scr2 ? d_r4[0] : d_r3[0]) ? 15'd16 : 15'd0));
						row_y <= row_y + 5'd1;
						pf_i <= 9'd0; pf_rx <= 9'd0;
						pst <= PFetch;
					end
				end
				PFetch: begin
					if (pl_gnt) pf_i <= pf_i + 9'd1;
					if (pl_rvalid) begin
						pf_rx <= pf_rx + 9'd1;
						if (pf_rx == 9'd234) begin nx_done <= 1'b1; pst <= PIdle; end
					end
				end
				default: pst <= PIdle;
			endcase
		end
	end

	always_comb begin
		pl_rq = 1'b0; pl_addr = 16'h0000;
		unique case (pst)
			PCnt:   begin pl_rq = 1'b1; pl_addr = {8'h00, cnt_i, 1'b1}; end
			PE0:    begin pl_rq = 1'b1; pl_addr = {8'h00, ent, 1'b0}; end
			PE1:    begin pl_rq = 1'b1; pl_addr = {8'h00, ent, 1'b1}; end
			PFetch: begin pl_rq = pf_i != 9'd235; pl_addr = {row_page, pf_off}; end
			default: ;
		endcase
	end
	assign lb_we = pst == PFetch && pl_rvalid;
	assign lb_waddr = pf_rx_off;

	// ------------------------------------------------------- pixel engine
	wire latch_cur = ce_dot && hc == 11'(HLATCH);
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			cur <= '0; dbg_late <= 1'b0;
		end else if (latch_cur) begin
			cur <= (nx_done && v_on) ? nx : '0;
			dbg_late <= v_on && !nx_done;
		end
	end
	wire line_on = cur.on && v_on;

	wire [4:0] cw = cur.c132 ? (cur.dw ? 5'd12 : 5'd6) : (cur.dw ? 5'd20 : 5'd10);
	wire [7:0] ncell = cur.c132 ? (cur.dw ? 8'd66 : 8'd132) : (cur.dw ? 8'd40 : 8'd80);
	wire       need_b = !cur.c132 && !cur.status;

	typedef enum logic [3:0] {FIdle, FA, FB, FAt, FCode, FFa, FFb, FFin} fst_e;
	fst_e fst;
	logic [7:0]  fc_n;                // cell being fetched
	logic [7:0]  ca, cb, cat;
	logic [11:0] code;
	logic [7:0]  fa_q;
	logic        za_q, zb_q;
	logic [9:0]  g_next;
	logic [1:0]  pos_next, neg_next;
	logic        ul_next;

	wire [7:0] trip = (fc_n < 8'd72) ? ({1'b0, fc_n[7:1]} * 8'd3) : (8'd128 + {1'b0, fc_n[7:1] - 7'd36} * 8'd3);
	wire [7:0] at_off = 8'hDD + {2'b00, fc_n[7:2] + {5'd0, fc_n[1:0] == 2'd3}};
	wire [2:0] at_sh = {fc_n[1:0] + 2'd1, 1'b0};

	always_comb begin
		unique case (fst)
			FA: lb_raddr = trip + (fc_n[0] ? 8'd1 : 8'd0);
			FB: lb_raddr = trip + (fc_n[0] ? 8'd2 : 8'd1);
			default: lb_raddr = at_off;
		endcase
	end

	wire [8:0] ch = code[8:0];
	wire       drcs = ch >= 9'h1A0;
	wire       upper = code[11];
	logic [16:0] fa_a, fa_b;
	always_comb begin
		logic [16:0] base;
		logic [8:0]  side;
		side = 9'h180 + ((ch - 9'h1A0) >> 2);
		if (cur.status) begin
			base = {3'b000, ch, 5'b00000} + (upper ? 17'd0 : 17'd16) + (drcs ? 17'h0C000 : 17'h08000);
			fa_a = base + {13'd0, cur.gy};
			fa_b = fa_a;
		end else if (drcs) begin
			base = {3'b000, ch, 5'b00000} + (cur.c132 ? 17'h0C000 : 17'h08000);
			// each session has its own half of the glyph slot at both widths
			fa_a = base + (cur.scr2 ? 17'd16 : 17'd0) + {13'd0, cur.gy};
			fa_b = 17'h08000 + {3'b000, side, 5'b00000} + (cur.scr2 ? 17'd16 : 17'd0) + {13'd0, cur.gy};
		end else begin
			base = {3'b000, ch, 5'b00000} + 17'h08000 + {2'b00, cur.font};
			fa_a = base + {13'd0, cur.gy};
			fa_b = fa_a + 17'd16;
		end
	end
	assign px_rq = fst == FFa || (fst == FFb && need_b);
	assign px_addr = (fst == FFa) ? fa_a[15:0] : fa_b[15:0];

	// display counters
	logic [4:0] dx;
	logic [7:0] cn;
	logic [9:0] g_cur;
	logic [1:0] pos_cur, neg_cur;
	logic       ul_cur;
	logic       h_on_q;
	wire cell_load = ce_dot && h_on && (hx == 11'd0 || dx == cw - 5'd1);
	wire [7:0] cn_next = (hx == 11'd0) ? 8'd1 : cn + 8'd2;   // cell to fetch after the one loading
	wire fetch_kick = (ce_dot && hc == 11'(HPRE) && line_on) ||
	                  (cell_load && line_on && cn_next < ncell);

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			fst <= FIdle; fc_n <= 8'd0; ca <= 8'd0; cb <= 8'd0; cat <= 8'd0; code <= 12'd0; fa_q <= 8'd0;
			za_q <= 1'b0; zb_q <= 1'b0; g_next <= 10'd0; pos_next <= 2'd0; neg_next <= 2'd0; ul_next <= 1'b0;
		end else begin
			unique case (fst)
				FIdle: if (fetch_kick) begin
					fc_n <= (hc == 11'(HPRE)) ? 8'd0 : cn_next;
					fst <= FA;
				end
				FA:  fst <= FB;
				FB:  begin ca <= lb_q; fst <= FAt; end
				FAt: begin cb <= lb_q; fst <= FCode; end
				FCode: begin
					cat <= lb_q;
					code <= fc_n[0] ? {cb, ca[7:4]} : {cb[3:0], ca};
					fst <= FFa;
				end
				FFa: begin
					za_q <= fa_a[16];
					fst <= FFb;
				end
				FFb: begin
					fa_q <= vb_q;
					zb_q <= fa_b[16];
					fst <= FFin;
				end
				FFin: begin
					logic [7:0] a8, b8;
					/* verilator lint_off UNUSEDSIGNAL */
					logic [7:0] sb;
					/* verilator lint_on UNUSEDSIGNAL */
					logic [1:0] pos;
					/* verilator lint_off UNUSEDSIGNAL */
					logic [1:0] at;      // bit 1 (protect?) not rendered
					/* verilator lint_on UNUSEDSIGNAL */
					a8 = za_q ? 8'h00 : fa_q;
					b8 = zb_q ? 8'h00 : vb_q;
					sb = b8 >> {ch[1:0], 1'b0};
					at = 2'((cat >> at_sh) & 8'h03);
					if (cur.c132 || cur.status) g_next <= {4'd0, a8[7:2]};
					else if (drcs) g_next <= {sb[1:0], a8};   // side-table pair
					else g_next <= {b8[1:0], a8};
					ul_next <= at[0] && cur.ul;
					pos = code[9] ? 2'd2 : 2'd1;
					if (!cur.status && code[11] && d_r3[6]) pos = code[9] ? 2'd1 : 2'd0;
					if (d_r3[5] && !cur.status) begin
						pos_next <= 2'd0; neg_next <= 2'd0;
					end else if (cur.inv ^ code[10]) begin
						pos_next <= 2'd0; neg_next <= pos;
					end else begin
						pos_next <= pos; neg_next <= 2'd0;
					end
					fst <= FIdle;
				end
				default: fst <= FIdle;
			endcase
		end
	end

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			dx <= 5'd0; cn <= 8'd0; g_cur <= 10'd0; pos_cur <= 2'd0; neg_cur <= 2'd0; ul_cur <= 1'b0; h_on_q <= 1'b0;
		end else if (ce_dot) begin
			h_on_q <= h_on;
			if (cell_load) begin
				dx <= 5'd0;
				cn <= (hx == 11'd0) ? 8'd0 : cn + 8'd1;
				g_cur <= g_next; pos_cur <= pos_next; neg_cur <= neg_next; ul_cur <= ul_next;
			end else begin
				dx <= dx + 5'd1;
			end
		end
	end

	wire [3:0] bitx = cur.dw ? dx[4:1] : dx[3:0];
	wire on_px = g_cur[bitx] || ul_cur;
	wire cell_vis = line_on && h_on_q && cn < ncell;
	// sync delayed to the pixel stage
	logic hs_q, vs_q;
	always_ff @(posedge clk) begin
		if (ce_dot) begin
			pix <= cell_vis ? (on_px ? pos_cur : neg_cur) : 2'd0;
			hblank <= !h_on_q;
			vblank <= !v_on;
			hs_q <= in_hs;
			vs_q <= in_vs;
			hs <= hs_q;
			vs <= vs_q;
		end
	end

	logic unused;
	assign unused = ^{pl_line, gsel_q == 2'd0, d_r3[7], d_r3[4], d_r3[2], d_r4[7:2], d_rc_s1[3:0], d_rc_s2[3:0]};

endmodule
