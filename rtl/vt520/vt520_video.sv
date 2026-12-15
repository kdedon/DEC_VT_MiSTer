// VT520 gate array, video side: raster timing, cell plane and its blitter
// commands, line table, font RAM, character generator.
//
// Raster on ce_dot (clk/2, 43.33 MHz): 1133 dots x 531 lines, 802 x 480
// active.  T0 (P3.4) falls once per line (VT525: every 1238 dots, the rate
// its time of day counts); frame_set at line 479 (vblank).
// VT510: 1320 dots x 547 lines (7FCF b7, 60 Hz) or 456 (72 Hz), 32.83 kHz,
// 802 x 432 active; T0 is hsync (132 dots); frame_set at line 431.  Rows
// of 16, 10 or 8 lines fill the 432 lines (27, 43, 54 rows); 28 rows of 13
// lines (72 Hz overscan) are lines 34-397, the active area, and tall is
// set: on the tube those lines are 547/456 times taller.
//
// Cell plane: 64 memory rows (C4 >> 2) x 136 cells of {sel, soft, at, ch},
// written only by the cell commands 9C/DC/BC/FC (write), 9E (fill),
// 9D/8D (rectangle copy); C5 (bank) is ignored.  Row rendition per memory
// row.  busy is high from the command write until the last cell.
//
// Display: displayed row i shows the memory row of the line-table entry
// (DRAM page 4 7E00 + i, or 7E80 + i when VID_CTL b1; VT510 0000 + i), snooped from the
// DRAM write stream.  Smooth scroll: rows SCRA..SCRB-1 are shifted up by
// (VID_SSCROLL & 1Fh) + 1 scanlines and later rows show entry i + 1.
//
// Font RAM (pool 0000-FFFF): a copy of DRAM pages 2-3, taken when MEM_PAGE
// leaves 2/3 after both were selected (the font loader's pattern); the
// firmware uses parts of those pages as work space afterwards.
// Glyph line L of character c at slot S: page 2 + c[4], offset
// {c[3:0], L, S} bits 7:0 = pixels 0-7; pixels 8-9 at {c[3:0], L, 50h + S/2}
// bits 1:0 (even S) or 5:4 (odd S).  Soft cells (BC, FC): line L at page 6
// {C1[7:4], L, C0}, pixels 8-9 at {C1[7:4], L, 50h + C0/2}; pages 6-7 are
// copied block-wise to sfram when MEM_PAGE leaves 6/7.
// VT510: glyph n = {C1, c} (C1 0-2, kept in the colour field), line L at
// page 3 4000h + {n[2:0], L, n[9:3]}: pool C000-FFFF, written through from
// the DRAM write stream; no page copy.  Soft cells (B8, F8; C2 = 1): line L
// at page 1 {C1 + L, C} (lines C0-FF: pool A000-BFFF, written through);
// pixels 8-9 at 50h + C/2, or 7Ch + C[1] for columns 78-7B.
`default_nettype none

module vt520_video (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        ce_dot,
	input  logic        vt525,      // colour: cell colour byte, blink as a shade
	input  logic        vt510,      // line table at page 4 0000, VT510 glyph layout

	// registers (7F80 + offset)
	input  logic [7:0]  r_ctl,      // 31 VID_CTL: b1 line-table half, b3 blink phase
	input  logic [7:0]  r_fmt,      // 32 VID_FMT: b7:4 underline line, b3 132 cols, b2:1 session, b0 lower window
	input  logic [7:0]  r_rf1,      // 38 row format, upper window; b5 attribute b7 = dim, not bold; b6 screen reverse
	input  logic [7:0]  r_rf2,      // 3C row format, lower window; b5, b6 as r_rf1
	input  logic [1:0]  r_bbs,      // 3E, 3A b0 (lower, upper window): blink and dim shade the background too
	input  logic [7:0]  r_ssc,      // 4A smooth-scroll offset - 1 (b4:0)
	input  logic [7:0]  r_scrb,     // 4B region end + 1
	input  logic [7:0]  r_scra,     // 4C region top
	input  logic [7:0]  o_c0, o_c1, o_c3, o_c4, o_c6, o_c7, o_cd, o_ce, o_cf,   // VT510 o_cf: 7FCF

	input  logic        blt_go,     // cell command written (one clock)
	input  logic [7:0]  blt_cmd,
	output logic        busy,

	// DRAM write stream (line table)
	input  logic        snp_we,
	input  logic [18:0] snp_a,
	input  logic [7:0]  snp_d,
	// MEM_PAGE write
	input  logic        pg_wr,
	input  logic [7:0]  pg_old,
	input  logic [7:0]  pg_new,

	// font copy: DRAM reads
	output logic        f_req,
	output logic [18:0] f_addr,
	input  logic        f_ack,
	input  logic [7:0]  f_rdata,

	// font RAM in the pool
	output logic [16:0] pool_a,
	output logic        pool_we,
	output logic [7:0]  pool_d,
	output logic [16:0] pool_b,
	input  logic [7:0]  pool_qb,

	output logic        t0_pin,
	output logic        frame_set,
	output logic [1:0]  pix,        // 0 background, 1 normal, 2 bold, 3 dim
	output logic [6:0]  cix,        // VT525 colour index: {lower window, dim, blink phase, colour}
	output logic        hs,
	output logic        vs,
	output logic        hblank,
	output logic        vblank,
	output logic        tall        // VT510 13-line rows
);
	localparam logic [10:0] HPREP  = 11'd1100;   // walker step for the next line
	localparam logic [10:0] HLATCH = 11'd1106;   // row latched
	localparam logic [10:0] HFETCH = 11'd1112;   // cell 0 fetch
	localparam logic [7:0]  NCOLS  = 8'd136;

	// ------------------------------------------------------------ cell plane
	// {sel[3:0], colour[7:0], soft, at[7:0], ch[7:0]} at row * 136 + column;
	// sel = C1[7:4], the soft-font block (VT520, VT525)
	logic [28:0] cmem [8704];
	logic [13:0] ca_addr, cb_addr;
	logic        ca_we;
	logic [28:0] ca_d, ca_q, cb_q;
	always_ff @(posedge clk) begin
		if (ca_we) cmem[ca_addr] <= ca_d;
		ca_q <= cmem[ca_addr];
	end
	always_ff @(posedge clk) cb_q <= cmem[cb_addr];

	function automatic logic [13:0] cell_a(input logic [5:0] r, input logic [7:0] x);
		return {1'b0, r, 7'd0} + {4'd0, r, 3'd0} + {6'd0, x};
	endfunction

	function automatic logic [4:0] row_lines(input logic [3:0] f);
		return (f < 4'd7) ? 5'd8 : {1'b0, f} + 5'd1;
	endfunction

	logic [2:0] rend [64];

	// ------------------------------------------------------- cell commands
	typedef enum logic [2:0] {BIdle, BRow, BCell, BRd, BRdW, BWr} bs_e;
	bs_e         bs;
	logic [1:0]  b_op;               // 0 write, 1 fill, 2 copy
	logic        b_down;
	logic [28:0] b_cell;
	logic [7:0]  b_sx, b_sy, b_dx, b_dy;
	logic [2:0]  b_ce;
	logic [8:0]  b_w, b_i, b_j;
	logic [7:0]  b_half;             // lines / 2
	logic [3:0]  b_step;             // C4 units per row
	logic [5:0]  b_rs, b_rd;
	wire  [9:0]  ys = {2'b00, b_sy} + {1'b0, b_j};
	wire  [9:0]  yd = {2'b00, b_dy} + {1'b0, b_j};
	wire  [8:0]  xw = {1'b0, b_dx} + b_i;                         // write / fill column
	wire  [7:0]  xa = b_down ? b_sx - b_i[7:0] : b_sx + b_i[7:0];  // copy source
	wire  [7:0]  xb = b_down ? b_dx - b_i[7:0] : b_dx + b_i[7:0];  // copy destination
	wire  [3:0]  b_rf = r_fmt[0] ? r_rf2[3:0] : r_rf1[3:0];
	wire  [4:0]  b_rh = row_lines(b_rf);

	always_ff @(posedge clk) begin
		ca_we <= 1'b0;
		if (!rst_n) begin
			bs <= BIdle; b_op <= 2'd0; b_down <= 1'b0; b_cell <= 29'd0;
			b_sx <= 8'd0; b_sy <= 8'd0; b_dx <= 8'd0; b_dy <= 8'd0; b_ce <= 3'd0;
			b_w <= 9'd0; b_i <= 9'd0; b_j <= 9'd0; b_half <= 8'd0; b_step <= 4'd0;
			b_rs <= 6'd0; b_rd <= 6'd0; ca_addr <= 14'd0; ca_d <= 29'd0;
		end else case (bs)
			BIdle:
				if (blt_go) begin
					bs <= BRow;
					b_op <= blt_cmd[1] ? 2'd1 : blt_cmd[0] ? 2'd2 : 2'd0;
					b_down <= !blt_cmd[4];
					b_cell <= blt_cmd[1] ? {4'd0, vt510 ? o_c1 : o_cf, 1'b0, o_cd, 8'h00}
					                      : {vt510 ? 4'd0 : o_c1[7:4], vt510 ? o_c1 : o_cf, blt_cmd[5], o_cd, o_c0};
					b_sx <= o_c0; b_sy <= o_c1; b_dx <= o_c3; b_dy <= o_c4; b_ce <= o_ce[2:0];
					b_w <= 9'h100 - {1'b0, o_c6};
					b_half <= 8'(({1'b0, 9'h100} - {2'b00, o_c7}) >> 1);
					b_step <= b_rh[4:1];
					b_j <= 9'd0;
				end
			BRow: begin
				b_i <= 9'd0;
				b_rs <= ys[7:2]; b_rd <= yd[7:2];
				if (b_op == 2'd0) begin
					rend[yd[7:2]] <= b_ce;
					bs <= BCell;
				end else if (b_j >= {1'b0, b_half} || (b_op == 2'd2 && ys[9:8] != 2'b00) || yd[9:8] != 2'b00) bs <= BIdle;
				else begin
					if (b_op == 2'd1 && b_dx == 8'd0 && b_w >= 9'd80) rend[yd[7:2]] <= 3'd0;
					bs <= BCell;
				end
			end
			BCell:
				if (b_i == b_w) begin
					b_j <= b_j + {5'd0, b_step};
					bs <= (b_op == 2'd0) ? BIdle : BRow;
				end else if (b_op == 2'd2) begin
					if (xa < NCOLS && xb < NCOLS) begin
						ca_addr <= cell_a(b_rs, xa); bs <= BRd;
					end else b_i <= b_i + 9'd1;
				end else if (xw >= {1'b0, NCOLS}) begin
					b_i <= b_w;
				end else begin
					ca_addr <= cell_a(b_rd, xw[7:0]); ca_d <= b_cell; ca_we <= 1'b1;
					b_i <= b_i + 9'd1;
				end
			BRd:  bs <= BRdW;
			BRdW: bs <= BWr;
			BWr: begin
				ca_addr <= cell_a(b_rd, xb); ca_d <= ca_q; ca_we <= 1'b1;
				b_i <= b_i + 9'd1; bs <= BCell;
			end
			default: bs <= BIdle;
		endcase
	end
	assign busy = bs != BIdle;

	// ------------------------------------------------------- line table
	logic [7:0] ltab [256];
	logic [7:0] lt_q;
	logic [7:0] lt_ra;
	always_ff @(posedge clk) begin
		if (snp_we && snp_a[18:8] == {4'd4, vt510 ? 7'h00 : 7'h7E}) ltab[snp_a[7:0]] <= snp_d;
		lt_q <= ltab[lt_ra];
	end
	// Row flags at +40h of each half: b7 marks rows of the lower window
	(* ramstyle = "logic" *) logic lt_low [128];
	always_ff @(posedge clk)
		if (snp_we && snp_a[18:8] == {4'd4, 7'h7E} && snp_a[6]) lt_low[{snp_a[7], snp_a[5:0]}] <= snp_d[7];

	// ------------------------------------------------------- font RAM copy
	// Pages 2-3: all 64 KB into the pool.  Pages 6-7 (soft fonts): the
	// 256-byte blocks written since the last leave into sfram.
	logic [1:0]  fl_seen;
	logic        fc_on, fc_again, fc_wr, f_soft;
	logic [15:0] fc_a;
	logic [255:0] sf_dirty, sf_pend;
	logic        sf_on, sf_we;
	logic [7:0]  sf_blk, sf_off;
	logic [15:0] sf_wa;
	logic [7:0]  sf_wd;
	wire pg23_old = pg_old == 8'h02 || pg_old == 8'h03;
	wire pg23_new = pg_new == 8'h02 || pg_new == 8'h03;
	wire fc_leave = pg_wr && pg23_old && !pg23_new && fl_seen == 2'b11 && !vt510;
	wire fw510    = vt510 && snp_we && snp_a[18:14] == 5'b00111;
	wire sw510    = vt510 && snp_we && snp_a[18:13] == 6'b000111;
	wire sf_leave = pg_wr && pg_old[7:1] == 7'h03 && pg_new[7:1] != 7'h03;
	wire sf_mark  = snp_we && snp_a[18:16] == 3'b011;
	always_ff @(posedge clk) begin
		pool_we <= 1'b0;
		sf_we <= 1'b0;
		if (!rst_n) begin
			fl_seen <= 2'b00; fc_on <= 1'b0; fc_again <= 1'b0; fc_wr <= 1'b0; fc_a <= 16'd0;
			f_req <= 1'b0; f_soft <= 1'b0; pool_a <= 17'd0; pool_d <= 8'h00;
			sf_dirty <= '0; sf_pend <= '0; sf_on <= 1'b0; sf_blk <= 8'd0; sf_off <= 8'd0;
			sf_wa <= 16'd0; sf_wd <= 8'h00;
		end else begin
			logic [255:0] mk, done;
			mk = sf_mark ? 256'd1 << snp_a[15:8] : '0;
			done = '0;
			if (pg_wr) begin
				if (pg_new == 8'h02) fl_seen[0] <= 1'b1;
				if (pg_new == 8'h03) fl_seen[1] <= 1'b1;
				if (pg23_old && !pg23_new) fl_seen <= 2'b00;
			end
			if (fc_leave) begin
				if (fc_on) fc_again <= 1'b1;
				else begin fc_on <= 1'b1; fc_a <= 16'd0; end
			end
			if (!f_req && !fc_wr) begin
				if (fc_on) begin f_req <= 1'b1; f_soft <= 1'b0; end
				else if (sf_on) begin f_req <= 1'b1; f_soft <= 1'b1; end
			end
			if (f_req && f_ack) begin
				f_req <= 1'b0; fc_wr <= 1'b1;
				if (f_soft) begin sf_wa <= {sf_blk, sf_off}; sf_wd <= f_rdata; sf_we <= 1'b1; end
				else begin pool_a <= {1'b0, fc_a}; pool_d <= f_rdata; pool_we <= 1'b1; end
			end
			if (fw510) begin pool_a <= {2'b01, snp_a[14:0]}; pool_d <= snp_d; pool_we <= 1'b1; end
			if (sw510) begin pool_a <= {4'b0101, snp_a[12:0]}; pool_d <= snp_d; pool_we <= 1'b1; end
			if (fc_wr) begin
				fc_wr <= 1'b0;
				if (f_soft) begin
					sf_off <= sf_off + 8'd1;
					if (sf_off == 8'hFF) begin
						sf_on <= 1'b0; sf_blk <= sf_blk + 8'd1;
						done = 256'd1 << sf_blk;
					end
				end else begin
					fc_a <= fc_a + 16'd1;
					if (fc_a == 16'hFFFF) begin
						fc_on <= fc_again || fc_leave;
						fc_again <= 1'b0;
					end
				end
			end
			// look for the next pending block, one per clock
			if (!sf_on && sf_pend != '0) begin
				if (sf_pend[sf_blk]) begin sf_on <= 1'b1; sf_off <= 8'd0; end
				else sf_blk <= sf_blk + 8'd1;
			end
			sf_pend <= (sf_pend & ~done) | (sf_leave ? (sf_dirty | mk) : '0);
			sf_dirty <= sf_leave ? '0 : (sf_dirty | mk);
		end
	end
	assign f_addr = f_soft ? {3'b011, sf_blk, sf_off} : {3'b001, fc_a};

	// soft-font RAM: pages 6-7, read with the pool address
	logic [7:0] sfram [0:65535];
	logic [7:0] sf_q;
	always_ff @(posedge clk) begin
		if (sf_we) sfram[sf_wa] <= sf_wd;
		sf_q <= sfram[pool_b[15:0]];
	end

	// ------------------------------------------------------------ raster
	logic [10:0] hcnt;
	logic [9:0]  vcnt;
	wire  [10:0] h_last = vt510 ? 11'd1319 : 11'd1132;
	wire  [9:0]  v_last = !vt510 ? 10'd530 : o_cf[7] ? 10'd546 : 10'd455;
	wire  [9:0]  v_act  = vt510 ? 10'd432 : 10'd480;
	wire         hs510  = hcnt >= 11'd880 && hcnt < 11'd1012;
	always_ff @(posedge clk) begin
		frame_set <= 1'b0;
		if (!rst_n) begin
			hcnt <= 11'd0; vcnt <= 10'd0;
		end else if (ce_dot) begin
			if (hcnt >= h_last) begin
				hcnt <= 11'd0;
				if (vcnt >= v_last) vcnt <= 10'd0;
				else vcnt <= vcnt + 10'd1;
				if (vcnt == v_act - 10'd1) frame_set <= 1'b1;
			end else hcnt <= hcnt + 11'd1;
		end
	end
	// VT525: T0 from its own 1238-dot divider (35.00 kHz)
	logic [10:0] t0c;
	always_ff @(posedge clk) begin
		if (!rst_n) t0c <= 11'd0;
		else if (ce_dot) t0c <= (t0c >= 11'd1237) ? 11'd0 : t0c + 11'd1;
	end
	assign t0_pin = vt510 ? !hs510 : vt525 ? t0c >= 11'd96 : hcnt >= 11'd96;
	wire [9:0] nv = (vcnt >= v_last) ? 10'd0 : vcnt + 10'd1;

	// mode
	wire       c132 = r_fmt[3];
	wire [4:0] rh = row_lines(r_rf1[3:0]) > 5'd16 ? 5'd16 : row_lines(r_rf1[3:0]);
	logic [5:0] rows;
	logic [9:0] ty0;
	always_comb begin
		if (vt510) begin
			if (rh >= 5'd16)      begin rows = 6'd27; ty0 = 10'd0;  end
			else if (rh >= 5'd13) begin rows = 6'd28; ty0 = 10'd34; end
			else if (rh >= 5'd10) begin rows = 6'd43; ty0 = 10'd1;  end
			else                  begin rows = 6'd54; ty0 = 10'd0;  end
		end else begin
			if (rh >= 5'd16)      begin rows = 6'd26; ty0 = 10'd32; end
			else if (rh >= 5'd10) begin rows = 6'd42; ty0 = 10'd30; end
			else                  begin rows = 6'd53; ty0 = 10'd28; end
		end
	end
	assign tall = vt510 && rh == 5'd13;
	wire [7:0]  ncols = c132 ? 8'd132 : 8'd80;
	wire [3:0]  cw    = c132 ? 4'd6 : 4'd10;
	wire [10:0] x0m1  = c132 ? 11'd4 : 11'd0;

	// smooth-scroll shift in rows and lines: (ssc & 1F) + 1 = sh_q * rh + sh_r
	logic [2:0] sh_q;
	logic [4:0] sh_r;
	always_ff @(posedge clk) begin
		logic [5:0] s;
		s = {1'b0, r_ssc[4:0]} + 6'd1;
		sh_q <= 3'd0;
		for (int k = 0; k < 4; k++)
			if (s >= {1'b0, rh}) begin s = s - {1'b0, rh}; sh_q <= 3'(k + 1); end
		sh_r <= s[4:0];
	end
	wire reg_on = r_scra < 8'd64 && r_scrb > r_scra;

	// row walker: display row dr / line dl, source entry si / line sl
	logic       w_act;
	logic [5:0] dr, si;
	logic [4:0] dl, sl;
	logic       n_act;
	logic [5:0] n_dr, n_si;
	logic [4:0] n_dl, n_sl;
	always_comb begin
		n_act = w_act; n_dr = dr; n_dl = dl; n_si = si; n_sl = sl;
		if (nv == ty0) begin
			n_act = 1'b1; n_dr = 6'd0; n_dl = 5'd0; n_si = 6'd0; n_sl = 5'd0;
		end else if (w_act) begin
			if (dl == rh - 5'd1) begin n_dl = 5'd0; n_dr = dr + 6'd1; end
			else n_dl = dl + 5'd1;
			if (sl == rh - 5'd1) begin n_sl = 5'd0; n_si = si + 6'd1; end
			else n_sl = sl + 5'd1;
			if (dl == rh - 5'd1 && dr + 6'd1 == rows) n_act = 1'b0;
		end
		if (reg_on && n_dl == 5'd0 && (nv == ty0 || (w_act && dl == rh - 5'd1))) begin
			if (n_dr == r_scra[5:0]) begin n_si = r_scra[5:0] + {3'd0, sh_q}; n_sl = sh_r; end
			else if (n_dr == r_scrb[5:0]) begin n_si = r_scrb[5:0] + 6'd1; n_sl = 5'd0; end
		end
	end
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			w_act <= 1'b0; dr <= 6'd0; dl <= 5'd0; si <= 6'd0; sl <= 5'd0;
		end else if (ce_dot && hcnt == HPREP) begin
			w_act <= n_act; dr <= n_dr; dl <= n_dl; si <= n_si; sl <= n_sl;
		end
	end
	assign lt_ra = {r_ctl[1], 1'b0, si};

	// the line's memory row, rendition, glyph line
	logic       v_on, v_dw, v_ul, v_low;
	logic [5:0] v_row;
	logic [3:0] v_L;
	always_ff @(posedge clk) begin
		logic [2:0] rd;
		logic [4:0] L, ul;
		rd = rend[lt_q[7:2]];
		L  = rd[0] ? {1'b0, sl[4:1]} + (rd[2] ? {1'b0, rh[4:1]} : 5'd0) : sl;
		ul = ({1'b0, r_fmt[7:4]} >= rh) ? rh - 5'd2 : {1'b0, r_fmt[7:4]};
		if (!rst_n) begin
			v_on <= 1'b0; v_dw <= 1'b0; v_ul <= 1'b0; v_low <= 1'b0; v_row <= 6'd0; v_L <= 4'd0;
		end else if (ce_dot && hcnt == HLATCH) begin
			v_on <= w_act; v_row <= lt_q[7:2]; v_dw <= rd[1]; v_L <= L[3:0]; v_ul <= L == ul;
			v_low <= !vt510 && lt_low[{r_ctl[1], si}];
		end
	end

	// glyph fetch: cell plane -> glyph byte -> extra bits -> 10-dot pattern
	logic       fgo;
	logic [7:0] fcol;
	logic [2:0] fst;
	logic       f_ok, f_half, f_blank, f_odd, f_bold, f_dim, f_ulx, f_rev, f_sft;
	logic [7:0] f_main;
	logic [9:0] pat_nxt;
	logic       bold_nxt, dim_nxt;
	logic [6:0] f_fg, f_bg, fg_nxt, bg_nxt;
	logic [6:0] slot_c;
	logic [6:0] sbase;
	wire  [7:0] ln510 = cb_q[24:17] + {4'd0, v_L};
	wire        sc510 = vt510 && cb_q[16];
	wire        sft520 = !vt510 && cb_q[16];
	wire  [7:0] fc_x = v_dw ? {fcol[7:1], 1'b0} : fcol;
	// Set-Up draws unavailable items with attribute b7 and sets row format b5
	wire        dim_m = !vt510 && (v_low ? r_rf2[5] : r_rf1[5]);
	// DECSCNM: every cell of the window drawn as if reversed (VT525: pixels on take the background colour)
	wire        srev = !vt510 && (v_low ? r_rf2[6] : r_rf1[6]);
	// VT525 shade groups: +10h blink phase, +20h dim, +40h lower window's map
	wire  [1:0] shade = {cb_q[15] && dim_m, cb_q[14] && r_ctl[3]};
	always_comb begin
		logic [2:0] s;
		s = (r_fmt[2:1] == 2'd0) ? 3'd4 : {1'b0, r_fmt[2:1]};
		if (cb_q[9:8] == 2'd0 || cb_q[9:8] == 2'd3) sbase = {3'd0, r_fmt[0], 3'd0};
		else sbase = {s, 4'd0} + ((cb_q[9:8] == 2'd2) ? 7'd8 : 7'd0);
		slot_c = vt510 ? {cb_q[18:17], cb_q[7:3]} : sbase + {4'd0, cb_q[7:5]};
	end
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			fst <= 3'd0; cb_addr <= 14'd0; pool_b <= 17'd0; f_ok <= 1'b0; f_half <= 1'b0;
			f_blank <= 1'b1; f_sft <= 1'b0; f_odd <= 1'b0; f_bold <= 1'b0; f_dim <= 1'b0; f_ulx <= 1'b0; f_rev <= 1'b0;
			f_main <= 8'h00; pat_nxt <= 10'd0; bold_nxt <= 1'b0; dim_nxt <= 1'b0;
			f_fg <= 7'd0; f_bg <= 7'd0; fg_nxt <= 7'd0; bg_nxt <= 7'd0;
		end else if (fgo) begin
			cb_addr <= cell_a(v_row, fc_x); f_ok <= fcol < ncols && v_on; f_half <= fcol[0];
			fst <= 3'd1;
		end else case (fst)
			3'd1: fst <= 3'd2;
			3'd2: begin
				// cb_q: {colour, soft, at, ch}; VT510: colour = C1, glyph bank b1:0, rendition b7:4
				f_blank <= (cb_q[7:0] == 8'h00 && !cb_q[16]) || cb_q[11] || (cb_q[14] && r_ctl[3] && !vt525)
				           || (sc510 ? ln510[7:6] != 2'b11
				                     : (slot_c >= 7'h50 && !(vt510 && c132) && !sft520) || (vt510 && cb_q[18:17] == 2'd3));
				f_sft <= sft520;
				f_fg <= {v_low, shade, cb_q[24:21]};
				f_bg <= {v_low, r_bbs[v_low] ? shade : 2'b00, cb_q[20:17]};
				f_odd <= (sc510 || sft520) ? cb_q[0] : slot_c[0]; f_bold <= cb_q[15] && !dim_m; f_dim <= cb_q[15] && dim_m; f_ulx <= cb_q[12] && v_ul; f_rev <= cb_q[13] ^ srev;
				pool_b <= sc510 ? {4'b0101, ln510[5:0], cb_q[6:0]}
				        // VT510 132 columns: glyph n at line ((n >> 7) + 2) * 16 + L, byte n & 7Fh
				        : vt510 && c132 ? {3'b011, {cb_q[18:17], cb_q[7]} + 3'd2, v_L, cb_q[6:0]}
				        : vt510 ? {3'b011, cb_q[2:0], v_L, slot_c[6:0]}
				        : sft520 ? {2'b00, cb_q[28:25], v_L, cb_q[6:0]}
				                 : {1'b0, cb_q[4], cb_q[3:0], v_L, slot_c[6:0]};
				fst <= 3'd3;
			end
			3'd3: begin
				pool_b <= {1'b0, pool_b[15:7], pool_b[6:3] >= 4'hF ? {6'h3E, pool_b[1]}
				                                                  : 7'h50 + {1'b0, pool_b[6:1]}};
				fst <= 3'd4;
			end
			3'd4: begin f_main <= f_sft ? sf_q : pool_qb; fst <= 3'd5; end
			3'd5: begin
				logic [9:0] v, o;
				logic [1:0] fx;
				logic [4:0] h;
				if (f_sft) fx = f_odd ? sf_q[5:4] : sf_q[1:0];
				else fx = f_odd ? pool_qb[5:4] : pool_qb[1:0];
				v = (vt510 && c132) ? {4'd0, f_main[7:2]} : {fx, f_main};
				if (f_blank) v = 10'd0;
				else begin
					if (f_bold) v = v | {v[8:0], 1'b0};
					if (f_ulx) v = 10'h3FF;
				end
				if (f_rev) v = v ^ 10'h3FF;
				// 132 columns: the font builder draws 6-dot glyphs in pixels 0-5
				if (c132) begin
					h = f_half ? {2'd0, v[5:3]} : {2'd0, v[2:0]};
					if (v_dw) o = {4'd0, h[2], h[2], h[1], h[1], h[0], h[0]};
					else o = {4'd0, v[5:0]};
				end else begin
					h = f_half ? v[9:5] : v[4:0];
					if (v_dw) o = {h[4], h[4], h[3], h[3], h[2], h[2], h[1], h[1], h[0], h[0]};
					else o = v;
				end
				pat_nxt <= f_ok ? o : 10'd0;
				bold_nxt <= f_bold; dim_nxt <= f_dim;
				fg_nxt <= f_ok ? f_fg : 7'd0; bg_nxt <= f_ok ? f_bg : 7'd0;
				fst <= 3'd0;
			end
			default: fst <= 3'd0;
		endcase
	end

	// dot serialiser
	logic       tx;
	logic [7:0] cx;
	logic [3:0] px;
	logic [9:0] pc;
	logic       pbold, pdim;
	logic [6:0] pfg, pbg;
	always_ff @(posedge clk) begin
		fgo <= 1'b0;
		if (!rst_n) begin
			tx <= 1'b0; cx <= 8'd0; px <= 4'd0; pc <= 10'd0; pbold <= 1'b0; pdim <= 1'b0; fcol <= 8'd0; pfg <= 7'd0; pbg <= 7'd0; cix <= 7'd0;
			pix <= 2'b00; hblank <= 1'b1; vblank <= 1'b1; hs <= 1'b0; vs <= 1'b0;
		end else if (ce_dot) begin
			if (hcnt == HFETCH) begin fgo <= 1'b1; fcol <= 8'd0; end
			if (hcnt == x0m1) begin
				tx <= v_on; cx <= 8'd0; px <= 4'd0; pc <= pat_nxt; pbold <= bold_nxt; pdim <= dim_nxt; pfg <= fg_nxt; pbg <= bg_nxt;
				fgo <= 1'b1; fcol <= 8'd1;
			end else if (tx) begin
				if (px == cw - 4'd1) begin
					px <= 4'd0; pc <= pat_nxt; pbold <= bold_nxt; pdim <= dim_nxt; pfg <= fg_nxt; pbg <= bg_nxt; cx <= cx + 8'd1;
					if (cx == ncols - 8'd1) tx <= 1'b0;
					fgo <= 1'b1; fcol <= cx + 8'd2;
				end else px <= px + 4'd1;
			end
			pix <= !(tx && pc[px]) ? 2'b00 : pbold ? 2'b10 : pdim ? 2'b11 : 2'b01;
			cix <= !tx ? 7'd0 : pc[px] ? pfg : pbg;
			hblank <= hcnt >= 11'd802;
			vblank <= tall ? vcnt < 10'd34 || vcnt >= 10'd398 : vcnt >= v_act;
			hs <= vt510 ? hs510 : hcnt >= 11'd850 && hcnt < 11'd970;
			// VT510: 3 lines from hs, 20 lines before line 0
			if (!vt510) vs <= vcnt >= 10'd490 && vcnt < 10'd493;
			else if (hcnt == 11'd880) vs <= vcnt >= v_last - 10'd19 && vcnt < v_last - 10'd16;
		end
	end

	logic unused;
	assign unused = ^{r_ctl[7:4], r_ctl[2], r_ctl[0], r_ssc[7:5], blt_cmd[7:6], blt_cmd[3:2], o_ce[7:3],
	                  r_rf1[7], r_rf1[4], r_rf2[7], r_rf2[4], ys[1:0], yd[1:0], b_rh[0], lt_q[1:0], cb_q[10]};
endmodule
