// CRT stage bench: a picture on a synthetic raster through crt_fx and
// through the palette the core had before it (plus dim, pix 3).  With +cmp the crt_fx
// stream {de, hs, vs, rgb} per pixel must equal the old one delayed by one
// constant (found by search); +ppm writes the last crt_fx frame.
// +halochk draws its own picture (a flat lit block and a lone lit pixel on
// black) and checks the halo glow: the block keeps its exact value, the
// lone pixel too, and its dark neighbours light up within the kernel only.
//   +img=<hex> +w= +h= +htot= +vtot= +mode=0 mono pix / 1 colour / 2 VT330
//   +phos= +glow= +halo= +wide= +frames= +cmp +halochk +ppm=<file>
//   +noise= +gnoise= +glass= +band=; +s1: compare against the stage-1
//   chain (lum, glow, tint) with the same glow instead of the old palette
//   +s2: compare against the stage-2 chain (lum, glow, noise, tint,
//   glass, delay, dither; 5 pixels after lum for persistence) with the same
//   settings; +s3: the same; the delay before the dither is the warp's and
//   mask's (12 lines + 29 pixels) or +rdx=; +tonly: compare de/hs/vs only
//   +curve= +efade= +wobble= +breath= +ripple= (edge ripple, in the warp);
//   +flash=<frame>: a lit block from then on; +rspk=<line>: a ripple spike
//   forced at the end of that output line in every frame from frame 1
// rgb is compared on de pixels only (outside de the warp gives 0).
//   +persist= +invert=; DDR3 model with random BUSY, read latency +ddrlat=
//   (plus up to 20) and random gaps between read beats.  With persistence
//   off it must see no access.  +pchk: every output pixel of the
//   persistence stage against a model of the levels (needs every line on
//   time after the first frame); +move: a block moving 16 pixels per frame
//   and one blinking, on black; +ty0= +ty1=: rows ty0..ty1 of the
//   picture appear +tstep= (10) pixels per frame behind a cursor block and
//   clear every +tper= (40) frames; +ppmall=<prefix>: every frame from frame 2
//   +burn= (0-3) +burnimg=<raw or 512-byte-header PGM, w x h, lines padded
//   to 8 bytes>: mounted on the S slot model at frame 1 (+bmount= frame),
//   streamed through crt_burnld; +bunmount=<frame> ejects it; +bremount
//   mounts it again during the third sector.  +bchk: the
//   stored nibbles against the file, and every output pixel of the
//   persistence stage (persistence off) against lum x (1 - k b / 15)
`timescale 1ns/1ps
module tb_crt;
	int brx = 0, bry = 0;                // border: text inside the active area
	int w = 800, h = 417, htot = 1160, vtot = 450, mode = 0, phos = 0, glow = 0, halo = 0, wide = 0, frames = 3;
	int noise = 0, gnoise = 0, glass = 0, band = 0, ripple = 0;
	int persist = 0, invert = 0, ddrlat = 20, ty0 = -1, ty1 = -1, tstep = 10, tper = 40;
	int curve = 0, efade = 0, wobble = 0, breath = 0, flash = -1, rdl = -1, hdr = 0;
	int burn = 0, bmount = 1, bunmount = -1;
	bit bchk, bremount;
	string bimg_fn = "";
	byte unsigned bfile [$];
	bit cmp, hchk, s1, s2, s3, tonly, pchk, move;
	string img_fn, ppm_fn, ppmall;
	logic [23:0] img [1200 * 500];
	// +halochk picture: block, lone pixel
	localparam int BX0 = 100, BX1 = 299, BY0 = 100, BY1 = 199, DX = 500, DY = 200;
	localparam logic [23:0] BLK = 24'hC08040;

	logic clk = 1'b0;
	always #5 clk = ~clk;

	// pixel enable every 2nd or 3rd clock, irregular like the VT320's NCO
	logic [15:0] lf = 16'hACE1;
	logic [1:0]  gap = 2'd0;
	logic        ce = 1'b0;
	always_ff @(posedge clk) begin
		lf <= {lf[14:0], lf[15] ^ lf[13] ^ lf[12] ^ lf[10]};
		if (gap == 2'd0) begin ce <= 1'b1; gap <= lf[0] ? 2'd2 : 2'd1; end
		else begin ce <= 1'b0; gap <= gap - 2'd1; end
	end

	// raster; blanking carries junk pixels
	int x = 0, y = 0, frame = 0;
	logic [1:0]  pix;
	logic [23:0] rgb;
	logic        hs, vs, de, txt;
	always_comb begin
		de = x < w && y < h;
		txt = de && x >= brx && x < w - brx && y >= bry && y < h - bry;
		hs = x >= w + 16 && x < w + 112;
		vs = y >= h + 3 && y < h + 6;
		pix = de ? img[y * w + x][1:0] : lf[3:2];
		rgb = de ? img[y * w + x] : {lf, lf[7:0]};
		if (de && !txt) begin pix = 2'd0; rgb = 24'd0; end
		if (de && move) begin
			pix = (y >= 100 && y < 116 && x >= 16 * frame && x < 16 * frame + 16) ? 2'd2 :
			      (y >= 200 && y < 216 && x >= 300 && x < 316 && !frame[0]) ? 2'd1 : 2'd0;
			rgb = {22'd0, pix};
		end
		if (de && y >= ty0 && y <= ty1 && x >= tstep * (frame % tper)) begin
			pix = (x < tstep * (frame % tper) + tstep) ? 2'd1 : 2'd0;
			rgb = {22'd0, pix};
		end
	end
	always_ff @(posedge clk) if (ce) begin
		if (x == htot - 1) begin
			x <= 0;
			if (y == vtot - 1) begin y <= 0; frame <= frame + 1; end
			else y <= y + 1;
		end else x <= x + 1;
	end

	wire m330 = mode == 2, colour = mode == 1;
	wire [1:0] ph = 2'(phos);

	// ---- the palette stage as it was
	reg [23:0] r_rgb;
	always @(posedge clk) if (ce) begin
		if (m330) case ({ph, rgb[23:22]})
			4'b00_01: r_rgb <= 24'h553C04;
			4'b00_10: r_rgb <= 24'hAA7707;
			4'b00_11: r_rgb <= 24'hFFB30B;
			4'b01_01: r_rgb <= 24'h00553A;
			4'b01_10: r_rgb <= 24'h01AA75;
			4'b01_11: r_rgb <= 24'h01FFAF;
			4'b10_01: r_rgb <= 24'h555555;
			4'b10_10: r_rgb <= 24'hAAAAAA;
			4'b10_11: r_rgb <= 24'hFFFFFF;
			4'b11_01: r_rgb <= 24'h444C55;
			4'b11_10: r_rgb <= 24'h8798AA;
			4'b11_11: r_rgb <= 24'hCBE4FF;
			default: r_rgb <= 24'h000000;
		endcase
		else if (colour) r_rgb <= rgb;
		else case ({ph, pix})
			4'b00_01: r_rgb <= 24'hAA7504;
			4'b00_10: r_rgb <= 24'hFFB30B;
			4'b00_11: r_rgb <= 24'h5A3F07;
			4'b01_01: r_rgb <= 24'h01AA73;
			4'b01_10: r_rgb <= 24'h01FFAF;
			4'b01_11: r_rgb <= 24'h055A3E;
			4'b10_01: r_rgb <= 24'hA8A8A8;
			4'b10_10: r_rgb <= 24'hFFFFFF;
			4'b10_11: r_rgb <= 24'h595959;
			4'b11_01: r_rgb <= 24'h8697AA;
			4'b11_10: r_rgb <= 24'hCBE4FF;
			4'b11_11: r_rgb <= 24'h48505A;
			default: r_rgb <= 24'h0A0A0A;
		endcase
	end
	reg r_hs, r_vs, r_de;
	always @(posedge clk) if (ce) begin r_hs <= hs; r_vs <= vs; r_de <= de; end

	// ---- crt_fx
	logic [23:0] n_rgb;
	logic        n_hs, n_vs, n_de;
	crt_fx dut (
		.clk, .ce, .colour, .grey(m330), .phos(ph), .glow(2'(glow)), .halo(halo != 0), .wide(wide != 0),
		.pix, .rgb, .hs, .vs, .de, .txt, .noise(2'(noise)), .gnoise(2'(gnoise)), .glass(2'(glass)), .band(band != 0), .ripple(2'(ripple)),
		.rst_n(rst_n), .persist(2'(persist)), .invert(invert != 0),
		.burn(2'(burn)), .bl_start, .bl_clr, .sec_req, .sec_done, .sb_ra, .sb_q,
		.ddr_busy, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be,
		.curve(2'(curve)), .efade(2'(efade)), .wobble(2'(wobble)), .breath(2'(breath)), .hdr(hdr != 0),
		.rgb_o(n_rgb), .hs_o(n_hs), .vs_o(n_vs), .de_o(n_de)
	);

	// ---- burn image: S slot model and loader
	logic        bl_start, bl_clr, sec_req, sec_done;
	logic [5:0]  sb_ra;
	logic [31:0] sb_q, sd_lba;
	logic        img_mounted = 1'b0, sd_rd, sd_ack = 1'b0, sd_buff_wr = 1'b0;
	logic [63:0] img_size = 64'd0;
	logic [13:0] sd_buff_addr = 14'd0;
	logic [7:0]  sd_buff_dout = 8'd0;
	int          n_sect = 0;
	crt_burnld u_bl (
		.clk, .rst_n, .img_mounted, .img_size, .sd_rd, .sd_lba, .sd_ack, .sd_buff_addr, .sd_buff_dout, .sd_buff_wr,
		.bl_start, .bl_clr, .sec_req, .sec_done, .sb_ra, .sb_q
	);
	initial forever begin
		int lba;
		@(posedge clk iff sd_rd);
		repeat ($urandom_range(5, 60)) @(posedge clk);
		lba = int'(sd_lba); sd_ack <= 1'b1; n_sect++;
		for (int i = 0; i < 512; i++) begin
			repeat ($urandom_range(1, 3)) @(posedge clk);
			sd_buff_addr <= 14'(i);
			sd_buff_dout <= (lba * 512 + i < bfile.size()) ? bfile[lba * 512 + i] : 8'hEE;
			sd_buff_wr <= 1'b1;
			@(posedge clk) sd_buff_wr <= 1'b0;
		end
		repeat (3) @(posedge clk);
		sd_ack <= 1'b0;
	end
	initial begin
		if ($value$plusargs("burnimg=%s", bimg_fn)) begin
			int f = $fopen(bimg_fn, "rb"), c;
			if (f == 0) $fatal(1, "+burnimg: cannot open %s", bimg_fn);
			while ((c = $fgetc(f)) >= 0) bfile.push_back(8'(c));
			$fclose(f);
			wait (frame == bmount);
			@(posedge clk) begin img_size <= 64'(bfile.size()); img_mounted <= 1'b1; end
			@(posedge clk) img_mounted <= 1'b0;
			if (bremount) begin
				wait (sd_ack && n_sect == 3);
				repeat (200) @(posedge clk);
				@(posedge clk) img_mounted <= 1'b1;
				@(posedge clk) img_mounted <= 1'b0;
			end
		end
		if (bunmount >= 0) begin
			wait (frame == bunmount);
			@(posedge clk iff vs) begin img_size <= 64'd0; img_mounted <= 1'b1; end
			@(posedge clk) img_mounted <= 1'b0;
		end
	end
	// burn nibble of pixel (x, y) in the file
	function automatic int bnib(input int xx, input int yy);
		int off = (bfile.size() >= 2 && bfile[0] == 8'h50 && bfile[1] == 8'h35) ? 512 : 0;
		int i = off + yy * ((w - 2 * brx + 7) / 8 * 8) + xx;
		return (bimg_fn != "" && i < bfile.size()) ? int'(bfile[i]) >> 4 : 0;
	endfunction

	// ---- DDR3 model: random BUSY, one read in flight, write bursts
	logic        rst_n = 1'b0;
	initial begin repeat (4) @(posedge clk); rst_n = 1'b1; end
	logic        ddr_busy = 1'b1, ddr_dout_ready = 1'b0, ddr_rd, ddr_we;
	logic [63:0] ddr_dout = 64'd0, ddr_din;
	logic [28:0] ddr_addr, m_wa;
	logic [7:0]  ddr_burstcnt, ddr_be;
	logic [63:0] dmem [int];
	int          m_wn = 0, m_rn = 0, m_ra = 0, m_rat = 0, n_acc = 0, n_late = 0;
	function automatic int m_idx(input logic [28:0] a);
		if (a < 29'h060C_0000 || a >= 29'h060C_0000 + 29'(1024 * 256)) $fatal(1, "FAIL: DDR access outside the persistence area: %h", a);
		return int'(a);
	endfunction
	always @(posedge clk) begin
		ddr_dout_ready <= 1'b0;
		if (ddr_rd && ddr_we) $fatal(1, "FAIL: DDR read and write together");
		if (ddr_we && !ddr_busy) begin
			if (m_wn == 0) begin
				if (ddr_burstcnt == 8'd0) $fatal(1, "FAIL: DDR burst count 0");
				m_wn = int'(ddr_burstcnt); m_wa = ddr_addr; n_acc++;
			end
			if (ddr_be != 8'hFF) $fatal(1, "FAIL: byte enables %h", ddr_be);
			dmem[m_idx(m_wa)] = ddr_din;
			m_wa = m_wa + 29'd1; m_wn = m_wn - 1;
		end
		if (ddr_rd && !ddr_busy) begin
			if (m_wn != 0 || m_rn != 0) $fatal(1, "FAIL: DDR read inside a burst");
			if (ddr_burstcnt == 8'd0) $fatal(1, "FAIL: DDR burst count 0");
			m_ra <= m_idx(ddr_addr); m_rn <= int'(ddr_burstcnt); n_acc++;
			m_rat <= ddrlat + int'($urandom_range(0, 20));
		end else if (m_rn != 0) begin
			if (m_rat != 0) m_rat <= m_rat - 1;
			else if ($urandom_range(0, 3) != 0) begin
				ddr_dout_ready <= 1'b1;
				ddr_dout <= dmem.exists(m_ra) ? dmem[m_ra] : {$urandom, $urandom};
				m_ra <= m_ra + 1; m_rn <= m_rn - 1;
			end
		end
		ddr_busy <= $urandom_range(0, 3) == 0;
	end

	// ---- persistence model, checked on every pixel of the stage's output
	function automatic logic [7:0] pbright(input int l);
		int t [16] = '{0, 4, 10, 18, 28, 40, 55, 72, 92, 114, 140, 170, 188, 208, 230, 255};
		return 8'(t[l]);
	endfunction
	logic [3:0] lvl [1200 * 500];
	initial for (int i = 0; i < 1200 * 500; i++) lvl[i] = 4'd0;
	logic [7:0] pq [$];
	int  px_ = 0, py_ = 0, qx = 0, qy = 0, n_pchk = 0, n_glow = 0;
	logic pde_q = 1'b0, pvs_q = 1'b0, qde_q = 1'b0, qvs_q = 1'b0;
	always_ff @(posedge clk) if (ce && pchk) begin
		// stage input
		pde_q <= dut.l_de; pvs_q <= dut.l_vs;
		if (dut.l_de) begin pq.push_back(dut.l_val[23:16]); px_ <= px_ + 1; end
		if (!dut.l_de && pde_q) begin px_ <= 0; py_ <= py_ + 1; end
		if (dut.l_vs && !pvs_q) py_ <= 0;
		// stage output
		qde_q <= dut.p_de; qvs_q <= dut.p_vs;
		if (dut.p_de) begin
			logic [7:0] l, e, b;
			int old, dec, tg, i;
			l = pq.pop_front();
			i = qy * w + qx;
			if (dut.u_persist.en_f && !dut.u_persist.clean && !dut.u_persist.lok)
				$fatal(1, "FAIL: line %0d late (frame %0d)", qy, frame);
			old = dut.u_persist.lok ? int'(lvl[i]) : 0;
			dec = old > int'(dut.u_persist.step) ? old - int'(dut.u_persist.step) : 0;
			tg = 0;
			for (int k = 1; k < 16; k++) if (l >= pbright(k)) tg = k;
			b = pbright(dec);
			e = b > l ? b : l;
			if (dut.p_val[23:16] !== e) $fatal(1, "FAIL: persistence (%0d,%0d) frame %0d: %0d, want %0d (in %0d, old %0d)", qx, qy, frame, dut.p_val[23:16], e, l, old);
			if (dut.u_persist.wok) lvl[i] <= 4'(dec > tg ? dec : tg);
			n_pchk++;
			if (e != l) n_glow++;
			qx <= qx + 1;
		end
		if (!dut.p_de && qde_q) begin qx <= 0; qy <= qy + 1; end
		if (dut.p_vs && !qvs_q) qy <= 0;
	end
	// invert: 255 - luminance (mono, VT330) or 255 - each channel (colour) in the active area
	logic [1:0]  i_pix;
	logic [23:0] i_rgb;
	logic        i_de;
	int          n_inv = 0;
	always_ff @(posedge clk) if (ce) begin
		logic [23:0] e;
		i_pix <= pix; i_rgb <= rgb; i_de <= de;
		e = colour ? ~i_rgb : {~(m330 ? {4{i_rgb[23:22]}} : i_pix == 2'd1 ? 8'd170 : i_pix == 2'd2 ? 8'd255 : i_pix == 2'd3 ? 8'd85 : 8'd0), 16'd0};
		if (invert != 0 && frame > 0) begin
			if (i_de && dut.l_val !== e) $fatal(1, "FAIL: invert %h, want %h", dut.l_val, e);
			if (i_de) n_inv <= n_inv + 1;
		end
	end
	final if (invert != 0) $display("PASS invert mode %0d: %0d pixels", mode, n_inv);
	// a pixel write to a write-buffer bank that its write-back has not read yet
	always_ff @(posedge clk) if (dut.u_persist.wb_we && (dut.u_persist.wb_p[dut.u_persist.wb_wa[8]] ||
	    (dut.u_persist.st inside {3'd1, 3'd2, 3'd3, 3'd4} && !dut.u_persist.ldj && dut.u_persist.jb == dut.u_persist.wb_wa[8])))
		$fatal(1, "FAIL: write buffer bank %0d overwritten before its write-back, frame %0d", dut.u_persist.wb_wa[8], frame);
	// burn: every pixel of the persistence stage (persistence off)
	logic [7:0] bq [$];
	int  bx = 0, by = 0, cx = 0, cy = 0, n_bchk = 0, n_bdark = 0, n_bon = 0;
	logic bde_q = 1'b0, bvs_q = 1'b0, cde_q = 1'b0, cvs_q = 1'b0;
	always_ff @(posedge clk) if (ce && bchk && persist == 0) begin
		bde_q <= dut.l_de; bvs_q <= dut.l_vs;
		if (dut.l_de) begin bq.push_back(dut.l_val[23:16]); bx <= bx + 1; end
		if (!dut.l_de && bde_q) begin bx <= 0; by <= by + 1; end
		if (dut.l_vs && !bvs_q) by <= 0;
		cde_q <= dut.p_de; cvs_q <= dut.p_vs;
		if (dut.p_de) begin
			int l, b, k, e;
			l = int'(bq.pop_front());
			b = (dut.u_persist.dok && dut.u_persist.bvalid && burn != 0 && cx >= brx && cx < w - brx && cy >= bry && cy < h - bry) ? bnib(cx - brx, cy - bry) : 0;
			k = burn == 1 ? 27 : burn == 2 ? 55 : burn == 3 ? 96 : 0;
			e = (l * (256 - ((b * k) >> 4))) >> 8;
			if (int'(dut.p_val[23:16]) != e) $fatal(1, "FAIL: burn (%0d,%0d) frame %0d: %0d, want %0d (lum %0d, burn %0d)", cx, cy, frame, dut.p_val[23:16], e, l, b);
			if (int'(dut.p_burn) != b) $fatal(1, "FAIL: burn_o (%0d,%0d) %0d, want %0d", cx, cy, dut.p_burn, b);
			n_bchk++;
			if (e != l) n_bdark++;
			if (dut.u_persist.bvalid) n_bon++;
			cx <= cx + 1;
		end
		if (!dut.p_de && cde_q) begin cx <= 0; cy <= cy + 1; end
		if (dut.p_vs && !cvs_q) cy <= 0;
	end
	// lines whose fetch was late
	always_ff @(posedge clk) if (dut.u_persist.ls && dut.u_persist.en_f && !dut.u_persist.yc[10] && !dut.u_persist.hit) n_late <= n_late + 1;

	// ---- the stage-1 chain
	logic [23:0] s_lv, s_gv, s_rgb;
	logic        s_lh, s_lvs, s_lde, s_gh, s_gvs, s_gde, s_hs, s_vs, s_de;
	crt_lum s_lum (
		.clk, .ce, .colour, .grey(m330), .invert(1'b0), .pix, .rgb, .hs, .vs, .de, .txt(de), .txt_o(),
		.val(s_lv), .hs_o(s_lh), .vs_o(s_lvs), .de_o(s_lde)
	);
	crt_glow s_glow (
		.clk, .ce, .glow(2'(glow)), .halo(halo != 0), .wide(wide != 0),
		.val(s_lv), .hs(s_lh), .vs(s_lvs), .de(s_lde),
		.hdr(1'b0), .ga(3'd0), .gb(3'd7),
		.val_o(s_gv), .hs_o(s_gh), .vs_o(s_gvs), .de_o(s_gde), .add_o()
	);
	crt_tint s_tint (
		.clk, .ce, .colour, .grey(m330), .phos(ph),
		.val(s_gv), .hs(s_gh), .vs(s_gvs), .de(s_gde),
		.rgb(s_rgb), .hs_o(s_hs), .vs_o(s_vs), .de_o(s_de)
	);

	// ---- the stage-2 chain
	logic [23:0] u_lv, u_gv, u_ga, u_nv, u_tv, u_rgb;
	logic        u_lh, u_lvs, u_lde, u_gh, u_gvs, u_gde, u_nh, u_nvs, u_nde, u_th, u_tvs, u_tde, u_hs, u_vs, u_de;
	crt_lum u2_lum (
		.clk, .ce, .colour, .grey(m330), .invert(1'b0), .pix, .rgb, .hs, .vs, .de, .txt(de), .txt_o(),
		.val(u_lv), .hs_o(u_lh), .vs_o(u_lvs), .de_o(u_lde)
	);
	// persistence off: 5 pixels, so the noise LFSR sees the picture when crt_fx's does
	logic [26:0] u_pl [5];
	always_ff @(posedge clk) if (ce) begin
		u_pl[0] <= {u_lde, u_lh, u_lvs, u_lv};
		for (int i = 1; i < 5; i++) u_pl[i] <= u_pl[i - 1];
	end
	crt_glow u2_glow (
		.clk, .ce, .glow(2'(glow)), .halo(halo != 0), .wide(wide != 0),
		.val(u_pl[4][23:0]), .hs(u_pl[4][25]), .vs(u_pl[4][24]), .de(u_pl[4][26]),
		.hdr(1'b0), .ga(3'd0), .gb(3'd7),
		.val_o(u_gv), .hs_o(u_gh), .vs_o(u_gvs), .de_o(u_gde), .add_o(u_ga)
	);
	crt_noise u2_noise (
		.clk, .ce, .noise(2'(noise)), .gnoise(2'(gnoise)),
		.val(u_gv), .add(u_ga), .hs(u_gh), .vs(u_gvs), .de(u_gde),
		.val_o(u_nv), .hs_o(u_nh), .vs_o(u_nvs), .de_o(u_nde)
	);
	crt_tint u2_tint (
		.clk, .ce, .colour, .grey(m330), .phos(ph),
		.val(u_nv), .hs(u_nh), .vs(u_nvs), .de(u_nde),
		.rgb(u_tv), .hs_o(u_th), .vs_o(u_tvs), .de_o(u_tde)
	);
	// the glass dither runs free on the pixel clock: give it the picture
	// the same number of pixels later as in crt_fx
	logic [29:0] u_sv;
	logic        u_sh, u_svs, u_sde;
	crt_glass u2_glass (
		.clk, .ce, .glass(2'(glass)), .band(band != 0), .burn(2'd0), .ghost(8'd0),
		.rgb(u_tv), .hs(u_th), .vs(u_tvs), .de(u_tde),
		.rgb_o(u_sv), .hs_o(u_sh), .vs_o(u_svs), .de_o(u_sde)
	);
	logic [32:0] u_dq [$];
	logic [32:0] u_gi = 33'd0, u_tmp;
	always @(posedge clk) if (ce) begin
		u_dq.push_back({u_sde, u_sh, u_svs, u_sv});
		if (u_dq.size() > rdl - 1) begin u_tmp = u_dq.pop_front(); u_gi <= u_tmp; end
	end
	crt_dither u2_dither (
		.clk, .ce, .en(glass != 0 || curve != 0 || efade != 0 || wobble != 0 || breath != 0 || ripple != 0),
		.rgb({u_gi[29:20], 2'd0, u_gi[19:10], 2'd0, u_gi[9:0], 2'd0}), .hs(u_gi[31]), .vs(u_gi[30]), .de(u_gi[32]),
		.rgb_o(u_rgb), .hs_o(u_hs), .vs_o(u_vs), .de_o(u_de)
	);

	// ---- forced edge-ripple spike
	int rspk = -1;
	always @(posedge clk) if (ce && rspk >= 0) begin
		if (frame >= 1 && int'(dut.u_warp.yo) == rspk) force dut.u_warp.spk_ev = 1'b1;
		else release dut.u_warp.spk_ev;
	end

	// ---- record both streams, one word per pixel
	logic [26:0] rs [$], ns [$];
	wire  [26:0] tmask = tonly ? 27'h7000000 : 27'h7FFFFFF;
	// HLG with everything else off: the old palette at 3/4 (mono knots
	// rounded, colour floored)
	function automatic logic [7:0] h34(input logic [7:0] v);
		h34 = hdr == 0 ? v : colour ? 8'((10'(v) * 10'd3) >> 2) : 8'((10'(v) * 10'd3 + 10'd2) >> 2);
	endfunction
	wire [23:0] r_hrgb = {h34(r_rgb[23:16]), h34(r_rgb[15:8]), h34(r_rgb[7:0])};
	always_ff @(posedge clk) if (ce) begin
		rs.push_back(tmask & (s2 ? {u_de, u_hs, u_vs, u_de ? u_rgb : 24'd0} : s1 ? {s_de, s_hs, s_vs, s_de ? s_rgb : 24'd0} : {r_de, r_hs, r_vs, r_de ? r_hrgb : 24'd0}));
		ns.push_back(tmask & {n_de, n_hs, n_vs, n_de ? n_rgb : 24'd0});
	end

	// ---- HLG flash (+fchk): a fresh pixel is the scaled luminance + 96,
	// saturated; no pixel is fresh in a frame whose picture did not change
	int n_fr = 0, n_frs = 0;
	bit fchk;
	always_ff @(posedge clk) if (ce && fchk && dut.p_de && dut.p_fresh) begin
		automatic logic [8:0] e = 9'(dut.p_val[23:16] - (dut.p_val[23:16] >> 2)) + 9'd96;
		if (dut.h_val[23:16] != (e[8] ? 8'hFF : e[7:0]))
			$fatal(1, "FAIL: flash %h from %h", dut.h_val[23:16], dut.p_val[23:16]);
		n_fr++;
		if (frame >= 3 && frame != flash && frame != flash + 1 && ty0 < 0 && !move) n_frs++;
	end

	// ---- last crt_fx frame
	logic [23:0] fb [1200 * 500];
	int ox = 0, oy = 0;
	logic n_de_q = 1'b0, n_vs_q = 1'b0;
	always_ff @(posedge clk) if (ce) begin
		n_de_q <= n_de; n_vs_q <= n_vs;
		if (n_de) begin
			if (ox < w && oy < h) fb[oy * w + ox] <= n_rgb;
			ox <= ox + 1;
		end
		if (!n_de && n_de_q) begin ox <= 0; oy <= oy + 1; end
		if (n_vs && !n_vs_q) oy <= 0;
	end

	task automatic wppm(input string fn);
		int f = $fopen(fn, "wb");
		$fwrite(f, "P6\n%0d %0d\n255\n", w, h);
		for (int i = 0; i < w * h; i++) $fwrite(f, "%c%c%c", fb[i][23:16], fb[i][15:8], fb[i][7:0]);
		$fclose(f);
	endtask

	initial begin
		void'($value$plusargs("w=%d", w));
		void'($value$plusargs("brx=%d", brx));
		void'($value$plusargs("bry=%d", bry));
		void'($value$plusargs("h=%d", h));
		void'($value$plusargs("htot=%d", htot));
		void'($value$plusargs("vtot=%d", vtot));
		void'($value$plusargs("mode=%d", mode));
		void'($value$plusargs("phos=%d", phos));
		void'($value$plusargs("glow=%d", glow));
		void'($value$plusargs("halo=%d", halo));
		void'($value$plusargs("wide=%d", wide));
		void'($value$plusargs("frames=%d", frames));
		void'($value$plusargs("noise=%d", noise));
		void'($value$plusargs("gnoise=%d", gnoise));
		void'($value$plusargs("glass=%d", glass));
		void'($value$plusargs("band=%d", band));
		void'($value$plusargs("ripple=%d", ripple));
		void'($value$plusargs("persist=%d", persist));
		void'($value$plusargs("invert=%d", invert));
		void'($value$plusargs("ddrlat=%d", ddrlat));
		void'($value$plusargs("ty0=%d", ty0));
		void'($value$plusargs("ty1=%d", ty1));
		void'($value$plusargs("tstep=%d", tstep));
		void'($value$plusargs("tper=%d", tper));
		pchk = $test$plusargs("pchk");
		bchk = $test$plusargs("bchk");
		bremount = $test$plusargs("bremount");
		void'($value$plusargs("burn=%d", burn));
		void'($value$plusargs("bmount=%d", bmount));
		void'($value$plusargs("bunmount=%d", bunmount));
		move = $test$plusargs("move");
		if (!$value$plusargs("ppmall=%s", ppmall)) ppmall = "";
		void'($value$plusargs("curve=%d", curve));
		void'($value$plusargs("efade=%d", efade));
		void'($value$plusargs("wobble=%d", wobble));
		void'($value$plusargs("breath=%d", breath));
		void'($value$plusargs("flash=%d", flash));
		void'($value$plusargs("hdr=%d", hdr));
		fchk = $test$plusargs("fchk");
		void'($value$plusargs("rspk=%d", rspk));
		if (!$value$plusargs("rdx=%d", rdl)) rdl = 12 * htot + 29;
		s3 = $test$plusargs("s3");
		s2 = $test$plusargs("s2") || s3;
		tonly = $test$plusargs("tonly");
		cmp = $test$plusargs("cmp");
		s1 = $test$plusargs("s1");
		hchk = $test$plusargs("halochk");
		if (move) for (int i = 0; i < w * h; i++) img[i] = 24'd0;
		else if (hchk) begin
			for (int i = 0; i < w * h; i++) img[i] = 24'd0;
			for (int yy = BY0; yy <= BY1; yy++)
				for (int xx = BX0; xx <= BX1; xx++) img[yy * w + xx] = mode == 1 ? BLK : 24'd2;
			img[DY * w + DX] = mode == 1 ? 24'hFFFFFF : 24'd2;
		end else if (!move) begin
			if (!$value$plusargs("img=%s", img_fn)) $fatal(1, "+img=");
			$readmemh(img_fn, img);
		end
		if (flash >= 0) begin
			wait (frame == flash);
			for (int yy = h / 4; yy < h / 2; yy++)
				for (int xx = w / 4; xx < 3 * w / 4; xx++) img[yy * w + xx] = mode == 1 ? 24'hFFFFFF : mode == 2 ? 24'hC00000 : 24'd2;
		end
		if (ppmall != "")
			for (int f = 2; f < frames; f++) begin
				wait (frame == f + 1);
				wppm($sformatf("%s%03d.ppm", ppmall, f));
			end
		wait (frame == frames);
		if (((persist == 0 && burn == 0 && bimg_fn == "") || (colour && bimg_fn == "")) && n_acc != 0) $fatal(1, "FAIL: %0d DDR accesses with persistence off", n_acc);
		if (bimg_fn != "") $display("burn: %0d sectors read, loaded %0d, DDR %0d bursts", n_sect, dut.u_persist.bvalid, n_acc);
		if (bchk) begin
			int bad = 0, nz = 0;
			if (bunmount < 0 && !dut.u_persist.bvalid) $fatal(1, "FAIL: burn image not loaded");
			if (bunmount < 0) for (int yy = 0; yy < h - 2 * bry; yy++) for (int xx = 0; xx < w - 2 * brx; xx++) begin
				logic [63:0] d;
				int a = 'h060C_0000 + (yy + 64) * 256 + (xx + 80) / 8;   // text at store pixel 80, line 64
				d = dmem.exists(a) ? dmem[a] : 64'd0;
				if (int'(d[(xx % 8) * 8 + 4 +: 4]) != bnib(xx, yy)) bad++;
				if (bnib(xx, yy) != 0) nz++;
				if (persist == 0 && d[(xx % 8) * 8 +: 4] != 4'd0) bad++;
			end
			if (bad != 0) $fatal(1, "FAIL: %0d stored burn nibbles differ from the file", bad);
			if (n_bdark == 0 && bunmount < 0 && persist == 0 && burn != 0) $fatal(1, "FAIL: no pixel darkened by burn");
			if (bunmount >= 0 && dut.u_persist.bvalid) $fatal(1, "FAIL: burn still valid after unmount");
			$display("PASS burn %0d mode %0d: %0d pixels checked (%0d with burn on, %0d darkened), %0d burnt pixels stored", burn, mode, n_bchk, n_bon, n_bdark, nz);
		end
		if (persist != 0) $display("DDR: %0d bursts, %0d late lines", n_acc, n_late);
		if (hdr != 0) $display("HLG limiter: last mean %0d, smoothed %0d, headroom gain 2^-%0d + 2^-%0d", dut.ml, dut.mf, dut.ga, dut.gb);
		if (fchk) begin
			if (n_fr == 0) $fatal(1, "FAIL: no fresh pixel");
			if (n_frs != 0) $fatal(1, "FAIL: %0d fresh pixels on a still picture", n_frs);
			$display("PASS hdr flash mode %0d: %0d fresh pixels, none on a still picture", mode, n_fr);
		end
		if (pchk) begin
			if (n_glow == 0) $fatal(1, "FAIL: no afterglow seen");
			$display("PASS persistence %0d mode %0d: %0d pixels match the model, %0d with afterglow, %0d late lines", persist, mode, n_pchk, n_glow, n_late);
		end
		if (move) begin
			string t = "";
			for (int xx = 16 * (frames - 1) - 160; xx < 16 * (frames - 1) + 16; xx += 8) t = {t, $sformatf(" %02h", fb[108 * w + xx][23:16])};
			$display("trail (row 108, red, every 8 px up to the block):%s", t);
		end
		if ($value$plusargs("ppm=%s", ppm_fn)) begin
			int f = $fopen(ppm_fn, "wb");
			$fwrite(f, "P6\n%0d %0d\n255\n", w, h);
			for (int i = 0; i < w * h; i++) $fwrite(f, "%c%c%c", fb[i][23:16], fb[i][15:8], fb[i][7:0]);
			$fclose(f);
		end
		if ($test$plusargs("edgechk")) begin
			int nz = 0, nin = 0;
			// corners outside the bowed tube are exactly black, glass and band
			// included; the middle of the picture is not
			for (int yy = 0; yy < 4; yy++) for (int xx = 0; xx < 4; xx++) begin
				if (fb[yy * w + xx] != 24'd0 || fb[yy * w + w - 1 - xx] != 24'd0 ||
				    fb[(h - 1 - yy) * w + xx] != 24'd0 || fb[(h - 1 - yy) * w + w - 1 - xx] != 24'd0) nz++;
			end
			for (int xx = w / 4; xx < 3 * w / 4; xx++) if (fb[(h / 2) * w + xx] != 24'd0) nin++;
			if (nz != 0 || nin == 0) $fatal(1, "FAIL: edge: %0d lit corner pixels, %0d lit in the middle row", nz, nin);
			$display("PASS edge curve %0d glass %0d band %0d: corners black, %0d lit in the middle row", curve, glass, band, nin);
		end
		if (hchk) begin
			// lit and dark values the tint gives with glow off
			logic [23:0] lit, blk, dark;
			lit  = colour ? 24'hFFFFFF : 24'hFFB30B;
			blk  = colour ? BLK : lit;
			dark = colour ? 24'h000000 : 24'h0A0A0A;
			for (int yy = BY0; yy <= BY1; yy++)
				for (int xx = BX0; xx <= BX1; xx++)
					if (fb[yy * w + xx] !== blk) $fatal(1, "FAIL: block (%0d,%0d) %h, want %h", xx, yy, fb[yy * w + xx], blk);
			if (fb[DY * w + DX] !== lit) $fatal(1, "FAIL: lone pixel %h, want %h", fb[DY * w + DX], lit);
			for (int dy = -2; dy <= 2; dy++)
				for (int dx = -4; dx <= 4; dx++) begin
					logic [23:0] v;
					bit in;
					v = fb[(DY + dy) * w + DX + dx];
					in = dy >= -1 && dy <= 1 && dx >= -2 && dx <= 2 && !(dx == 0 && dy == 0);
					if (in && v[23:16] <= dark[23:16]) $fatal(1, "FAIL: no halo at (%0d,%0d): %h", dx, dy, v);
					if (!in && !(dx == 0 && dy == 0) && v !== dark) $fatal(1, "FAIL: light outside the kernel at (%0d,%0d): %h", dx, dy, v);
				end
			$display("PASS halo mode %0d glow %0d: block and lone pixel exact, halo %h %h %h", mode, glow,
				fb[DY * w + DX + 1], fb[DY * w + DX + 2], fb[(DY + 1) * w + DX]);
		end
		if (cmp) begin
			int n = rs.size(), st = htot * vtot, found = -1, nde = 0;
			int stf = 1;
			void'($value$plusargs("stf=%d", stf));
			st = stf * htot * vtot;
			for (int d = 0; d <= 14 * htot && found < 0; d++) begin
				bit ok = 1'b1;
				for (int i = st; i + d < n && ok; i++) if (ns[i + d] !== rs[i]) ok = 1'b0;
				if (ok) found = d;
			end
			for (int i = st; i < n; i++) nde += rs[i][26];
			if (found < 0 && $value$plusargs("dbgd=%d", found)) begin
				int k = 0;
				for (int i = st; i + found < n && k < 40; i++) if (ns[i + found] !== rs[i]) begin
					$display("at %0d (line %0d px %0d): dut %h ref %h", i, (i / htot) % vtot, i % htot, ns[i + found], rs[i]);
					k++;
				end
				found = -1;
			end
			if (found < 0) $fatal(1, "FAIL: no constant delay makes the streams equal");
			$display("PASS %s%smode %0d phos %0d glow %0d ripple %0d curve %0d fade %0d wobble %0d breath %0d: %0d pixels (%0d active) equal, delay %0d = %0d lines + %0d", s3 ? "stage 3 " : s2 ? "stage 2 " : s1 ? "stage 1 " : "", tonly ? "timing " : "", mode, phos, glow, ripple, curve, efade, wobble, breath, n - st - found, nde, found, found / htot, found % htot);
		end
		$finish;
	end
endmodule
