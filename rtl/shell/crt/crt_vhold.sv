// Loss of vertical hold, on the terminal's raw picture before the rest of
// the CRT chain.  Now and then (LFSR-random, mean interval set by `hold`)
// the vertical oscillator falls out of lock: a few frames of jitter, then
// the picture rolls up or down at a steady speed.  A fast roll (5-12
// turns a second at any frame rate) catches when its time is up: a
// shorter last step, then it overshoots the locked place, bounces, and
// either stays locked or, at random, holds 2-26 frames and slips out
// again.  A slow roll (under 2.2 turns a second) jumps a random 0.08-0.45
// of a turn on each pass of the locked place and locks on its last pass.
// During an event output line y shows line (y - off) mod T of the stored
// frame (T = all lines of the frame);
// positions past the active lines are the blanking bar, shown black.  The
// raster timing (de, hs, vs) is never changed.
//
// Frames go to DDR3 only from one frame before an event until it ends.
// Lines are stored one per 4 KB at BASE (word address): entries of 40
// bits in the low bits of each word, 20 pixels per entry for the mono
// models (pix, or the VT330 level rgb[23:22]), 2 for colour (per gun the
// top six bits, and one flag per pixel: the low two bits repeat bits 5:4
// (VT340 nibbles) or 7:6 (VT525 6-bit guns)).  Each line is padded to the
// frame's widest line rounded up to 8 entries.  Up to 512 active lines and
// 512 entries per line; anything larger never starts an event.
//
// Output line y reads from a two-line buffer (slot y & 1), filled from
// DDR3 between the end of line y - 2 and the start of line y; lines 0 and
// 1 are fetched at vs.  When idle the outputs are the inputs (a mux with
// a constant select), so the stage adds no latency.  Needs ce at most
// every second clock: the buffer read for the next pixel happens the
// clock after the current one is taken.
`default_nettype none

module crt_vhold #(
	parameter logic [28:0] BASE = 29'h0610_0000,  // byte 0x30800000
	parameter int unsigned F60  = 1333333         // clocks: longer frames are 60 Hz (65 Hz at 86.67 MHz)
) (
	input  wire         clk,
	input  wire         rst_n,
	input  wire         ce,
	input  wire  [1:0]  hold,          // off, rare, occasional, frequent
	input  wire         force_ev,      // start an event after the next frame
	input  wire         colour,
	input  wire         grey,
	input  wire  [1:0]  pix,
	input  wire  [23:0] rgb,
	input  wire         hs,
	input  wire         vs,
	input  wire         de,
	output logic [1:0]  pix_o,
	output logic [23:0] rgb_o,
	input  wire         ddr_busy,
	/* verilator lint_off UNUSEDSIGNAL */
	input  wire  [63:0] ddr_dout,      // entries in bits 39:0
	/* verilator lint_on UNUSEDSIGNAL */
	input  wire         ddr_dout_ready,
	output logic        ddr_rd,
	output logic        ddr_we,
	output logic [28:0] ddr_addr,
	output logic [7:0]  ddr_burstcnt,
	output logic [63:0] ddr_din,
	output logic [7:0]  ddr_be
);

	// ------------------------------------------------------------ raster
	// Justification: (reg-a) previous de/hs/vs for the edges
	logic de_q, hs_q, vs_q;
	always_ff @(posedge clk) if (ce) begin de_q <= de; hs_q <= hs; vs_q <= vs; end
	wire px    = ce && de;
	wire lend  = ce && de_q && !de;
	wire hrise = ce && hs && !hs_q;
	wire frame = ce && vs && !vs_q;

	// position of the pixel on the input: entry and pixel in the entry
	// Justification: (reg-a) counters
	logic [4:0] sub;
	logic [9:0] ent;
	wire [4:0] slast = colour ? 5'd1 : 5'd19;
	always_ff @(posedge clk) begin
		if (lend)      begin sub <= 5'd0; ent <= 10'd0; end
		else if (px) begin
			if (sub == slast) begin sub <= 5'd0; ent <= ent + 10'd1; end
			else sub <= sub + 5'd1;
		end
	end

	// Justification: (reg-a) active line, lines since vs, widest line
	logic [9:0]  yi, nmax;
	logic [10:0] tl;
	wire  [9:0]  lent = ent + {9'd0, sub != 5'd0};
	always_ff @(posedge clk) begin
		if (frame)     yi <= 10'd0;
		else if (lend) yi <= yi + 10'd1;
		if (frame)      tl <= 11'd0;
		else if (hrise) tl <= tl + 11'd1;
		if (frame)                    nmax <= 10'd0;
		else if (lend && lent > nmax) nmax <= lent;
	end

	// last frame's size: active lines, all lines, entries per line (x8)
	// Justification: (reg-a) frame measurements, the frame before for stability
	logic [9:0]  hq, hp, nq, np;
	logic [10:0] tq, tp;
	/* verilator lint_off UNUSEDSIGNAL */
	wire  [10:0] nr = {1'b0, nmax} + 11'd7;
	/* verilator lint_on UNUSEDSIGNAL */
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			hq <= 10'd0; tq <= 11'd0; nq <= 10'd0; hp <= 10'd0; tp <= 11'd0; np <= 10'd0;
		end else if (frame) begin
			hp <= hq; tp <= tq; np <= nq;
			hq <= yi; tq <= tl;
			nq <= (nr[10:3] > 8'd64) ? 10'h3FF : {nr[9:3], 3'd0};
		end
	end
	// 60 Hz frames roll at k 37/32 to keep the turns a second of 70 Hz
	// Justification: (reg-a) clocks in the frame, frame longer than F60
	localparam int FW = $clog2(F60 + 1);
	logic [FW-1:0] fcl;
	logic          flong, f60;
	always_ff @(posedge clk) begin
		if (frame) begin fcl <= '0; flong <= 1'b0; f60 <= flong; end
		else begin
			fcl <= fcl + 1'b1;
			if (fcl == FW'(F60)) flong <= 1'b1;
		end
	end

	wire ok = hq == hp && tq == tp && nq == np && hq != 10'd0 && hq <= 10'd512 &&
	          nq != 10'd0 && nq <= 10'd512 && tq > {1'b0, hq} && tq >= 11'd64 && tq < 11'd1024;

	// ------------------------------------------------------------ events
	// Justification: (reg-a) LFSR for the timing of events
	logic [15:0] lf;
	always_ff @(posedge clk) begin
		if (!rst_n) lf <= 16'h5EED;
		else        lf <= {lf[14:0], lf[15] ^ lf[13] ^ lf[12] ^ lf[10]};
	end

	typedef enum logic [2:0] {E_IDLE, E_ARM, E_JIT, E_ROLL, E_LOCK} est_e;
	// Justification: (reg-a) event state, timers, draws, phase, latched overshoot
	est_e        est;
	logic        cap, act, fpend, fr1, fr2;
	logic        up, fast, ep, fb, s7;
	logic [12:0] cnt;
	logic [5:0]  k;
	logic [4:0]  tn, hld;
	logic [2:0]  npl, eps;
	logic [7:0]  tmr;
	logic [9:0]  off;
	logic [14:0] q;
	logic [12:0] xl;

	wire [14:0] t16 = {tq, 4'd0};
	wire [12:0] reload = (hold == 2'd1) ? 13'd2152 + {1'd0, lf[11:0]} :
	                     (hold == 2'd2) ? 13'd888  + {3'd0, lf[9:0]}  : 13'd164 + {4'd0, lf[8:0]};
	logic signed [3:0] jit;
	always_comb begin
		case (lf[2:0])
			3'd0:    jit = -4'sd2;
			3'd1:    jit = -4'sd1;
			3'd3:    jit = 4'sd1;
			3'd4:    jit = 4'sd2;
			3'd5:    jit = -4'sd1;
			3'd6:    jit = 4'sd1;
			default: jit = 4'sd0;
		endcase
	end
	wire [14:0] jq = (jit < 0) ? t16 - {9'd0, 2'(-jit), 4'd0} : {9'd0, 2'(jit), 4'd0};

	// Draws.  Per event: up (5/8), fast (5/8), k/256 of a turn per frame
	// (fast 20-44, slow 2-8; 23-51 and 2-9 at 60 Hz).  At the roll: slow
	// passes 2-6 (4-6 for k >= 5), fast roll time 64-255 frames.  Per lock: escape (1/2), hold 2-26
	// frames; per escape: falls straight back (1/4).
	wire [4:0]  kf5 = (lf[10:6] > 5'd24) ? lf[10:6] - 5'd16 : lf[10:6];
	wire [5:0]  kb  = (lf[5:3] < 3'd5) ? 6'd20 + {1'b0, kf5} : 6'd2 + {3'd0, (lf[8:6] == 3'd7) ? 3'd3 : lf[8:6]};
	/* verilator lint_off UNUSEDSIGNAL */
	wire [7:0]  kb5 = {kb, 2'd0} + {2'd0, kb} + 8'd16;
	/* verilator lint_on UNUSEDSIGNAL */
	wire [5:0]  kd  = f60 ? kb + {3'd0, kb5[7:5]} : kb;
	wire [2:0]  np0 = 3'd2 + ((lf[2:0] > 3'd4) ? lf[2:0] - 3'd4 : lf[2:0]);
	wire [2:0]  npd = (k >= 6'd5 && np0 < 3'd4) ? 3'd4 : np0;
	wire [7:0]  tmd = 8'd64 + {(lf[15:14] == 2'd3) ? 2'd1 : lf[15:14], lf[13:8]};
	wire [4:0]  hd  = 5'd2 + ((lf[8:4] > 5'd24) ? lf[8:4] - 5'd16 : lf[8:4]);

	// Sizes as fractions m/256 of a turn, in sixteenths of a line: T16 m / 256
	// = tq m / 16, shift-add MSB first, 8 clocks each after vs: speed v
	// (m = k), pull-in window (26), jump (20-90), overshoot (13-18), escape
	// (38-64).  The random ones are drawn every frame and taken when used.
	// Justification: (reg-a) product slot, step, multiplier, sum, products
	logic [2:0]  sl, sb;
	logic        mrun;
	logic [6:0]  mm, mnx;
	logic [16:0] acc;
	logic [12:0] vp, wc, jv, xv, ev;
	always_comb
		case (sl)
			3'd0:    mnx = 7'd26;
			3'd1:    mnx = 7'd20 + ((lf[6:0] > 7'd70) ? lf[6:0] - 7'd64 : lf[6:0]);
			3'd2:    mnx = 7'd13 + {4'd0, (lf[2:0] > 3'd5) ? lf[2:0] - 3'd4 : lf[2:0]};
			3'd3:    mnx = 7'd38 + {2'd0, (lf[4:0] > 5'd26) ? lf[4:0] - 5'd16 : lf[4:0]};
			default: mnx = 7'd0;
		endcase
	always_ff @(posedge clk) begin
		if (!rst_n) mrun <= 1'b0;
		else if (fr2) begin mrun <= 1'b1; sl <= 3'd0; sb <= 3'd0; acc <= 17'd0; mm <= {1'b0, k}; end
		else if (mrun) begin
			if (sb == 3'd7) begin
				unique case (sl)
					3'd0:    vp <= acc[16:4];
					3'd1:    wc <= acc[16:4];
					3'd2:    jv <= acc[16:4];
					3'd3:    xv <= acc[16:4];
					default: ev <= acc[16:4];
				endcase
				sl <= sl + 3'd1; sb <= 3'd0; acc <= 17'd0; mm <= mnx;
				if (sl == 3'd4) mrun <= 1'b0;
			end else begin
				acc <= {acc[15:0], 1'b0} + (mm[6] ? {6'd0, tq} : 17'd0);
				mm  <= {mm[5:0], 1'b0};
				sb  <= sb + 3'd1;
			end
		end
	end
	wire [12:0] v = (vp < 13'd16) ? 13'd16 : vp;   // at least one line
	wire [12:0] v7 = {1'b0, v[12:1]} + {3'd0, v[12:3]} + {4'd0, v[12:4]};   // 11/16 v

	// Next-phase candidates, from state that only changes at vs.  q is the
	// phase in the roll direction (sixteenths of a line past lock), always
	// moving forward.
	// Justification: (reg-a) pipeline of the next-phase computation
	logic [14:0] s_qa, s_qn, s_jl, s_n38, s_n38v, s_p5, s_q7;
	logic        s_cr, s_win, s_lw;
	wire  [15:0] ex = {1'b0, s_qa} - {1'b0, t16};
	always_ff @(posedge clk) begin
		s_qa   <= q + {2'd0, v};
		s_cr   <= !ex[15];
		s_qn   <= ex[15] ? s_qa : ex[14:0];
		s_win  <= {1'b0, s_qa} + {3'd0, wc} >= {1'b0, t16};
		s_jl   <= (s_cr ? s_qn : 15'd0) + {2'd0, jv};
		s_n38  <= t16 - {4'd0, xl[12:2]} - {5'd0, xl[12:3]};
		s_n38v <= t16 - {4'd0, xv[12:2]} - {5'd0, xv[12:3]};
		s_p5   <= {5'd0, xl[12:3]} + {7'd0, xl[12:5]};
		// a fast roll's last step before capture: 11/16 v, landing within v of lock
		s_q7   <= q + {2'd0, v7};
		s_lw   <= s_q7 < t16 && {1'b0, s_q7} + {3'd0, v} >= {1'b0, t16};
	end
	wire [14:0] bnc = (tn < 5'd1) ? {2'd0, xl} : (tn < 5'd3) ? s_n38 : (tn < 5'd5) ? s_p5 : 15'd0;
	wire        fin = est == E_LOCK && !ep && tn == 5'd7;
	// screen phase: the picture moves down as p grows
	wire [14:0] p = (up && q != 15'd0) ? t16 - q : q;

	always_ff @(posedge clk) begin
		fr1 <= frame;
		fr2 <= fr1;
		if (fr2) off <= 10'(p >> 4);
	end

	always_ff @(posedge clk) begin
		if (!rst_n) fpend <= 1'b0;
		else if (force_ev) fpend <= 1'b1;
		else if (fr1 && (!ok || fin)) fpend <= 1'b0;
	end

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			est <= E_IDLE; cap <= 1'b0; act <= 1'b0; q <= 15'd0; cnt <= 13'd4095;
			tn <= 5'd0; npl <= 3'd0; ep <= 1'b0; fb <= 1'b0; s7 <= 1'b0; eps <= 3'd0; tmr <= 8'd0;
		end else if (fr1) begin
			if (!ok || (hold == 2'd0 && !fpend)) begin
				est <= E_IDLE; cap <= 1'b0; act <= 1'b0; q <= 15'd0; cnt <= reload;
			end else begin
				unique case (est)
					E_IDLE: begin
						up <= lf[2:0] < 3'd5; fast <= lf[5:3] < 3'd5; k <= kd;
						if (fpend || cnt == 13'd0) begin est <= E_ARM; cap <= 1'b1; end
						else cnt <= cnt - 13'd1;
					end
					E_ARM: begin
						est <= E_JIT; act <= 1'b1; tn <= {3'd0, lf[4:3]} + 5'd3; q <= jq;
					end
					E_JIT: begin
						q <= jq;
						tn <= tn - 5'd1;
						if (tn == 5'd1) begin
							est <= E_ROLL; q <= 15'd0; npl <= npd; tmr <= tmd; eps <= 3'd0; fb <= 1'b0; s7 <= 1'b0;
						end
					end
					E_ROLL: begin
						if (tmr != 8'd0) tmr <= tmr - 8'd1;
						if (fb) begin
							// fell straight back: lands short of lock
							est <= E_LOCK; tn <= 5'd2; q <= s_n38v; xl <= xv; fb <= 1'b0;
							ep <= eps != 3'd6 && lf[3]; hld <= hd + 5'd2;
						end else if (fast ? s7 : (s_win && npl == 3'd1)) begin
							// caught: overshoot past lock, then the bounce
							est <= E_LOCK; tn <= 5'd0; q <= {2'd0, xv}; xl <= xv; s7 <= 1'b0;
							ep <= fast && eps != 3'd6 && lf[3]; hld <= hd;
						end else if (fast && tmr == 8'd0 && s_lw) begin
							q <= s_q7; s7 <= 1'b1;
						end else if (!fast && s_win) begin
							// a pass that does not lock jumps past the locked place
							q <= s_jl; npl <= npl - 3'd1;
						end else q <= s_qn;
					end
					E_LOCK: begin
						tn <= tn + 5'd1;
						if (ep && tn + 5'd1 >= hld) begin
							est <= E_ROLL; q <= {2'd0, ev}; eps <= eps + 3'd1; fb <= lf[10:9] == 2'd0;
						end else if (fin) begin
							est <= E_IDLE; cap <= 1'b0; act <= 1'b0; q <= 15'd0; cnt <= reload;
						end else q <= bnc;
					end
					default: est <= E_IDLE;
				endcase
			end
		end
	end

	// ------------------------------------------------------------ capture
	wire [1:0]  mpx = grey ? rgb[23:22] : pix;
	wire        cfl = rgb[17:16] == rgb[21:20] && rgb[9:8] == rgb[13:12] && rgb[1:0] == rgb[5:4];
	wire [18:0] cpx = {cfl, rgb[23:18], rgb[15:10], rgb[7:2]};

	// Justification: (reg-a) entry being filled
	logic [39:0] pk;
	logic [39:0] pk_n;
	always_comb begin
		pk_n = pk;
		if (colour) begin
			if (sub[0]) pk_n[37:19] = cpx;
			else        pk_n[18:0]  = cpx;
		end else pk_n[{sub, 1'b0} +: 2] = mpx;
	end
	always_ff @(posedge clk) begin
		if (px)                          pk <= (sub == slast) ? 40'd0 : pk_n;
		else if (padding && part && cap) pk <= 40'd0;
	end

	// line end: flush the partial entry, pad to nq entries
	// Justification: (reg-a) padding in progress, entries pushed in the line, frame tag, overflow
	logic       padding, part, first, ovf;
	logic [9:0] pc;
	logic       push;
	logic [40:0] pd;
	logic [6:0] wp, rp, rp_n;
	wire  [6:0] wcnt = wp - rp;
	wire        wfull = wcnt[6];
	always_comb begin
		push = 1'b0; pd = {first, 40'd0};
		if (cap && !ovf) begin
			if (px && sub == slast) begin push = 1'b1; pd = {first, pk_n}; end
			else if (padding && !px) begin push = pc < nq; pd = {first, part ? pk : 40'd0}; end
		end
	end
	always_ff @(posedge clk) begin
		if (!rst_n) begin padding <= 1'b0; part <= 1'b0; pc <= 10'd0; first <= 1'b0; ovf <= 1'b0; end
		else begin
			if (fr1) begin first <= 1'b1; ovf <= 1'b0; end
			else if (push && !wfull) first <= 1'b0;
			if (push && wfull) ovf <= 1'b1;
			if (lend) begin padding <= 1'b1; part <= sub != 5'd0; end
			else if (padding && !px) begin
				part <= 1'b0;
				if (pc >= nq || !cap || ovf) padding <= 1'b0;
			end
			if (padding && !px && (pc >= nq || !cap || ovf)) pc <= 10'd0;
			else if (push && !wfull) pc <= pc + 10'd1;
		end
	end

	// write queue, 64 entries
	(* ramstyle = "no_rw_check, MLAB" *) logic [40:0] wq [64];
	logic [40:0] wq_q;
	always_ff @(posedge clk) begin
		if (push && !wfull) wq[wp[5:0]] <= pd;
		wq_q <= wq[rp_n[5:0]];
	end

	// ------------------------------------------------------------ fetch
	// line requests: line 0 and 1 at the start of the frame, y + 2 at the end of line y
	// Justification: (reg-a) pending requests, fetch in progress, bar flags
	logic       rq0v, rq1v;
	logic [9:0] rq0;
	logic       f_act, f_slot;
	logic [8:0] f_line;
	logic [9:0] f_iss, f_got;
	logic [1:0] bar;
	// output line y shows line y - off
	wire  [9:0]  eoff = (off == 10'd0) ? 10'd0 : 10'(tq - {1'b0, off});
	wire  [10:0] pr  = {1'b0, rq0} + {1'b0, eoff};
	wire  [10:0] pw  = (pr >= tq) ? pr - tq : pr;
	wire         take = rq0v && !f_act;
	always_ff @(posedge clk) begin
		if (!rst_n) begin rq0v <= 1'b0; rq1v <= 1'b0; rq0 <= 10'd0; end
		else if (fr2 && act) begin rq0v <= 1'b1; rq0 <= 10'd0; rq1v <= 1'b1; end
		else if (lend && act && yi + 10'd2 < hq) begin rq0v <= 1'b1; rq0 <= yi + 10'd2; rq1v <= 1'b0; end
		else if (take) begin rq0v <= rq1v; rq0 <= 10'd1; rq1v <= 1'b0; end
	end
	always_ff @(posedge clk) begin
		if (!rst_n) begin f_act <= 1'b0; bar <= 2'b00; f_slot <= 1'b0; f_line <= 9'd0; f_got <= 10'd0; end
		else begin
			if (take) begin
				f_slot <= rq0[0];
				f_line <= pw[8:0];
				f_got  <= 10'd0;
				bar[rq0[0]] <= pw >= {1'b0, hq};
				f_act  <= pw < {1'b0, hq};
			end else if (ddr_dout_ready && f_act) begin
				f_got <= f_got + 10'd1;
				if (f_got + 10'd1 == nq) f_act <= 1'b0;
			end
		end
	end

	// two-line buffer
	(* ramstyle = "M10K, no_rw_check" *) logic [39:0] lb [1024];
	logic [39:0] lb_q;
	always_ff @(posedge clk) begin
		if (ddr_dout_ready && f_act) lb[{f_slot, f_got[8:0]}] <= ddr_dout[39:0];
		lb_q <= lb[{yi[0], ent[8:0]}];
	end

	// ------------------------------------------------------------ DDR3
	typedef enum logic [1:0] {D_IDLE, D_WR, D_RD} dst_e;
	// Justification: (reg-a) port state, burst beats left, write line/word
	dst_e       dst;
	// queue head read ahead: the next word is in wq_q the clock after a
	// beat is taken, so a burst's beats need no gaps; a cut-off frame is dropped
	always_comb
		if (dst == D_WR && !ddr_busy)                            rp_n = rp + 7'd1;
		else if (!(push && !wfull) && fr1 && ovf && dst == D_IDLE) rp_n = wp;
		else                                                     rp_n = rp;
	logic [3:0] wbl;
	logic [8:0] wline;
	logic [9:0] wword;
	wire        rneed = f_act && f_iss != nq;
	wire  [9:0] rleft = nq - f_iss;
	assign ddr_din = {24'd0, wq_q[39:0]};
	assign ddr_be  = 8'hFF;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			dst <= D_IDLE; ddr_rd <= 1'b0; ddr_we <= 1'b0; ddr_addr <= BASE; ddr_burstcnt <= 8'd1;
			rp <= 7'd0; wp <= 7'd0; wbl <= 4'd0; wline <= 9'd0; wword <= 10'd0; f_iss <= 10'd0;
		end else begin
			if (push && !wfull) wp <= wp + 7'd1;
			rp <= rp_n;
			if (take) f_iss <= 10'd0;
			unique case (dst)
				D_IDLE: begin
					if (wcnt >= 7'd32 || (!rneed && wcnt >= 7'd8)) begin
						dst <= D_WR; ddr_we <= 1'b1; ddr_burstcnt <= 8'd8; wbl <= 4'd8;
						ddr_addr <= BASE + {11'd0, wq_q[40] ? 9'd0 : wline, wq_q[40] ? 9'd0 : wword[8:0]};
						if (wq_q[40]) begin wline <= 9'd0; wword <= 10'd0; end
					end else if (rneed && !take) begin
						dst <= D_RD; ddr_rd <= 1'b1;
						ddr_burstcnt <= (rleft > 10'd128) ? 8'd128 : rleft[7:0];
						ddr_addr <= BASE + {11'd0, f_line, f_iss[8:0]};
					end
				end
				D_WR: if (!ddr_busy) begin
					wbl <= wbl - 4'd1;
					if (wbl == 4'd1) begin ddr_we <= 1'b0; dst <= D_IDLE; end
					if (wword + 10'd1 == nq) begin wword <= 10'd0; wline <= wline + 9'd1; end
					else wword <= wword + 10'd1;
				end
				D_RD: if (!ddr_busy) begin
					ddr_rd <= 1'b0; f_iss <= f_iss + {2'd0, ddr_burstcnt}; dst <= D_IDLE;
				end
				default: dst <= D_IDLE;
			endcase
		end
	end

	// ------------------------------------------------------------ output
	logic [18:0] cq;
	logic [1:0]  mq;
	function automatic logic [7:0] gun(input logic [5:0] h, input logic f);
		gun = {h, f ? h[3:2] : h[5:4]};
	endfunction
	always_comb begin
		pix_o = pix;
		rgb_o = rgb;
		cq = sub[0] ? lb_q[37:19] : lb_q[18:0];
		mq = lb_q[{sub, 1'b0} +: 2];
		if (act && de) begin
			if (bar[yi[0]]) begin pix_o = 2'd0; rgb_o = 24'd0; end
			else if (colour) begin pix_o = 2'd0; rgb_o = {gun(cq[17:12], cq[18]), gun(cq[11:6], cq[18]), gun(cq[5:0], cq[18])}; end
			else begin pix_o = mq; rgb_o = {mq, 22'd0}; end
		end
	end

endmodule
