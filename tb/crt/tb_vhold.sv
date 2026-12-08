// Vertical hold bench.  A raster with an irregular pixel enable and junk
// in blanking drives crt_vhold; the DDR3 model has random BUSY, read
// latency 20-40 clocks (+ddrlat= more) and random gaps between beats, and
// fails on a command outside the frame area or a read inside a write burst.
//   +img=<hex> +w= +h= +htot= +vtot= +mode=0 mono pix / 1 colour / 2 VT330
//   +hold=<0..3>     OSD setting
//   +force=<frame>   force an event at that frame; +events=<n> force again
//                    two frames after each event ends, n events in all
//   +frames=<n>      frames to run (the run ends early when n events are done)
//   +cover=1         require fast and slow rolls, both directions, a jump, an escape and a short step
//   +hz60=1          require every roll to be at 60 Hz speeds (0: at 70 Hz)
//   +ppmall=<prefix> frames of the events as PPM (mono amber, VT330 grey, colour)
//   +trace=<file>    per-frame phase of the events as CSV
//   +kymo=<file>     row means of the shown picture, a line per frame
// Checks on every pixel-enable clock: with no event shown the outputs are
// the inputs; during an event every active pixel equals line
// (y - off) mod vtot of the picture, black past the active lines (so
// every line is fetched in time and the stored format is lossless);
// after the frame before an event the DDR3 area equals the encoded
// picture; no DDR3 command unless an event is armed, running or just
// ended.  Per frame of an event: the shown offset is the phase set at the
// vs before; jitter within 2 lines; speed k fast 20-44 or slow 2-8 /256
// of a turn (23-51 and 2-9 for frames over F60 clocks); rolling steps
// exactly v, except a slow pass of the locked place, which jumps
// 20-116/256 of a turn once, and a fast roll's 11/16 v step to within v
// of lock once its time is up; capture only after that step or on a
// slow roll's last pass, landing 13-18/256 past
// lock, then the bounce (decaying, from the set x, -3/8 x, 5/32 x, 0);
// escapes only from fast rolls, after 2-26 frames locked, at most 6, to
// 38-64/256; the event ends after 2 frames at 0.  Colour pictures are made
// of VT340 (nibble) and VT525 (6-bit) gun values.
`timescale 1ns/1ps
module tb_vhold;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	int rstdly = 0;   // +rstdly: later reset release, other random draws
	initial begin void'($value$plusargs("rstdly=%d", rstdly)); repeat (4 + rstdly) @(posedge clk); rst_n = 1'b1; end

	int w = 800, h = 417, htot = 1160, vtot = 450, mode = 0, hold = 0, frames = 4, ddrlat = 0;
	int force_f = -1, events = 1;
	string imgf = "", ppmall = "", tracef = "";
	logic [23:0] img [1200 * 500];

	localparam logic [28:0] BASE = 29'h0610_0000;

	// pixel enable every 2nd or 3rd clock, drawn apart from the DUT's LFSR (same taps)
	logic [15:0] lf = 16'hACE1;
	logic [1:0]  gap = 2'd0;
	logic        ce = 1'b0;
	always_ff @(posedge clk) begin
		lf <= {lf[14:0], lf[15] ^ lf[13] ^ lf[12] ^ lf[10]};
		if (gap == 2'd0) begin ce <= 1'b1; gap <= 2'($urandom_range(1, 2)); end
		else begin ce <= 1'b0; gap <= gap - 2'd1; end
	end

	int x = 0, y = 0, frame = 0;
	logic [1:0]  pix;
	logic [23:0] rgb;
	logic        hs, vs, de;
	always_comb begin
		de = x < w && y < h;
		hs = x >= w + 16 && x < w + 112;
		vs = y >= h + 3 && y < h + 6;
		pix = de ? img[y * w + x][1:0] : lf[3:2];
		rgb = de ? img[y * w + x] : {lf, lf[7:0]};
	end
	always_ff @(posedge clk) if (ce) begin
		if (x == htot - 1) begin
			x <= 0;
			if (y == vtot - 1) begin y <= 0; frame <= frame + 1; end
			else y <= y + 1;
		end else x <= x + 1;
	end

	logic        force_ev = 1'b0;
	logic [1:0]  pix_o;
	logic [23:0] rgb_o;
	logic        ddr_busy = 1'b1, ddr_dr = 1'b0, ddr_rd, ddr_we;
	logic [28:0] ddr_addr;
	logic [7:0]  ddr_bc, ddr_be;
	logic [63:0] ddr_din, ddr_dout = '0;

	// frames over F60 clocks count as 60 Hz: the VT340 raster, not the others
	localparam int F60 = 1340000;
	int fclk = 0, flen = 0;
	always @(posedge clk) if (ce && x == 0 && y == 0) begin flen = fclk; fclk = 1; end else fclk++;

	crt_vhold #(.F60(F60)) dut (
		.clk, .rst_n, .ce, .hold(2'(hold)), .force_ev, .colour(mode == 1), .grey(mode == 2),
		.pix, .rgb, .hs, .vs, .de, .pix_o, .rgb_o,
		.ddr_busy, .ddr_dout, .ddr_dout_ready(ddr_dr), .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt(ddr_bc), .ddr_din, .ddr_be
	);

	// ---- DDR3 model
	logic [63:0] mem [int];
	int wn = 0, wa = 0, ncmd = 0, nwr = 0, nrd = 0;
	int rq_a [$], rq_n [$];
	int rlat = 0;
	function automatic bit inside_area(int a, int n);
		return a >= int'(BASE) && a + n <= int'(BASE) + 512 * 512;
	endfunction
	always @(posedge clk) begin
		ddr_dr <= 1'b0;
		if (ddr_rd && ddr_we) $fatal(1, "FAIL: read and write together");
		if (ddr_we && !ddr_busy) begin
			if (wn == 0) begin
				wn = int'(ddr_bc); wa = int'(ddr_addr); ncmd++; nwr++;
				if (!inside_area(wa, wn)) $fatal(1, "FAIL: write outside the area: %h", wa);
			end
			if (ddr_be != 8'hFF) $fatal(1, "FAIL: byte enables %h", ddr_be);
			mem[wa] = ddr_din; wa++; wn--;
		end
		if (ddr_rd && !ddr_busy) begin
			if (wn != 0) $fatal(1, "FAIL: read inside a write burst");
			if (!inside_area(int'(ddr_addr), int'(ddr_bc))) $fatal(1, "FAIL: read outside the area: %h", ddr_addr);
			rq_a.push_back(int'(ddr_addr)); rq_n.push_back(int'(ddr_bc)); ncmd++; nrd++;
			if (rq_a.size() == 1) rlat = $urandom_range(20, 40) + ddrlat;
		end
		if (rq_a.size() != 0) begin
			if (rlat != 0) rlat--;
			else if ($urandom_range(0, 3) != 0) begin
				ddr_dr <= 1'b1;
				ddr_dout <= mem.exists(rq_a[0]) ? mem[rq_a[0]] : 64'hDEAD_BEEF_DEAD_BEEF;
				rq_a[0]++; rq_n[0]--;
				if (rq_n[0] == 0) begin void'(rq_a.pop_front()); void'(rq_n.pop_front()); rlat = $urandom_range(20, 40) + ddrlat; end
			end
		end
		ddr_busy <= $urandom_range(0, 3) == 0;
	end

	// ---- stored format, written out from the description
	function automatic logic [63:0] entry(int line, int e);
		logic [63:0] v = 64'd0;
		if (mode == 1) begin
			for (int k = 0; k < 2; k++) begin
				int xx = 2 * e + k;
				if (xx < w) begin
					logic [23:0] c = img[line * w + xx];
					logic f = c[17:16] == c[21:20] && c[9:8] == c[13:12] && c[1:0] == c[5:4];
					v[19 * k +: 19] = {f, c[23:18], c[15:10], c[7:2]};
				end
			end
		end else begin
			for (int k = 0; k < 20; k++) begin
				int xx = 20 * e + k;
				if (xx < w) v[2 * k +: 2] = (mode == 2) ? img[line * w + xx][23:22] : img[line * w + xx][1:0];
			end
		end
		return v;
	endfunction

	// ---- checks
	int want60 = -1;
	int nev = 0, nshown = 0, nbar = 0, nbyp = 0, last_end = -10, stored_chk = 0, want_all = 0;
	int prev_est = 0, cur_est = 0;
	bit  in_event = 1'b0;
	always @(negedge clk) if (rst_n && ce) begin
		if (!dut.act) begin
			if (pix_o !== pix || rgb_o !== rgb) $fatal(1, "FAIL: frame %0d (%0d,%0d) not passed through", frame, x, y);
			nbyp++;
		end else if (de) begin
			int p = (y + int'(dut.eoff)) % vtot;
			if (p >= h) begin
				if (pix_o !== 2'd0 || rgb_o !== 24'd0) $fatal(1, "FAIL: frame %0d (%0d,%0d) blanking bar not black", frame, x, y);
				nbar++;
			end else begin
				logic [23:0] want = img[p * w + x];
				bit good = (mode == 1) ? rgb_o === want : (mode == 2) ? rgb_o[23:22] === want[23:22] : pix_o === want[1:0];
				if (!good) $fatal(1, "FAIL: frame %0d (%0d,%0d) off %0d: line %0d, got %h/%0d want %h", frame, x, y, dut.off, p, rgb_o, pix_o, want);
				nshown++;
			end
		end
	end

	// no DDR3 command while idle (and not draining the frame just ended)
	always @(posedge clk) if (rst_n && (ddr_rd || ddr_we) && !ddr_busy && wn == 0)
		if (prev_est == 0 && cur_est == 0) $fatal(1, "FAIL: frame %0d: DDR3 command while idle", frame);

	// per frame: state, stored picture after the armed frame, events, PPM
	int fd = 0;
	always @(posedge clk) if (ce && x == 0 && y == 0) begin
		prev_est = cur_est; cur_est = int'(dut.est);
		if (prev_est == 1 && cur_est == 2) begin       // armed frame stored
			if (dut.wcnt != 7'd0) $fatal(1, "FAIL: write queue not empty at frame start");
			for (int l = 0; l < h; l++)
				for (int e = 0; e < int'(dut.nq); e++) begin
					logic [63:0] m = mem.exists(int'(BASE) + l * 512 + e) ? mem[int'(BASE) + l * 512 + e] : 64'hX;
					if (m !== entry(l, e)) $fatal(1, "FAIL: stored line %0d entry %0d: %h, want %h", l, e, m, entry(l, e));
				end
			stored_chk++;
		end
		if (cur_est != 0 && !in_event) begin in_event = 1'b1; end
		if (cur_est == 0 && in_event) begin in_event = 1'b0; nev++; last_end = frame; $display("event %0d ended at frame %0d", nev, frame); end
		if (fd != 0) begin $fclose(fd); fd = 0; end
		if (ppmall != "" && (cur_est != 0 || prev_est != 0)) begin
			fd = $fopen($sformatf("%s%04d.ppm", ppmall, frame), "wb");
			$fwrite(fd, "P6\n%0d %0d\n255\n", w, h);
		end
	end
	// ---- motion, once per frame at the state update
	int tfd = 0, t16 = 0, vmin = 1 << 30, vmax = 0, off_want = -1;
	int n60 = 0, n70 = 0, nshort = 0;
	int nfast = 0, nslow = 0, nup = 0, ndown = 0, njump = 0, ncap = 0, nesc = 0, nfb = 0;
	int ev_roll = 0, ev_jumps = 0, ev_caps = 0, ev_esc = 0, lk_n = 0, lk_prev = 0, lk_x = 0;
	bit ev_fast = 0, lk_fb = 0, ev_short = 0;
	function automatic int sgn(int ph);
		return (ph < t16 / 2) ? ph : ph - t16;
	endfunction
	function automatic int iabs(int a);
		return (a < 0) ? -a : a;
	endfunction
	// T m / 256 in sixteenths of a line, as the DUT's shift-add
	function automatic bit frac_in(int val, int lo, int hi);
		int tq = t16 / 16;
		return val >= tq * lo / 16 && val <= tq * hi / 16;
	endfunction
	always @(posedge clk) if (rst_n && dut.fr1) begin
		int e0 = int'(dut.est), q0 = int'(dut.q), v = int'(dut.v), off0 = int'(dut.off);
		int jv = int'(dut.jv), xv = int'(dut.xv), evv = int'(dut.ev), wc = int'(dut.wc), npl0 = int'(dut.npl), tmr0 = int'(dut.tmr);
		bit ok0 = dut.ok, win0 = dut.s_win, cr0 = dut.s_cr, fb0 = dut.fb, fast = dut.fast, up = dut.up;
		int e1, q1, p1, st;
		t16 = 16 * int'(dut.tq);
		#1;
		e1 = int'(dut.est); q1 = int'(dut.q); p1 = int'(dut.p);
		st = (q1 - q0 + t16) % t16;
		// the offset shown in a frame is the phase set at the vs before it
		if (ok0 && off_want >= 0 && off0 != off_want) $fatal(1, "FAIL: frame %0d offset %0d, want %0d", frame, off0, off_want);
		off_want = ok0 ? p1 / 16 : -1;
		if (ok0 && e1 == 2 && (iabs(sgn(q1)) > 32 || q1 % 16 != 0)) $fatal(1, "FAIL: frame %0d jitter %0d/16 lines", frame, sgn(q1));
		if (ok0 && e0 == 2 && e1 == 3) begin
			int k = int'(dut.k);
			bit hz60 = flen > F60;
			ev_fast = fast; ev_roll = 0; ev_jumps = 0; ev_caps = 0; ev_esc = 0; ev_short = 0;
			if (q1 != 0) $fatal(1, "FAIL: frame %0d roll starts at %0d", frame, q1);
			if (fast ? (k < (hz60 ? 23 : 20) || k > (hz60 ? 51 : 44)) : (k < 2 || k > (hz60 ? 9 : 8)))
				$fatal(1, "FAIL: frame %0d k %0d, fast %0d, 60 Hz %0d", frame, k, fast, hz60);
			if (hz60) n60++; else n70++;
			if (v != ((t16 / 16 * k / 16 < 16) ? 16 : t16 / 16 * k / 16)) $fatal(1, "FAIL: frame %0d speed %0d for k %0d", frame, v, k);
			if (fast) nfast++; else nslow++;
			if (up) nup++; else ndown++;
			if (v < vmin) vmin = v;
			if (v > vmax) vmax = v;
			$display("frame %0d: %s roll %s, k %0d: %0d/16 lines per frame (%0d frames a turn)%s", frame, fast ? "fast" : "slow",
			         up ? "up" : "down", k, v, t16 / v, fast ? "" : $sformatf(", %0d passes", int'(dut.npl)));
		end
		if (ok0 && e0 == 3) begin
			if (e1 == 3) begin
				if (fb0) $fatal(1, "FAIL: frame %0d fall-back did not lock", frame);
				ev_roll++;
				if (!fast && win0) begin
					// a pass that does not lock: one jump past the locked place
					if (q1 != (cr0 ? q0 + v - t16 : 0) + jv || !frac_in(jv, 20, 90) || !frac_in(st - v, 20, 116))
						$fatal(1, "FAIL: frame %0d jump %0d -> %0d (pull %0d)", frame, q0, q1, jv);
					ev_jumps++; njump++;
				end else if (fast && st != v) begin
					// the short step before capture
					if (ev_short || tmr0 != 0 || st != v / 2 + v / 8 + v / 16 || q1 < q0 || t16 - q1 > v)
						$fatal(1, "FAIL: frame %0d step %0d (%0d -> %0d), speed %0d, timer %0d", frame, st, q0, q1, v, tmr0);
					ev_short = 1; nshort++;
				end else begin
					if (ev_short) $fatal(1, "FAIL: frame %0d not caught after the short step", frame);
					if (st != v) $fatal(1, "FAIL: frame %0d step %0d, speed %0d", frame, st, v);
					if (!fast && q1 < q0) $fatal(1, "FAIL: frame %0d slow roll passed the locked place without a jump", frame);
				end
			end else if (e1 == 4) begin
				if (fb0) begin
					if (q1 != t16 - xv / 4 - xv / 8) $fatal(1, "FAIL: frame %0d fall-back to %0d", frame, q1);
					nfb++; lk_n = 1; lk_fb = 1; lk_prev = iabs(sgn(q1));
				end else begin
					if (fast ? (!ev_short || (ev_caps == 0 && ev_roll < 64)) : (!win0 || npl0 != 1 || ev_jumps < 1 || ev_jumps > 5))
						$fatal(1, "FAIL: frame %0d caught: phase %0d, speed %0d, timer %0d, %0d jumps", frame, q0, v, tmr0, ev_jumps);
					if (q1 != xv || !frac_in(xv, 13, 18)) $fatal(1, "FAIL: frame %0d overshoot %0d", frame, q1);
					if (st > v + (fast ? 0 : wc) + xv) $fatal(1, "FAIL: frame %0d capture step %0d", frame, st);
					ncap++; ev_caps++; lk_n = 1; lk_fb = 0; lk_prev = q1; ev_short = 0;
				end
				lk_x = xv;
			end else if (e1 != 0) $fatal(1, "FAIL: frame %0d state %0d after roll", frame, e1);
		end
		if (ok0 && e0 == 4) begin
			if (e1 == 4) begin
				int b = iabs(sgn(q1));
				if (!(q1 == lk_x || q1 == t16 - lk_x / 4 - lk_x / 8 || q1 == lk_x / 8 + lk_x / 32 || q1 == 0) || b > lk_prev)
					$fatal(1, "FAIL: frame %0d bounce %0d/16 lines, overshoot %0d", frame, sgn(q1), lk_x);
				lk_prev = b; lk_n++;
			end else if (e1 == 3) begin
				if (!ev_fast || ev_esc >= 6 || q1 != evv || !frac_in(evv, 38, 64) || lk_n < 2 || lk_n > 26)
					$fatal(1, "FAIL: frame %0d escape to %0d after %0d frames locked (%0d before)", frame, q1, lk_n, ev_esc);
				ev_esc++; nesc++; ev_roll = 0;
			end else if (e1 == 0) begin
				if (q1 != 0 || lk_prev != 0 || lk_n != (lk_fb ? 6 : 8)) $fatal(1, "FAIL: frame %0d ended unlocked or after %0d frames", frame, lk_n);
				$display("frame %0d: locked, %0d catches, %0d escapes, %0d jumps", frame, ev_caps, ev_esc, ev_jumps);
			end
		end
		if (tfd != 0 && ok0 && e0 >= 2)
			$fwrite(tfd, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n", frame, e1, p1, p1 / 16, (e1 == 3 || e1 == 4) ? st : 0, v, jv, win0);
	end
	// row means of the shown picture, one line per frame
	int kfd = 0, ksum = 0;
	string kymo = "";
	always @(negedge clk) if (kfd != 0 && ce && de) begin
		ksum += (mode == 1) ? (int'(rgb_o[23:16]) + int'(rgb_o[15:8]) + int'(rgb_o[7:0])) / 3
		                    : 85 * int'((mode == 2) ? rgb_o[23:22] : pix_o);
		if (x == w - 1) begin
			$fwrite(kfd, "%0d%s", ksum / w, (y == h - 1) ? "\n" : " ");
			ksum = 0;
		end
	end
	always @(negedge clk) if (fd != 0 && ce && de) begin
		logic [23:0] c;
		if (mode == 1) c = rgb_o;
		else begin
			case ((mode == 2) ? rgb_o[23:22] : pix_o)
				2'd1:    c = 24'hAA7707;
				2'd2:    c = 24'hFFB30B;
				2'd3:    c = 24'hFFD060;
				default: c = 24'h0A0A0A;
			endcase
		end
		$fwrite(fd, "%c%c%c", c[23:16], c[15:8], c[7:0]);
	end
	always @(posedge clk) force_ev <= rst_n && ce && x == 0 && y == 0 &&
		(frame == force_f || (force_f >= 0 && nev < events && nev > 0 && frame == last_end + 2 && !in_event));

	initial begin
		void'($value$plusargs("img=%s", imgf));
		void'($value$plusargs("w=%d", w));
		void'($value$plusargs("h=%d", h));
		void'($value$plusargs("htot=%d", htot));
		void'($value$plusargs("vtot=%d", vtot));
		void'($value$plusargs("mode=%d", mode));
		void'($value$plusargs("hold=%d", hold));
		void'($value$plusargs("frames=%d", frames));
		void'($value$plusargs("ddrlat=%d", ddrlat));
		void'($value$plusargs("force=%d", force_f));
		void'($value$plusargs("events=%d", events));
		void'($value$plusargs("cover=%d", want_all));
		void'($value$plusargs("hz60=%d", want60));
		if ($value$plusargs("kymo=%s", kymo)) kfd = $fopen(kymo, "w");
		void'($value$plusargs("ppmall=%s", ppmall));
		void'($value$plusargs("trace=%s", tracef));
		if (tracef != "") begin
			tfd = $fopen(tracef, "w");
			$fwrite(tfd, "frame,state,phase16,off_lines,step16,speed16,jump16,window\n");
		end

		if (imgf != "") $readmemh(imgf, img);
		else for (int i = 0; i < w * h; i++) img[i] = {$urandom} [23:0];
		if (mode == 1)
			for (int i = 0; i < w * h; i++) begin
				logic [23:0] c = img[i];
				img[i] = (i % 7 < 3) ? {c[23:18], c[23:22], c[15:10], c[15:14], c[7:2], c[7:6]}     // 6-bit guns
				                     : {c[23:20], c[23:20], c[15:12], c[15:12], c[7:4], c[7:4]};   // nibbles
			end
		while (frame < frames && !(force_f >= 0 && nev >= events)) @(posedge clk);
		if (fd != 0) $fclose(fd);
		if (tfd != 0) $fclose(tfd);
		if (kfd != 0) $fclose(kfd);
		if (force_f >= 0 && (nev < events || stored_chk < events || nshown == 0 || nbar == 0))
			$fatal(1, "FAIL: events %0d/%0d, stored checks %0d, shown %0d, bar %0d", nev, events, stored_chk, nshown, nbar);
		if (want_all != 0 && (nfast == 0 || nslow == 0 || nup == 0 || ndown == 0 || njump == 0 || nesc == 0 || nshort == 0))
			$fatal(1, "FAIL: cover: %0d fast, %0d slow, %0d up, %0d down, %0d jumps, %0d escapes, %0d short steps", nfast, nslow, nup, ndown, njump, nesc, nshort);
		if (want60 >= 0 && (want60 != 0 ? (n60 == 0 || n70 != 0) : (n70 == 0 || n60 != 0)))
			$fatal(1, "FAIL: %0d rolls at 60 Hz, %0d at 70 Hz", n60, n70);
		if (force_f < 0 && ncmd != 0) $fatal(1, "FAIL: %0d DDR3 commands without an event", ncmd);
		$display("PASS vhold mode %0d hold %0d: %0d frames, %0d events (%0d at 60 Hz, %0d fast, %0d slow, %0d up, %0d short steps, speed %0d-%0d/16; %0d catches, %0d escapes, %0d fall-backs, %0d jumps), %0d bypass / %0d shown / %0d bar pixels checked, %0d writes / %0d reads",
		         mode, hold, frame, nev, n60, nfast, nslow, nup, nshort, (vmax == 0) ? 0 : vmin, vmax, ncap, nesc, nfb, njump, nbyp, nshown, nbar, nwr, nrd);
		$finish;
	end
endmodule
