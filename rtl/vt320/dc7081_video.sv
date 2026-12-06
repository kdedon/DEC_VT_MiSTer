// DC7081 raster: sync generator, row walker and character generator.
//
// Dot clock 26.366 MHz (ce_dot), 1395 dots per line (18.9 kHz), 315 lines
// (60.0 Hz).  80 columns of 15 dots (1200 active) or 132 of 9 (1188).
// Lines 0-299 show 25 rows of 12 scan lines: row-table entries 0-23 at
// words 1FE0-1FF7, then the status line (entry 24, word 1FF8).
// Smooth scroll: rows top..bot-1 (E800, F000) show consecutive entries from
// top, starting scroll[3:0] scan lines into it, so entry bot fills the last
// row; rows from bot on (status line included) show entry row + mode[1].
// Mode: 0 132 columns, 1 one entry inserted below the region, 3 blink phase,
// 4 picture off, 5 rows 0-23 off (screen saver), 7 screen reverse.
// Intensity: plain normal, bold bright; in blink phase a blink cell drops a
// level (bright to normal, normal to dim).
// One VSYNC pin, to the monitor and INT0: high for line 300 (power-up test:
// under 80 machine cycles).  hsync_cpu = the line sync.
//
// Row-table entry: plane A = address bits 7-0, plane B bits 4-0 = address
// bits 12-8, bits 7-6 = line attribute.  Cell word: A = character,
// B = attribute.  Glyph rows: 80 columns, word c*16+scan, 15 dots;
// 132 columns, word (c&7F)*16+scan in plane c[7], 8 bits.
//
// Fetch: port B of the pool (1 clock), one cell ahead of the display:
// two row-table reads during the horizontal blank, then four (80) or three
// (132) reads per cell, 3 clocks each, well inside a 9-dot cell (29 clocks).
`default_nettype none

module dc7081_video (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        ce_dot,
	input  logic [7:0]  scroll,
	input  logic [7:0]  top,        // first row of the scroll region
	input  logic [7:0]  bot,        // row after its last
	input  logic [7:0]  mode,

	output logic [13:0] vb_addr,
	input  logic [7:0]  vb_q,

	output logic [1:0]  pix,
	output logic        hs,
	output logic        vs,
	output logic        hblank,
	output logic        vblank,
	output logic        vsync_cpu,
	output logic        hsync_cpu
);
	localparam int HTOT = 1395, VTOT = 315, VACT = 300;
	localparam int HSYNC0 = 1260, HSYNCW = 100;
	localparam int SETUP_DOT = 1200;   // past the active part in both modes
	// cell attribute bits (plane B) and line attributes (row-table bits 7-6)
	localparam int AT_BANK2 = 3, AT_UL = 4, AT_REV = 5, AT_BOLD = 6, AT_BLINK = 7;
	localparam int MD_SKIP = 1, MD_BLINK = 3, MD_OFF = 4, MD_SAVER = 5, MD_REV = 7;
	localparam logic [1:0] PX_NORMAL = 2'd1, PX_BRIGHT = 2'd2, PX_DIM = 2'd3;
	localparam logic [1:0] LA_DHT = 2'd2, LA_DHB = 2'd3;   // any non-zero code is double width
	localparam logic [3:0] UL_SCAN = 4'd10;

	wire c132 = mode[0];
	wire [3:0] cw = c132 ? 4'd9 : 4'd15;
	wire [7:0] ncols = c132 ? 8'd132 : 8'd80;

	// ---------------------------------------------------------- counters
	logic [10:0] hc;
	logic [8:0]  vc;
	always_ff @(posedge clk) begin
		if (!rst_n) begin hc <= 11'd0; vc <= 9'd0; end
		else if (ce_dot) begin
			if (hc == 11'(HTOT - 1)) begin
				hc <= 11'd0;
				vc <= (vc == 9'(VTOT - 1)) ? 9'd0 : vc + 9'd1;
			end else hc <= hc + 11'd1;
		end
	end

	// ------------------------------------------------- line set-up
	// at SETUP_DOT of line vc, prepare line nl = vc + 1
	wire [8:0] nl = (vc == 9'(VTOT - 1)) ? 9'd0 : vc + 9'd1;
	wire       setup = ce_dot && hc == 11'(SETUP_DOT) && nl < 9'(VACT);
	logic [4:0] n_row;            // entry of the line being prepared
	logic [3:0] n_scan;
	logic [4:0] p_row;            // screen row of that line
	logic [3:0] p_scan;
	wire  [4:0] p_row1 = (p_scan == 4'd11) ? p_row + 5'd1 : p_row;
	wire  [3:0] p_scan1 = (p_scan == 4'd11) ? 4'd0 : p_scan + 4'd1;
	wire  [3:0] fine = (scroll[3:0] > 4'd11) ? 4'd11 : scroll[3:0];
	logic       l_stat;           // the line on screen is in the status row

	// ------------------------------------------------------------ fetch
	typedef enum logic [2:0] {FIdle, FRtA, FRtB, FChar, FAttr, FGlA, FGlB} fst_e;
	fst_e       fst;
	logic [1:0] fph;              // 0 address, 1 wait, 2 data
	logic [12:0] base;
	logic [1:0]  latt;
	logic [7:0]  fk;              // next cell to fetch
	logic [7:0]  f_ch, f_at, f_ga;
	logic        nxt_v;
	logic [15:0] nxt_g;
	logic [7:0]  nxt_at;
	logic [7:0]  nxt_col;
	logic        take;            // display took nxt

	logic [3:0] l_scan_f;         // scan line the fetch is for
	wire [12:0] rt_w = 13'h1FE0 + {8'd0, n_row};
	wire [12:0] cell_w = base + {5'd0, fk};
	wire        dbl = latt != 2'd0;                    // double width (and height)
	wire [7:0]  ncols_f = dbl ? {1'b0, ncols[7:1]} : ncols;
	// glyph scan: double height shows the top or bottom six scans twice
	wire [3:0]  gs = (latt == LA_DHT) ? {1'b0, l_scan_f[3:1]} :
	                 (latt == LA_DHB) ? 4'd6 + {1'b0, l_scan_f[3:1]} : l_scan_f;
	// bank-2 glyph c: below 60h (80) / 40h (132) its rows are packed into scans
	// 12-15 of slots 3c..3c+2; above, slot 100h + c - 60h (80) / 80h + c - 40h (132)
	wire        b2 = f_at[AT_BANK2];
	wire        b2_lo = c132 ? !f_ch[7] && !f_ch[6] : f_ch < 8'h60;
	wire [8:0]  b2_slot3 = {1'b0, f_ch} + {f_ch, 1'b0} + {7'd0, gs[3:2]};
	wire [8:0]  b2_slot = c132 ? {1'b0, f_ch} + 9'h040 : {1'b0, f_ch} + 9'h0A0;
	wire [12:0] g_w = !b2 ? (c132 ? {2'b00, f_ch[6:0], gs} : {1'b0, f_ch, gs}) :
	                  b2_lo ? {b2_slot3, 2'b11, gs[1:0]} : {b2_slot, gs};
	wire        g_plane = c132 && !b2 && f_ch[7];
	// a fetched glyph row with the cell's renditions applied
	function automatic logic [15:0] render(input logic [15:0] g, input logic [7:0] at, input logic [3:0] sc);
		logic [15:0] r;
		r = g;
		if (at[AT_UL] && sc == UL_SCAN) r = 16'hFFFF;
		if (at[AT_REV]) r = ~r;
		return r;
	endfunction
	always_comb begin
		unique case (fst)
			FRtA:   vb_addr = {1'b0, rt_w};
			FRtB:   vb_addr = {1'b1, rt_w};
			FChar:  vb_addr = {1'b0, cell_w};
			FAttr:  vb_addr = {1'b1, cell_w};
			FGlA:   vb_addr = {g_plane, g_w};
			FGlB:   vb_addr = {1'b1, g_w};
			default: vb_addr = 14'd0;
		endcase
	end

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			fst <= FIdle; fph <= 2'd0; base <= 13'd0; latt <= 2'd0; fk <= 8'hFF;
			f_ch <= 8'd0; f_at <= 8'd0; f_ga <= 8'd0; nxt_v <= 1'b0; nxt_g <= 16'd0; nxt_at <= 8'd0;
			nxt_col <= 8'd0; n_row <= 5'd0; n_scan <= 4'd0; p_row <= 5'd0; p_scan <= 4'd0; l_scan_f <= 4'd0;
		end else begin
			if (take) nxt_v <= 1'b0;
			if (setup) begin
				// screen row/scan, and the entry/scan shown there
				if (nl == 9'd0) begin
					p_row <= 5'd0; p_scan <= 4'd0;
					n_row <= 5'd0; n_scan <= (top[4:0] == 5'd0) ? fine : 4'd0;
				end else begin
					p_row <= p_row1; p_scan <= p_scan1;
					if (p_scan1 == 4'd0 && p_row1 == top[4:0]) begin n_row <= p_row1; n_scan <= fine; end
					else if (p_scan1 == 4'd0 && p_row1 == bot[4:0]) begin
						n_row <= p_row1 + {4'd0, mode[MD_SKIP]}; n_scan <= 4'd0;
					end else if (n_scan == 4'd11) begin n_row <= n_row + 5'd1; n_scan <= 4'd0; end
					else n_scan <= n_scan + 4'd1;
				end
				fst <= FRtA; fph <= 2'd0; nxt_v <= 1'b0; fk <= 8'd0;
			end else if (fst != FIdle) begin
				fph <= (fph == 2'd2) ? 2'd0 : fph + 2'd1;
				if (fph == 2'd2) begin
					unique case (fst)
						FRtA: begin base[7:0] <= vb_q; fst <= FRtB; end
						FRtB: begin base[12:8] <= vb_q[4:0]; latt <= vb_q[7:6]; fst <= FChar; l_scan_f <= n_scan; end
						FChar: begin f_ch <= vb_q; fst <= FAttr; end
						FAttr: begin f_at <= vb_q; fst <= FGlA; end
						FGlA: begin
							f_ga <= vb_q;
							if (c132 && !b2) begin
								nxt_g <= render({8'd0, vb_q}, f_at, gs); nxt_at <= f_at; nxt_col <= fk; nxt_v <= 1'b1;
								fk <= fk + 8'd1; fst <= FIdle;
							end else fst <= FGlB;
						end
						FGlB: begin
							nxt_g <= render(c132 ? {vb_q[7], 7'd0, f_ga} : {vb_q, f_ga}, f_at, gs); nxt_at <= f_at; nxt_col <= fk; nxt_v <= 1'b1;
							fk <= fk + 8'd1; fst <= FIdle;
						end
						default: fst <= FIdle;
					endcase
				end
			end else if (!nxt_v && !take && fk < ncols_f) begin
				fst <= FChar; fph <= 2'd0;
			end
		end
	end

	// ---------------------------------------------------------- display
	logic [15:0] cur_g;
	logic [7:0]  cur_at, cur_col;
	logic [4:0]  dc;
	logic        act;              // inside the active part of a visible line
	logic [7:0]  ncell;
	logic        l_dbl;
	wire  [4:0]  cw_d = l_dbl ? {cw, 1'b0} : {1'b0, cw};
	wire  [7:0]  ncols_d = l_dbl ? {1'b0, ncols[7:1]} : ncols;
	wire  [3:0]  pi = l_dbl ? dc[4:1] : dc[3:0];     // glyph dot
	assign take = ce_dot && act && dc == cw_d - 5'd1 && ncell != ncols_d ||
	              ce_dot && !act && hc == 11'(HTOT - 1) && nl < 9'(VACT);

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			act <= 1'b0; dc <= 5'd0; ncell <= 8'd0; cur_g <= 16'd0; cur_at <= 8'd0; cur_col <= 8'd0;
			l_stat <= 1'b0; l_dbl <= 1'b0;
		end else if (ce_dot) begin
			if (hc == 11'(HTOT - 1)) begin
				l_stat <= p_row == 5'd24;
				l_dbl <= dbl;
				act <= nl < 9'(VACT);
				dc <= 5'd0; ncell <= 8'd1;
				cur_g <= nxt_g; cur_at <= nxt_at; cur_col <= nxt_col;
			end else if (act) begin
				if (dc == cw_d - 5'd1) begin
					dc <= 5'd0;
					if (ncell == ncols_d) act <= 1'b0;
					else begin
						ncell <= ncell + 8'd1;
						cur_g <= nxt_g; cur_at <= nxt_at; cur_col <= nxt_col;
					end
				end else dc <= dc + 5'd1;
			end
		end
	end

	// pixel of the current cell
	// dots left to right: A bits 7..0, then B bits 7..1 (80); A or B bits 7..0
	// then bit 15 (132: plane B bit 7 for bank 2, else blank)
	wire px_on = (pi < 4'd8) ? cur_g[{1'b0, 3'd7 - pi[2:0]}] : cur_g[4'd15 - (c132 ? 4'd0 : {1'b0, pi[2:0]})];
	wire px = (px_on ^ mode[MD_REV]) && !mode[MD_OFF] && !(mode[MD_SAVER] && !l_stat);
	wire [1:0] lvl = !cur_at[AT_BLINK] || !mode[MD_BLINK] ? (cur_at[AT_BOLD] ? PX_BRIGHT : PX_NORMAL) :
	                 cur_at[AT_BOLD] ? PX_NORMAL : PX_DIM;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			pix <= 2'b00; hs <= 1'b0; vs <= 1'b0; hblank <= 1'b1; vblank <= 1'b1;
			vsync_cpu <= 1'b0; hsync_cpu <= 1'b0;
		end else if (ce_dot) begin
			pix <= (act && px) ? lvl : 2'b00;
			hblank <= !act;
			vblank <= vc >= 9'(VACT);
			hs <= hc >= 11'(HSYNC0) && hc < 11'(HSYNC0 + HSYNCW);
			hsync_cpu <= hc >= 11'(HSYNC0) && hc < 11'(HSYNC0 + HSYNCW);
			vs <= vc == 9'(VACT);
			vsync_cpu <= vc == 9'(VACT);
		end
	end

	logic unused;
	assign unused = ^{f_at, mode[6], mode[2], scroll[7:4], top[7:5], bot[7:5], cur_col};
endmodule
