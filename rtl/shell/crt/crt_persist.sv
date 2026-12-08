// Phosphor persistence for the mono models, on luminance (channel 0).
// Each pixel keeps a 4-bit level on a log scale in DDR3, one byte per
// pixel: level in bits 3:0, burn-in in bits 7:4 (written back as it is;
// only a burn image load writes it).  Line y of the store is 2048 bytes at
// byte 0x30600000 + 2048 y, lines 0..1023; pixels 0..2047 of a line.  The
// store is fixed to the text area (txt), not to the active picture: the
// first text pixel is store pixel 80 of line 64, and the border around it
// (up to 80 pixels left, 64 lines above) lies before that.  So the levels
// and the burn image stay on the text when the border changes.
//
// Per pixel: old level L, decayed D = max(L - step, 0), target T = the
// highest level whose brightness is at most the pixel's luminance;
// output max(luminance, bright(D)); stored max(D, T).  A pixel that is on
// is shown as it is, one that went off fades over a few frames.  Step:
// Short 2 per frame, Medium 1, Long 1 every second frame.  fresh_o marks
// a pixel whose target is at least 4 levels above its stored level (just
// lit), aligned with val_o; one frame, since the store then holds T.
//
// Lines are fetched two ahead into a ping-pong read buffer and the new
// levels go to a ping-pong write buffer, written back after the line.
// At the end of active line y: write back line y, fetch line y + 2.  At
// the start of the frame: fetch lines 0 and 1.  A line whose fetch has
// not finished when it starts is shown without afterglow and is not
// written back; the picture never waits.  The first frame after turning
// on, or after the active size changed, ignores the stored levels.
// Off (or colour): no DDR3 traffic, the picture passes unchanged.
//
// Burn-in b (0..15) per pixel: the output is x (1 - k b / 15), k = 0.10,
// 0.20, 0.35 (Low, Mid, High); burn_o is b aligned with val_o.  The engine
// runs if persistence or burn is on; with persistence off it only fetches.
// A burn image (one nibble per pixel, 8 per 32-bit word, from crt_burnld)
// is loaded from the start of a frame: persistence and burn are off until
// it is written over the text area, line by line (ceil(w / 8) words a
// line, so a file line is w rounded up to a multiple of 8 bytes; levels
// 0).  Until the first load completes the stored burn is ignored.  Burn
// shows on the text area only.
//
// Five pixels of latency.  Needs at least two clocks per pixel enable.
`default_nettype none

module crt_persist (
	input  wire         clk,
	input  wire         rst_n,
	input  wire         ce,
	input  wire  [1:0]  persist,       // off, short, medium, long
	input  wire  [1:0]  burn,          // off, low, mid, high
	input  wire         colour,
	input  wire  [23:0] val,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	input  wire         txt,           // text area, inside de
	output logic [23:0] val_o,
	output logic        hs_o,
	output logic        vs_o,
	output logic        de_o,
	output logic [3:0]  burn_o,
	output logic        fresh_o,       // lit this frame, dark or dim last frame

	// burn image: start / forget, sector buffer handshake and read port
	input  wire         bl_start,
	input  wire         bl_clr,
	output logic        sec_req,
	input  wire         sec_done,
	output logic [5:0]  sb_ra,
	input  wire  [31:0] sb_q,

	input  wire         ddr_busy,
	input  wire  [63:0] ddr_dout,
	input  wire         ddr_dout_ready,
	output logic        ddr_rd,
	output logic        ddr_we,
	output logic [28:0] ddr_addr,
	output logic [7:0]  ddr_burstcnt,
	output logic [63:0] ddr_din,
	output logic [7:0]  ddr_be
);

	localparam logic [10:0] BASE_HI = 11'h183;    // word address 0x060C0000 = byte 0x30600000, bits 28:18
	localparam logic [8:0]  CHUNK = 9'd128;       // words per burst
	localparam logic [10:0] TXS = 11'd80;         // store pixel of the text's first column
	localparam logic [9:0]  TYS = 10'd64;         // store line of the text's first line

	// brightness of a level
	function automatic logic [7:0] bright(input logic [3:0] l);
		case (l)
			4'd0:  bright = 8'd0;   4'd1:  bright = 8'd4;   4'd2:  bright = 8'd10;  4'd3:  bright = 8'd18;
			4'd4:  bright = 8'd28;  4'd5:  bright = 8'd40;  4'd6:  bright = 8'd55;  4'd7:  bright = 8'd72;
			4'd8:  bright = 8'd92;  4'd9:  bright = 8'd114; 4'd10: bright = 8'd140; 4'd11: bright = 8'd170;
			4'd12: bright = 8'd188; 4'd13: bright = 8'd208; 4'd14: bright = 8'd230; default: bright = 8'd255;
		endcase
	endfunction

	// highest level not brighter than v
	function automatic logic [3:0] target(input logic [7:0] v);
		target = 4'd0;
		for (int l = 1; l < 16; l++) if (v >= bright(4'(l))) target = 4'(l);
	endfunction

	// ---------------------------------------------------------------- frame and line
	wire pen_req = persist != 2'd0 && !colour;
	wire en_req  = (persist != 2'd0 || burn != 2'd0) && !colour;

	// Justification: (reg-a) burn image load state
	logic       ld_pend, ld_busy, bvalid, have;
	logic [9:0] ld_y;
	logic [7:0] ld_w;
	logic [6:0] ld_b;                    // next word of the sector buffer
	logic       ld_fin;                  // a load burst has ended

	// Justification: (reg-a) position of the incoming pixel, frame state
	logic [10:0] xc, yc;
	logic [10:0] hprev, wl, wprev;
	logic        en_f, pen_f, clean, fp;
	logic [3:0]  step;
	logic        de0, vs0;

	wire fs = ce && vs && !vs0;          // frame start
	wire ls = ce && de && !de0;          // line start

	always_ff @(posedge clk) if (ce) xc <= de ? xc + 11'd1 : 11'd0;
	always_ff @(posedge clk) if (ce) begin
		if (vs && !vs0)      yc <= 11'd0;
		else if (!de && de0) yc <= yc + 11'd1;
	end

	// text area of this frame: first pixel, width, lines
	// Justification: (reg-a) text run, its start and size in this frame
	logic        txq, tseen;
	logic [10:0] trun, tx_m, tw_m, th_m;
	logic [9:0]  ty_m;
	always_ff @(posedge clk) if (ce) begin
		txq  <= txt && de;
		trun <= (txt && de) ? trun + 11'd1 : 11'd0;
		if (txt && de && !txq) begin
			tx_m <= xc;
			if (!tseen) ty_m <= yc[9:0];
		end
		if (txq && !(txt && de)) begin
			tw_m <= trun;
			th_m <= yc - {1'b0, ty_m} + 11'd1;
		end
		if (vs && !vs0) tseen <= 1'b0;
		else if (txt && de) tseen <= 1'b1;
	end
	// store offsets for the next frame: text at (TXS, TYS); first store word
	// of a line
	wire [10:0] ox_n = (tx_m > TXS) ? 11'd0 : TXS - tx_m;
	wire [9:0]  oy_n = (ty_m > TYS) ? 10'd0 : TYS - ty_m;
	// Justification: (reg-a) this frame's store offsets
	logic [10:0] ox;
	logic [9:0]  oy;
	always_ff @(posedge clk) if (fs) begin ox <= ox_n; oy <= oy_n; end
	wire [10:0] xs = xc + ox;
	wire [9:0]  ys = yc[9:0] + oy;
	wire [7:0]  ws = ox[10:3];

	wire ld_go = ld_pend && th_m != 11'd0 && tw_m != 11'd0; // at fs
	always_ff @(posedge clk) if (fs) begin
		en_f  <= en_req && !ld_busy && !ld_go;
		pen_f <= pen_req && !ld_busy && !ld_go;
		clean <= !pen_f || yc != hprev || wl != wprev;
		hprev <= yc;
		wprev <= wl;
		fp    <= ~fp;
		case (persist)
			2'd1:    step <= 4'd2;
			2'd2:    step <= 4'd1;
			default: step <= {3'd0, fp};
		endcase
	end

	// fetched line per read bank
	logic [1:0] vval;
	logic [9:0] vline [2];

	// pending jobs per bank, DDR3 engine state, job bank, burn load job
	typedef enum logic [2:0] {StIdle, StWPrime, StWSet, StWBeat, StWNext, StRAcc, StRData} st_e;
	st_e        st;
	logic [1:0] wb_p, fe_p;
	logic       jb, ldj;

	// Justification: (reg-a) per-line flags, constant during the line and its tail
	logic       dok, lok, wok, lb;
	logic [9:0] ly;
	wire        yin = !yc[10];
	wire        hit = vval[ys[0]] && vline[ys[0]] == ys;
	wire        wrun = st == StWPrime || st == StWSet || st == StWBeat || st == StWNext;
	// the write-back two lines up still reads this line's buffer bank
	wire        wbb = wb_p[ys[0]] || (wrun && !ldj && jb == ys[0]);
	always_ff @(posedge clk) if (ls) begin
		dok <= en_f && yin && hit;
		lok <= pen_f && yin && hit && !clean;
		wok <= pen_f && yin && (hit || (clean && !bvalid && !wbb));
		lb  <= ys[0];
		ly  <= ys;
	end

	// ---------------------------------------------------------------- buffers
	// Read buffer: written by the fetch, read by the pixels.  Write buffer:
	// written by the pixels, read by the write-back.  {bank, word}.
	(* ramstyle = "no_rw_check, M10K" *) logic [63:0] rbuf [512];
	(* ramstyle = "no_rw_check, M10K" *) logic [63:0] wbuf [512];
	logic        rb_we, wb_we;
	logic [8:0]  rb_wa, rb_ra, wb_wa, wb_ra;
	logic [63:0] rb_wd, rb_q, wb_wd, wb_q;
	// write source read ahead: the next word is in wb_q / sb_q the clock
	// after a beat is taken, so a burst's beats need no gaps
	wire       wadv  = st == StWSet || (st == StWBeat && !ddr_busy);
	wire [8:0] wb_rn = {wb_ra[8], wb_ra[7:0] + {7'd0, wadv}};
	always_ff @(posedge clk) begin
		if (rb_we) rbuf[rb_wa] <= rb_wd;
		rb_q <= rbuf[rb_ra];
	end
	always_ff @(posedge clk) begin
		if (wb_we) wbuf[wb_wa] <= wb_wd;
		wb_q <= wbuf[wb_rn];
	end

	// ---------------------------------------------------------------- pixel pipeline
	// Justification: (reg-d) one operation per stage
	logic [23:0] v0, v1, v2, v3;
	logic [2:0]  t0, t1, t2, t3;         // {de, hs, vs}
	logic        k0;                     // text area
	logic [10:0] x0, x1, x2, x3;
	logic [3:0]  old1, tg1, dec2, tg2, nl3;
	logic        lk1, fr2, fr3;
	logic [3:0]  hi1, hi2, hi3;
	logic [3:0]  hi1w, hi2w, hi3w;       // stored burn, written back
	logic [7:0]  m3;
	logic [8:0]  f3;
	logic        de2, de3;

	// P0: register, address the read buffer
	always_ff @(posedge clk) if (ce) begin
		v0 <= val; t0 <= {de, hs, vs}; x0 <= xs; k0 <= txt;
		de0 <= de; vs0 <= vs;
		rb_ra <= {ys[0], xs[10:3]};
	end

	// P1: pick the byte, old level, target
	wire [7:0] sel = rb_q[{x0[2:0], 3'b000} +: 8];
	always_ff @(posedge clk) if (ce) begin
		old1 <= (lok && t0[2]) ? sel[3:0] : 4'd0;
		hi1  <= (dok && bvalid && k0) ? sel[7:4] : 4'd0;
		hi1w <= dok ? sel[7:4] : 4'd0;
		tg1  <= target(v0[23:16]);
		lk1  <= lok && t0[2];
		v1 <= v0; t1 <= t0; x1 <= x0;
	end

	// P2: decay
	always_ff @(posedge clk) if (ce) begin
		dec2 <= (old1 > step) ? old1 - step : 4'd0;
		tg2  <= tg1; hi2 <= hi1; hi2w <= hi1w;
		fr2  <= lk1 && {1'b0, tg1} > {1'b0, old1} + 5'd3;
		v2 <= v1; t2 <= t1; x2 <= x1;
	end

	// P3: new level; shown = the brighter of the pixel and the decayed
	// level; burn factor 256 - b K / 16
	/* verilator lint_off UNUSEDSIGNAL */
	logic [10:0] kb2;
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb case (burn)
		2'd1:    kb2 = {3'd0, hi2, 4'd0} + {4'd0, hi2, 3'd0} + {6'd0, hi2, 1'b0} + {7'd0, hi2};               // x27
		2'd2:    kb2 = {2'd0, hi2, 5'd0} + {3'd0, hi2, 4'd0} + {5'd0, hi2, 2'd0} + {6'd0, hi2, 1'b0} + {7'd0, hi2}; // x55
		2'd3:    kb2 = 11'(hi2 * 7'd96);
		default: kb2 = 11'd0;
	endcase
	always_ff @(posedge clk) if (ce) begin
		nl3 <= (dec2 > tg2) ? dec2 : tg2;
		m3  <= (bright(dec2) > v2[23:16]) ? bright(dec2) : v2[23:16];
		f3  <= 9'd256 - {2'd0, kb2[10:4]};
		hi3 <= (burn != 2'd0) ? hi2 : 4'd0;
		hi3w <= hi2w;
		fr3  <= fr2;
		v3 <= v2; t3 <= t2; x3 <= x2;
	end
	assign de2 = t2[2];
	assign de3 = t3[2];

	// P4: output x burn factor (expect: 8x9 in logic); collect eight
	// levels per write-buffer word
	/* verilator lint_off UNUSEDSIGNAL */
	(* multstyle = "logic" *) logic [16:0] mb3;
	/* verilator lint_on UNUSEDSIGNAL */
	always_comb mb3 = m3 * f3;
	always_ff @(posedge clk) if (ce) begin
		val_o  <= colour ? v3 : {mb3[15:8], v3[15:0]};
		burn_o <= hi3;
		fresh_o <= fr3 && !colour;
		{de_o, hs_o, vs_o} <= t3;
	end

	logic [63:0] wacc, wcur;
	always_comb begin
		wcur = wacc;
		wcur[{x3[2:0], 3'b000} +: 8] = {hi3w, nl3};
	end
	wire last = de3 && !de2;
	// Justification: (reg-a) partial word
	always_ff @(posedge clk) if (ce && de3) wacc <= wcur;
	// Justification: (reg-d) write-buffer port, one-clock write
	always_ff @(posedge clk) begin
		wb_we <= ce && de3 && wok && (x3[2:0] == 3'd7 || last);
		if (ce) begin wb_wa <= {lb, x3[10:3]}; wb_wd <= wcur; end
	end

	// end of the line at P4: its write-back and the fetch two lines on
	logic       eol;
	logic [8:0] eol_n;
	always_ff @(posedge clk) begin
		eol <= ce && last;
		if (ce && last) begin eol_n <= {1'b0, x3[10:3]} + 9'd1 - {1'b0, ws}; wl <= x3 + 11'd1; end
	end

	// ---------------------------------------------------------------- jobs
	logic [9:0] wb_y [2], fe_y [2];
	logic [8:0] wb_n [2], fe_n [2];
	logic [7:0] wb_s [2], fe_s [2];      // first store word

	logic        rr;
	logic [9:0]  jy;
	logic [8:0]  jn;
	logic [7:0]  jw, cnt;

	// next job: the bank not served last if it has one; write-back first
	logic jw_take, jf_take, jbank;
	always_comb begin
		jbank = (wb_p[~rr] || fe_p[~rr]) ? ~rr : rr;
		jw_take = st == StIdle && wb_p[jbank];
		jf_take = st == StIdle && !wb_p[jbank] && fe_p[jbank];
	end

	// ---------------------------------------------------------------- burn image load
	// Justification: (reg-a) area of the load, latched at its start
	logic [9:0] ld_h;
	logic [7:0] ld_ww;
	always_ff @(posedge clk) if (fs && ld_go) begin
		ld_h  <= th_m[10] ? 10'h3FF : th_m[9:0];
		ld_ww <= tw_m[10:3] + {7'd0, tw_m[2:0] != 3'd0};
	end
	// words of this burst: to the end of the sector or of the line
	wire [7:0] ld_sl = 8'd64 - {1'b0, ld_b};
	wire [7:0] ld_ll = ld_ww - ld_w;
	wire [7:0] ld_n  = (ld_sl < ld_ll) ? ld_sl : ld_ll;
	wire       ld_take = st == StIdle && !wb_p[jbank] && !fe_p[jbank] && wb_p == 2'b00 && fe_p == 2'b00
	                     && ld_busy && have && !ld_fin && ld_b != 7'd64 && ld_y != ld_h;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			ld_pend <= 1'b0; ld_busy <= 1'b0; bvalid <= 1'b0; have <= 1'b0; sec_req <= 1'b0;
		end else begin
			sec_req <= 1'b0;
			if (bl_clr || bl_start) begin
				ld_pend <= bl_start; ld_busy <= 1'b0; bvalid <= 1'b0;
			end else if (fs && ld_go) begin
				ld_pend <= 1'b0; ld_busy <= 1'b1; have <= 1'b0; sec_req <= 1'b1;
				ld_y <= 10'd0; ld_w <= 8'd0; ld_b <= 7'd0;
			end else if (ld_busy) begin
				if (sec_done) have <= 1'b1;
				if (ld_take) begin
					ld_b <= ld_b + ld_n[6:0];
					if (ld_w + ld_n == ld_ww) begin ld_w <= 8'd0; ld_y <= ld_y + 10'd1; end
					else ld_w <= ld_w + ld_n;
				end
				if (ld_fin) begin
					if (ld_y == ld_h) begin
						ld_busy <= 1'b0; bvalid <= 1'b1;
					end else if (ld_b == 7'd64) begin
						have <= 1'b0; ld_b <= 7'd0; sec_req <= 1'b1;
					end
				end
			end
		end
	end
	assign sb_ra = wb_rn[5:0];
	// nibbles to bytes: burn in bits 7:4, level 0
	logic [63:0] sb_x, src_q;
	always_comb begin
		for (int i = 0; i < 8; i++) sb_x[i*8 +: 8] = {sb_q[i*4 +: 4], 4'd0};
		src_q = ldj ? sb_x : wb_q;
	end

	wire        fe_fs = en_req && !ld_busy && !ld_go;
	wire [9:0]  ly2   = ly + 10'd2;
	wire        fe_ok = en_f && ly != 10'h3FF && ly != 10'h3FE && {1'b0, ly2} < hprev + {1'b0, oy};
	// words of the next frame's lines from its first store word
	wire [8:0]  fe_n0 = {1'b0, wl[10:3]} + {8'd0, wl[2:0] != 3'd0} - {1'b0, ox_n[10:3]};
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			wb_p <= 2'b00; fe_p <= 2'b00;
		end else begin
			if (jw_take) wb_p[jbank] <= 1'b0;
			if (jf_take) fe_p[jbank] <= 1'b0;
			if (eol) begin
				wb_p[lb] <= wok;    wb_y[lb] <= ly;  wb_n[lb] <= eol_n; wb_s[lb] <= ws;
				fe_p[lb] <= fe_ok;  fe_y[lb] <= ly2; fe_n[lb] <= eol_n; fe_s[lb] <= ws;
			end
			if (fs) begin
				fe_p[oy_n[0]]  <= fe_fs && yc > 11'd0;
				fe_p[!oy_n[0]] <= fe_fs && yc > 11'd1;
				fe_y[oy_n[0]]  <= oy_n;
				fe_y[!oy_n[0]] <= oy_n + 10'd1;
				fe_n[0] <= fe_n0;      fe_n[1] <= fe_n0;
				fe_s[0] <= ox_n[10:3]; fe_s[1] <= ox_n[10:3];
			end
		end
	end

	// fetched-line tags: cleared when a fetch starts and after the line,
	// set when the fetch is complete
	wire fe_done = st == StRData && ddr_dout_ready && cnt == 8'd1 && jn == 9'd1;
	always_ff @(posedge clk) begin
		if (!rst_n) vval <= 2'b00;
		else begin
			if (eol)     vval[lb] <= 1'b0;
			if (jf_take) vval[jbank] <= 1'b0;
			if (fe_done) begin vval[jb] <= 1'b1; vline[jb] <= jy; end
		end
	end

	// ---------------------------------------------------------------- DDR3 engine
	function automatic logic [7:0] burst(input logic [8:0] n);
		burst = (n > CHUNK) ? CHUNK[7:0] : n[7:0];
	endfunction
	wire [7:0] chunk   = burst(jn);
	wire [7:0] chunk_f = burst(fe_n[jbank]);
	wire [7:0] chunk_r = burst(jn - 9'd1);
	assign ddr_be = 8'hFF;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			st <= StIdle; ddr_rd <= 1'b0; ddr_we <= 1'b0; rr <= 1'b0; ldj <= 1'b0; ld_fin <= 1'b0;
		end else begin
			ld_fin <= 1'b0;
			wb_ra <= wb_rn;
			case (st)
				StIdle: begin
					if (jw_take || jf_take) ldj <= 1'b0;
					if (jw_take) begin
						jb <= jbank; rr <= jbank; jy <= wb_y[jbank]; jn <= wb_n[jbank]; jw <= wb_s[jbank];
						wb_ra <= {jbank, wb_s[jbank]};
						st <= StWPrime;
					end else if (jf_take) begin
						jb <= jbank; rr <= jbank; jy <= fe_y[jbank]; jn <= fe_n[jbank]; jw <= fe_s[jbank];
						ddr_rd <= 1'b1; ddr_addr <= {BASE_HI, fe_y[jbank], fe_s[jbank]};
						ddr_burstcnt <= chunk_f; cnt <= chunk_f;
						st <= StRAcc;
					end else if (ld_take) begin
						ldj <= 1'b1; jy <= ld_y + TYS; jn <= {1'b0, ld_n}; jw <= ld_w + TXS[10:3];
						wb_ra <= {3'd0, ld_b[5:0]};
						st <= StWPrime;
					end
				end
				StWPrime: st <= StWSet;
				StWSet: begin
					ddr_we <= 1'b1; ddr_din <= src_q; ddr_addr <= {BASE_HI, jy, jw};
					ddr_burstcnt <= chunk; cnt <= chunk;
					st <= StWBeat;
				end
				StWBeat: if (!ddr_busy) begin
					ddr_din <= src_q;
					jw <= jw + 8'd1; jn <= jn - 9'd1; cnt <= cnt - 8'd1;
					if (cnt == 8'd1) begin
						ddr_we <= 1'b0;
						st <= (jn == 9'd1) ? StIdle : StWNext;
					end
					ld_fin <= ldj && cnt == 8'd1 && jn == 9'd1;
				end
				StWNext: begin
					ddr_we <= 1'b1; ddr_addr <= {BASE_HI, jy, jw};
					ddr_burstcnt <= chunk; cnt <= chunk;
					st <= StWBeat;
				end
				StRAcc: if (!ddr_busy) begin
					ddr_rd <= 1'b0;
					st <= StRData;
				end
				StRData: if (ddr_dout_ready) begin
					jw <= jw + 8'd1; jn <= jn - 9'd1; cnt <= cnt - 8'd1;
					if (cnt == 8'd1) begin
						if (jn == 9'd1) st <= StIdle;
						else begin
							ddr_rd <= 1'b1; ddr_addr <= {BASE_HI, jy, jw + 8'd1};
							ddr_burstcnt <= chunk_r; cnt <= chunk_r;
							st <= StRAcc;
						end
					end
				end
				default: st <= StIdle;
			endcase
		end
	end

	// fetched words into the read buffer
	always_ff @(posedge clk) begin
		rb_we <= st == StRData && ddr_dout_ready;
		rb_wa <= {jb, jw};
		rb_wd <= ddr_dout;
	end

endmodule
