// Border window bench: crt_window and crt_aspect on each model's raster as
// its video block drives hs, vs, hblank and vblank (VT420 with hblank one
// dot behind its counter; VT340 with dot 0 at hsync), random pixels in the
// text area and junk outside it.
//   +rast=0..5 (VT420, VT320, VT340, VT5xx, VT510, VT510 13-line) +mode=0..2 (off, CRT, full)
//   +r70 (VT420 70 Hz) +r72 (VT510 72 Hz) +c132 (VT320 132 columns) +grey (VT330)
//   +colour +invert +frames=
// Checks from frame 2: the window is a rectangle around the text with the
// expected border per side, text never outside it, black (pix 0, RGB 0)
// outside the text, text pixels unchanged (or inverted); Off passes the
// picture and display enable unchanged; arx:ary = w x pitch ratio : h.
// +fx: the old chain (crt_fx with invert, de = text area) against
// crt_window Off feeding crt_fx without invert, every output equal.
// +ppm=<file>: the chain output (window on) over one frame, with the fx
// settings +curve= +efade= +glass= +glow=.
`default_nettype none

module tb_window;

	int rast = 0, mode = 0, frames = 4, curve = 0, efade = 0, glass = 0, glow = 0;
	bit r70, r72, c132, grey, colour, invert, fx;
	string ppm_fn = "";

	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic [15:0] lf = 16'hACE1;
	logic [1:0]  gap = 2'd0;
	logic        ce = 1'b0;
	always_ff @(posedge clk) begin
		lf <= {lf[14:0], lf[15] ^ lf[13] ^ lf[12] ^ lf[10]};
		if (gap == 2'd0) begin ce <= 1'b1; gap <= lf[0] ? 2'd2 : 2'd1; end
		else begin ce <= 1'b0; gap <= gap - 2'd1; end
	end

	// ---- model rasters: outputs at counter value h of line r
	int htot, vtot, h = 0, r = 0, frame = 0;
	logic hs, vs, hb, vb;
	always_comb begin
		case (rast)
			0: begin
				hs = h >= 1032; vs = r < 16;
				hb = !(h >= 161 && h <= 960); vb = !(r >= 114 && r < 531);
			end
			1: begin
				hs = h >= 1260 && h < 1360; vs = r == 300;
				hb = h >= (c132 ? 1188 : 1200); vb = r >= 300;
			end
			2: begin
				hs = h < 104; vs = r >= 500 && r < 506;
				hb = !(h >= 196 && h < 996); vb = r > 499;
			end
			4, 5: begin
				hs = h >= 880 && h < 1012; vs = (r == vtot - 20 && h >= 880) || r == vtot - 19 || r == vtot - 18 || (r == vtot - 17 && h < 880);
				hb = h >= 802; vb = rast == 5 ? r < 34 || r >= 398 : r >= 432;
			end
			default: begin
				hs = h >= 850 && h < 970; vs = r >= 490 && r < 493;
				hb = h >= 802; vb = r >= 480;
			end
		endcase
	end
	always_ff @(posedge clk) if (ce) begin
		if (h == htot - 1) begin
			h <= 0;
			if (r == vtot - 1) begin r <= 0; frame <= frame + 1; end
			else r <= r + 1;
		end else h <= h + 1;
	end

	// text: random runs; outside: junk
	logic [1:0]  pix;
	logic [23:0] rgb, rv;
	always_ff @(posedge clk) if (ce && lf[1:0] == 2'd0) rv <= {lf, lf[15:8] ^ lf[7:0]};
	wire txt = !(hb || vb);
	always_comb begin
		pix = txt ? rv[1:0] : lf[3:2];
		rgb = txt ? rv : {lf, lf[7:0]};
	end

	// ---- DUT
	logic [1:0]  w_pix;
	logic [23:0] w_rgb;
	logic        w_de, w_txt;
	logic [2:0]  rsel;
	always_comb rsel = 3'(rast);
	crt_window dut (
		.clk, .ce, .mode(2'(mode)), .rast(rsel), .invert, .colour, .grey,
		.pix, .rgb, .hs, .vs, .hblank(hb), .vblank(vb),
		.pix_o(w_pix), .rgb_o(w_rgb), .de_o(w_de), .txt_o(w_txt)
	);
	logic [11:0] arx, ary;
	crt_aspect asp (.clk, .ce, .rast(rsel), .grey, .de(w_de), .vs, .arx, .ary);

	// ---- pixel checks
	function automatic logic [1:0] ipix(input logic [1:0] p);
		return invert ? {~p[1], p[0]} : p;
	endfunction
	function automatic logic [23:0] irgb(input logic [23:0] c);
		return !invert ? c : colour ? ~c : grey ? {~c[23:22], c[21:0]} : c;
	endfunction
	int nerr = 0;
	task automatic err(input string s);
		nerr++;
		if (nerr < 10) $display("ERR f%0d r%0d h%0d: %s", frame, r, h, s);
	endtask
	always @(posedge clk) if (ce && frame >= 2) begin
		if (w_txt != txt) err("txt_o");
		if (mode == 0) begin
			if (w_de != txt) err("off: de");
			if (w_pix != (txt ? ipix(pix) : pix) || w_rgb != (txt ? irgb(rgb) : rgb)) err("off: picture");
		end else begin
			if (txt && !w_de) err("text outside the window");
			if (!txt && (w_pix != 2'd0 || w_rgb != 24'd0)) err("border not black");
			if (txt && (w_pix != ipix(pix) || w_rgb != irgb(rgb))) err("text changed");
		end
	end

	// ---- window geometry per frame, dots counted from the end of hs
	int hx = 0, ln = 0;                  // dot from the end of hs, line from vs
	logic hs_q = 1'b0, vs_q = 1'b0;
	int ws, we, ts, te;                  // this line: window and text extent
	int lws = -1, lwe, nwl, ntl, top, bot, wfirst, tfirst, tlast, wlast;
	int g_l, g_r, g_t, g_b, g_w, g_h, nfr = 0;
	bit lin, ltxt, vpend;
	// a frame ends at the first end of hs after the rising edge of vs, as in
	// the window, so the line in progress belongs to the frame before
	always @(posedge clk) if (ce) begin
		hs_q <= hs; vs_q <= vs;
		if (vs && !vs_q) vpend = 1;
		if (!hs && hs_q) begin
			// close the line just ended
			if (lin) begin
				if (lws < 0) begin lws = ws; lwe = we; wfirst = ln; end
				else if (frame >= 2 && (ws != lws || we != lwe)) err($sformatf("window line %0d: %0d..%0d, first %0d..%0d", ln, ws, we, lws, lwe));
				if (frame >= 2 && wlast >= 0 && ln != wlast + 1) err("window lines not contiguous");
				wlast = ln;
				nwl++;
				if (ltxt) begin
					if (tfirst < 0) tfirst = ln;
					tlast = ln;
					g_l = ts - ws; g_r = we - te;
				end
			end
			hx = 0; ln++;
			lin = 0; ltxt = 0;
			if (vpend) begin
				if (frame >= 2 && nwl > 0) begin
					g_t = tfirst - wfirst; g_b = wlast - tlast;
					g_w = lwe - lws + 1; g_h = nwl;
					nfr++;
				end
				vpend = 0; ln = 0; lws = -1; nwl = 0; tfirst = -1; wlast = -1;
			end
		end else hx++;
		if (w_de) begin
			if (!lin) ws = hx;
			we = hx; lin = 1;
			if (txt) begin
				if (!ltxt) ts = hx;
				te = hx; ltxt = 1;
			end
		end
	end

	// ---- +fx: old and new chain
	logic [23:0] o_rgb, n_rgb;
	logic        o_hs, o_vs, o_de, n_hs, n_vs, n_de;
	logic        sec_o1, sec_o2, rd1, rd2, we1, we2;
	logic [5:0]  sra1, sra2;
	/* verilator lint_off UNUSEDSIGNAL */
	logic [28:0] a1, a2;
	logic [7:0]  bc1, bc2, be1, be2;
	logic [63:0] d1, d2;
	/* verilator lint_on UNUSEDSIGNAL */
	crt_fx old_fx (
		.clk, .ce, .colour, .grey, .phos(2'd1), .glow(2'(glow)), .halo(1'b1), .wide(rast == 1),
		.pix, .rgb, .hs, .vs, .de(txt), .txt(txt), .noise(2'd2), .gnoise(2'd1), .glass(2'(glass)), .band(1'b1), .ripple(2'd0),
		.rst_n(1'b1), .persist(2'd0), .invert, .burn(2'd0), .bl_start(1'b0), .bl_clr(1'b0),
		.sec_req(sec_o1), .sec_done(1'b0), .sb_ra(sra1), .sb_q(32'd0),
		.ddr_busy(1'b1), .ddr_dout(64'd0), .ddr_dout_ready(1'b0), .ddr_rd(rd1), .ddr_we(we1), .ddr_addr(a1),
		.ddr_burstcnt(bc1), .ddr_din(d1), .ddr_be(be1),
		.curve(2'(curve)), .efade(2'(efade)), .wobble(2'd0), .breath(2'd0), .hdr(1'b0),
		.rgb_o(o_rgb), .hs_o(o_hs), .vs_o(o_vs), .de_o(o_de)
	);
	crt_fx new_fx (
		.clk, .ce, .colour, .grey, .phos(2'd1), .glow(2'(glow)), .halo(1'b1), .wide(rast == 1),
		.pix(w_pix), .rgb(w_rgb), .hs, .vs, .de(w_de), .txt(w_txt), .noise(2'd2), .gnoise(2'd1), .glass(2'(glass)), .band(1'b1), .ripple(2'd0),
		.rst_n(1'b1), .persist(2'd0), .invert(1'b0), .burn(2'd0), .bl_start(1'b0), .bl_clr(1'b0),
		.sec_req(sec_o2), .sec_done(1'b0), .sb_ra(sra2), .sb_q(32'd0),
		.ddr_busy(1'b1), .ddr_dout(64'd0), .ddr_dout_ready(1'b0), .ddr_rd(rd2), .ddr_we(we2), .ddr_addr(a2),
		.ddr_burstcnt(bc2), .ddr_din(d2), .ddr_be(be2),
		.curve(2'(curve)), .efade(2'(efade)), .wobble(2'd0), .breath(2'd0), .hdr(1'b0),
		.rgb_o(n_rgb), .hs_o(n_hs), .vs_o(n_vs), .de_o(n_de)
	);
	int nfx = 0;
	always @(posedge clk) if (ce && fx && frame >= 2) begin
		if ({o_rgb, o_hs, o_vs, o_de} != {n_rgb, n_hs, n_vs, n_de}) err("chain differs");
		nfx++;
	end

	// ---- +ppm: new chain output, one frame
	logic [23:0] fb [1300 * 520];
	int ox = 0, oy = 0, pw = 0, ph = 0;
	logic nde_q = 1'b0, nvs_q = 1'b0;
	always_ff @(posedge clk) if (ce) begin
		nde_q <= n_de; nvs_q <= n_vs;
		if (n_de) begin
			if (ox < 1300 && oy < 520) fb[oy * 1300 + ox] <= n_rgb;
			ox <= ox + 1;
		end
		if (!n_de && nde_q) begin
			if (oy == 0) pw <= ox;
			ox <= 0; oy <= oy + 1;
		end
		if (n_vs && !nvs_q) begin
			if (oy != 0) ph <= oy;
			oy <= 0;
		end
	end

	// expected borders (left, right, top, bottom) and pitch ratio
	int e_l, e_r, e_t, e_b;
	real pdx, pdy;
	initial begin
		void'($value$plusargs("rast=%d", rast));
		void'($value$plusargs("mode=%d", mode));
		void'($value$plusargs("frames=%d", frames));
		void'($value$plusargs("curve=%d", curve));
		void'($value$plusargs("efade=%d", efade));
		void'($value$plusargs("glass=%d", glass));
		void'($value$plusargs("glow=%d", glow));
		void'($value$plusargs("ppm=%s", ppm_fn));
		r70 = $test$plusargs("r70");
		r72 = $test$plusargs("r72") || rast == 5;
		c132 = $test$plusargs("c132");
		grey = $test$plusargs("grey");
		colour = $test$plusargs("colour");
		invert = $test$plusargs("invert");
		fx = $test$plusargs("fx");
		case (rast)
			0: begin htot = 1160; vtot = r70 ? 536 : 625; pdx = 232.0 / 800; pdy = 168.0 / 417; end
			1: begin htot = 1395; vtot = 315; pdx = 225.0 / 1200; pdy = 160.0 / 300; end
			2: begin htot = 1024; vtot = 526; pdx = grey ? 230.0 / 800 : 240.0 / 800; pdy = grey ? 150.0 / 500 : 156.0 / 500; end
			4: begin htot = 1320; vtot = r72 ? 456 : 547; pdx = 230.0 / 800; pdy = 170.0 / 432; end
			5: begin htot = 1320; vtot = 456; pdx = 230.0 / 800; pdy = 170.0 / 432 * 547 / 456; end
			default: begin htot = 1133; vtot = 531; pdx = 230.0 / 802; pdy = 170.0 / 480; end
		endcase
		{e_l, e_r, e_t, e_b} = {32'd0, 32'd0, 32'd0, 32'd0};
		if (mode != 0) case (rast)
			0: if (mode == 1) {e_l, e_r, e_t, e_b} = {32'd62, 32'd62, 32'd41, r70 ? 32'd5 : 32'd41};
			   else           {e_l, e_r, e_t, e_b} = {32'd75, 32'd71, 32'd48, r70 ? 32'd5 : 32'd47};
			1: {e_l, e_r, e_t, e_b} = {32'd12, c132 ? 32'd24 : 32'd12, 32'd4, 32'd0};
			2: {e_l, e_r, e_t, e_b} = {32'd20, 32'd20, 32'd8, 32'd0};
			4: {e_l, e_r, e_t, e_b} = {32'd63, 32'd64, 32'd12, r72 ? 32'd5 : 32'd13};
			5: {e_l, e_r, e_t, e_b} = {32'd63, 32'd64, 32'd8, 32'd9};
			default: {e_l, e_r, e_t, e_b} = {32'd63, 32'd64, 32'd19, 32'd10};
		endcase
		wait (frame == frames);
		begin
			int k, ex, ey;
			real phys, got;
			if (nfr == 0) err("no window measured");
			if (g_l != e_l || g_r != e_r || g_t != e_t || g_b != e_b)
				err($sformatf("border L%0d R%0d T%0d B%0d, expected L%0d R%0d T%0d B%0d", g_l, g_r, g_t, g_b, e_l, e_r, e_t, e_b));
			if (g_h > 512) err("more than 512 lines");
			k = rast == 0 ? 737 : rast == 1 ? 360 : rast == 2 ? (grey ? 981 : 985) : rast == 4 ? 748 : rast == 5 ? 624 : 829;
			ex = (g_w * k + 512) / 1024;
			ey = g_h;
			if (int'(arx) != ex || int'(ary) != ey) err($sformatf("aspect %0d:%0d, expected %0d:%0d", arx, ary, ex, ey));
			phys = (g_w * pdx) / (g_h * pdy);
			got = real'(arx) / real'(ary);
			if (got / phys > 1.003 || got / phys < 0.997) err($sformatf("aspect %f, physical %f", got, phys));
			if (fx && nfx == 0) err("chain not compared");
			$display("window rast %0d mode %0d%s%s: %0d x %0d, L%0d R%0d T%0d B%0d, %0.1f x %0.1f mm, aspect %0d:%0d = %0.4f",
				rast, mode, r70 ? " 70Hz" : r72 ? " 72Hz" : "", c132 ? " 132col" : "", g_w, g_h, g_l, g_r, g_t, g_b,
				g_w * pdx, g_h * pdy, arx, ary, got);
		end
		if (ppm_fn != "") begin
			int f = $fopen(ppm_fn, "wb");
			$fwrite(f, "P6\n%0d %0d\n255\n", pw, ph);
			for (int y = 0; y < ph; y++)
				for (int xx = 0; xx < pw; xx++)
					$fwrite(f, "%c%c%c", fb[y * 1300 + xx][23:16], fb[y * 1300 + xx][15:8], fb[y * 1300 + xx][7:0]);
			$fclose(f);
		end
		if (nerr != 0) $fatal(1, "FAIL: %0d errors", nerr);
		$display("PASS");
		$finish;
	end

endmodule
