// lk_led_ovl on a synthetic raster.  Frames:
//   0-1   800x240, off: output = input 6 pixels later, bit-exact
//   2-4   on, lights 0000, 1111, 0101: panel checked and dumped
//   5     on/off/on within the frame: syncs and blanks only
//   6     1280x1024 from mid-frame (7 unchecked while it settles)
//   8-10  lights 0000, 1111, 0101; 11 off
//   12    1024x768 from mid-frame; 14 lights 0101
//   15    1224x304 from mid-frame, past its vsync (16-17 unchecked while
//         it settles); 18-20 lights 0000, 1111, 0101
// Scale: x2 at width 1000 or more, y2 at height 700 or more.
// Every frame: hs, vs, hblank, vblank = input 6 pixels later; while on,
// pixels outside the panel unchanged.
//   +cediv=<n>  ce_pix every n clocks   +deonly  hblank = ~de, vblank = 0
//   +out=<dir>  PPM dumps
//   +pc         PC lights (NUM CAPS SCRL); frames 4, 8, 10, 14, 18, 20 use
//               lights 0001, 0010, 0001, 0100, 0010, 0100 to tell the lamps apart
`timescale 1ns/1ps
module tb_ledovl;
	localparam int LAT = 6;
	localparam int PW = 75, PWP = 57, PH = 17, MX = 6, MY = 4;
	localparam logic [23:0] C_PANEL = 24'h141414, C_TEXT = 24'hC8C8C8, C_ON = 24'h30FF40, C_OFF = 24'h404040;

	logic clk = 0;
	always #5 clk = ~clk;

	int cediv, deonly, pc, pw, nl;
	string out;
	logic [3:0] cec = 0;
	logic ce;
	assign ce = cec == 0;
	always_ff @(posedge clk) cec <= (cec == 4'(cediv - 1)) ? 4'd0 : cec + 4'd1;

	// ---- raster: active first, then blanking
	int W = 800, H = 240, nW = 0, nH = 0;
	int hc = 0, vc = 0, fr = 0, since = 9;
	logic       en = 0;
	logic [3:0] leds = 4'b1111;
	logic [7:0] r, g, b;
	logic       hs, vs, hb, vb, act;
	always_comb begin
		act = hc < W && vc < H;
		hb  = deonly ? !act : hc >= W;
		vb  = deonly ? 1'b0 : vc >= H;
		hs  = hc >= W + 16 && hc < W + 48;
		vs  = vc >= H + 3 && vc < H + 6;
		r = 8'(hc);
		g = 8'(vc);
		b = 8'(hc ^ vc ^ fr);
	end

	// frame plan, applied at the start of each frame
	task automatic plan(int f);
		case (f)
			0:  begin en<= 0; leds<= 4'b1111; end
			2:  begin en<= 1; leds<= 4'b0000; end
			3:  leds<= 4'b1111;
			4:  leds<= pc ? 4'b0001 : 4'b0101;
			8:  leds<= pc ? 4'b0010 : 4'b0000;
			9:  leds<= 4'b1111;
			10: leds<= pc ? 4'b0001 : 4'b0101;
			18: leds<= pc ? 4'b0010 : 4'b0000;
			19: leds<= 4'b1111;
			20: leds<= pc ? 4'b0100 : 4'b0101;
			11: en<= 0;
			13: en<= 1;
			default: ;
		endcase
	endtask

	always @(posedge clk) if (ce) begin
		if (hc == W + 95) begin
			hc <= 0;
			if (vc >= H + 15) begin
				vc <= 0;
				fr <= fr + 1;
				since <= since + 1;
				plan(fr + 1);
			end else
				vc <= vc + 1;
		end else
			hc <= hc + 1;
		// mid-frame events
		if (hc == 0 && vc == H / 2) begin
			if (fr == 5) en <= 0;
			if (fr == 6) begin W <= 1280; H <= 1024; since <= 0; end
			if (fr == 12) begin W <= 1024; H <= 768; since <= 0; end
			if (fr == 15) begin W <= 1224; H <= 304; since <= -1; end
			if (fr == 13 && pc) leds <= 4'b0100;
		end
		if (hc == W / 2 && vc == H / 2 + 7 && fr == 5) en <= 1;
	end

	// ---- DUT
	logic [7:0] ro, go, bo;
	logic       hso, vso, hbo, vbo;
	lk_led_ovl dut (
		.clk(clk), .ce_pix(ce), .en(en), .pc(pc[0]), .leds(leds),
		.r(r), .g(g), .b(b), .hs(hs), .vs(vs), .hblank(hb), .vblank(vb),
		.r_o(ro), .g_o(go), .b_o(bo), .hs_o(hso), .vs_o(vso), .hblank_o(hbo), .vblank_o(vbo)
	);

	// ---- reference: the input LAT pixels back, with its position and plan
	typedef struct packed {
		logic [23:0] rgb;
		logic [3:0]  syn;
		logic        act, en, chk;
		logic [3:0]  leds;
		logic [11:0] x, y, w, h;
		logic [7:0]  f;
	} smp_t;
	smp_t ring [16];
	int   n = 0, errs = 0, chk_px = 0, frames_chk = 0;

	// panel window (panel plus 8 pixels around), one frame
	localparam int WMAX = 2 * PW + 16, HMAX = 2 * PH + 16;
	logic [23:0] win [HMAX][WMAX];
	int   wx0, wy0, ww, wh, wsx, wsy, wl, wW, wH;
	logic wchk = 0;

	function automatic int scx(int w); return (w >= 1000) ? 2 : 1; endfunction
	function automatic int scy(int h); return (h >= 700) ? 2 : 1; endfunction

	task automatic fail(string m);
		errs++;
		if (errs <= 20) $display("FAIL %s (frame %0d)", m, fr);
	endtask

	// Checks one stored panel: sx x sy blocks uniform, colours from the set,
	// lamps by the lights, labels present; prints a scale-free hash
	task automatic panel_check();
		int sx = wsx, sy = wsy;
		logic [23:0] u [PH][PW];
		int txt [4];
		int unsigned hsh = 0;
		for (int k = 0; k < 4; k++) txt[k] = 0;
		for (int y = 0; y < PH * sy; y++)
			for (int x = 0; x < pw * sx; x++) begin
				logic [23:0] p = win[y + 8][x + 8];
				if (p != win[(y / sy) * sy + 8][(x / sx) * sx + 8]) fail($sformatf("block not uniform at %0d,%0d", x, y));
			end
		for (int y = 0; y < PH; y++)
			for (int x = 0; x < pw; x++) begin
				u[y][x] = win[y * sy + 8][x * sx + 8];
				if (!(u[y][x] inside {C_PANEL, C_TEXT, C_ON, C_OFF})) fail($sformatf("colour %06x at unit %0d,%0d", u[y][x], x, y));
				hsh = hsh * 31 + 32'(u[y][x]);
			end
		if (u[0][0] != C_PANEL || u[PH-1][pw-1] != C_PANEL) fail("panel corners");
		for (int k = 0; k < nl; k++) begin
			logic [23:0] want = (pc ? wl[pcb[k]] : wl[3 - k]) ? C_ON : C_OFF;
			for (int y = 3; y <= 6; y++)
				for (int x = 3 + 18 * k; x < 18 + 18 * k; x++)
					if (u[y][x] != want) fail($sformatf("lamp %0d at %0d,%0d: %06x", k, x, y, u[y][x]));
			for (int y = 9; y <= 13; y++)
				for (int x = 3 + 18 * k; x < 18 + 18 * k; x++) begin
					int c = (x - 3 - 18 * k) / 4, cx = (x - 3 - 18 * k) % 4;
					string l = pc ? lblp[k] : lbl[k];
					logic on = cx < 3 && glyph(l[c], y - 9, cx);
					if ((u[y][x] == C_TEXT) != on) txt[k]++;
				end
			if (txt[k] != 0) fail($sformatf("label %s: %0d dots wrong", pc ? lblp[k] : lbl[k], txt[k]));
		end
		$display("panel %0dx%0d leds %04b scale %0dx%0d hash %08x pc %0d", wW, wH, 4'(wl), sx, sy, hsh, pc);
		frames_chk++;
	endtask

	string lbl [4] = '{"HOLD", "LOCK", "COMP", "WAIT"};
	string lblp [3] = '{"NUM ", "CAPS", "SCRL"};
	int    pcb [3] = '{1, 0, 2};
	function automatic logic glyph(byte ch, int row, int col);
		string rows [5];
		string rr;
		case (ch)
			"H": rows = '{"# #", "# #", "###", "# #", "# #"};
			"O": rows = '{"###", "# #", "# #", "# #", "###"};
			"L": rows = '{"#  ", "#  ", "#  ", "#  ", "###"};
			"D": rows = '{"## ", "# #", "# #", "# #", "## "};
			"C": rows = '{" ##", "#  ", "#  ", "#  ", " ##"};
			"K": rows = '{"# #", "# #", "## ", "# #", "# #"};
			"M": rows = '{"# #", "###", "###", "# #", "# #"};
			"P": rows = '{"## ", "# #", "## ", "#  ", "#  "};
			"W": rows = '{"# #", "# #", "###", "###", "# #"};
			"A": rows = '{" # ", "# #", "###", "# #", "# #"};
			"I": rows = '{"###", " # ", " # ", " # ", "###"};
			"T": rows = '{"###", " # ", " # ", " # ", " # "};
			"N": rows = '{"## ", "# #", "# #", "# #", "# #"};
			"U": rows = '{"# #", "# #", "# #", "# #", "###"};
			"S": rows = '{" ##", "#  ", " # ", "  #", "## "};
			"R": rows = '{"## ", "# #", "## ", "# #", "# #"};
			default: rows = '{"   ", "   ", "   ", "   ", "   "};
		endcase
		rr = rows[row];
		return rr[col] == "#";
	endfunction

	task automatic dump();
		int fd;
		string sfx = "", fn;
		if (deonly) sfx = "_de";
		if (pc) sfx = {sfx, "_pc"};
		fn = $sformatf("%s/ovl_%0dx%0d_%04b_ce%0d%s.ppm", out, wW, wH, 4'(wl), cediv, sfx);
		fd = $fopen(fn, "wb");
		$fwrite(fd, "P6\n%0d %0d\n255\n", ww, wh);
		for (int y = 0; y < wh; y++)
			for (int x = 0; x < ww; x++)
				$fwrite(fd, "%c%c%c", win[y][x][23:16], win[y][x][15:8], win[y][x][7:0]);
		$fclose(fd);
	endtask

	always @(posedge clk) if (ce) begin
		smp_t cur, old;
		int x, y;
		logic inwin, inpan;
		cur.rgb = {r, g, b};
		cur.syn = {hs, vs, hb, vb};
		cur.act = act;
		cur.en  = en;
		cur.chk = since >= 2 && !(fr inside {5, 6, 12, 15});
		cur.leds = leds;
		cur.f = 8'(fr);
		cur.x = 12'(hc); cur.y = 12'(vc); cur.w = 12'(W); cur.h = 12'(H);
		if (n >= LAT) begin
			old = ring[(n - LAT) % 16];
			if ({hso, vso, hbo, vbo} != old.syn) fail($sformatf("syncs at %0d,%0d", old.x, old.y));
			if (old.x == 0 && old.y == 0) begin
				if (wchk) begin
					panel_check();
					dump();
				end
				wsx = scx(int'(old.w));
				wsy = scy(int'(old.h));
				wW = int'(old.w); wH = int'(old.h);
				wx0 = wW - wsx * (pw + MX) - 8;
				wy0 = wH - wsy * (PH + MY) - 8;
				ww = wsx * pw + 16; wh = wsy * PH + 16;
				wl = int'(old.leds);
				wchk = old.chk && old.en;
			end
			if (old.act) begin
				x = int'(old.x);
				y = int'(old.y);
				inwin = x >= wx0 && x < wx0 + ww && y >= wy0 && y < wy0 + wh;
				inpan = x >= wx0 + 8 && x < wx0 + ww - 8 && y >= wy0 + 8 && y < wy0 + wh - 8;
				if (inwin) win[y - wy0][x - wx0] = {ro, go, bo};
				if ((!old.en && old.f != 8'd5) || (old.chk && !inpan)) begin
					chk_px++;
					if ({ro, go, bo} != old.rgb) fail($sformatf("pixel %0d,%0d: %06x want %06x en %0d", x, y, {ro, go, bo}, old.rgb, old.en));
				end
			end
		end
		ring[n % 16] = cur;
		n++;
	end

	initial begin
		if (!$value$plusargs("cediv=%d", cediv)) cediv = 1;
		deonly = $test$plusargs("deonly");
		pc = $test$plusargs("pc");
		pw = pc ? PWP : PW;
		nl = pc ? 3 : 4;
		if (!$value$plusargs("out=%s", out)) out = "out";
		wait (fr == 21);
		repeat (100) @(posedge clk);
		$display("cediv %0d deonly %0d pc %0d: %0d panels, %0d pixels compared, %0d errors", cediv, deonly, pc, frames_chk, chk_px, errs);
		if (errs == 0 && frames_chk == 10) $display("PASS");
		else $display("FAIL");
		$finish;
	end
endmodule
