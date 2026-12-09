// VT520 machine bench: unmodified ROM from reset, memories as arrays.
//   +rom=<hex> +nvr=<hex> +ms=<machine ms> +trace=<file>
//   +ppm=<prefix> [+every=<frames>]: <prefix>_<frame>.pgm (802 x 480, 0/170/255)
//   every n frames and <prefix>_end.pgm at the end (+vt525: also .ppm, RAMDAC colour); +txt=<file>: displayed rows as text
//   +key=<ms>,<set 2 hex>[,e0]: a PS/2 key (hps_io ps2_key) pressed at ms, released 100 ms later
//   +font=<f>: font RAM (pool 0000-FFFF) as hex at the end
//   +snap=<ms>[,<ms>...]: <ppm prefix>_<ms>.pgm and .txt at the first vblank after each ms
//   +comm=<ms>,<file>: the file's bytes on Comm1 RxD at 9600 8N1 from ms, one per 2 ms (run520 -cd ms -cg 2)
//   +comm2=<ms>,<file>, +comm3=<ms>,<file>: the same on Comm2 / Comm3 (core ports 1, 2); +commgap=<ms>: one byte per that many ms (0: back to back)
//   +commbit=<clk>, +commbit2=<clk>: bit time in clocks (9028 = 9600 baud)
//   +keys=<file>: key events, one per line "<ms> <set 2 hex> <1 make | 0 break> [e0]"
//   +ssu=<script> [+ssulog=<file>]: Comm1 is a scripted TD/SMP host (ssu_host.c): it reads
//   Comm1 TxD (8N1 at +commbit) and sends its answers on Comm1 RxD back to back.
//   Built with NETD=1 the same plusargs run vt-netd on Comm1 instead (netd_core.cpp):
//   +ssu = the peer script on its ptys, +ssulog = the exchange
//   +snd=<file>: tone generator output changes, "<clocks since reset> <value>"
//   +nvrout=<file>: the 24C16 array as hex at the end
//   +rstclr=<n> (SDRAM=1): machine reset (DRAM port kept running) in the clock
//   rom_sdram's controller starts the n-th DRAM write of the VT510 power-up
//   clear; the clear must then run again and finish ("rstclr: ..." lines)
// trace: one line per gate-array register access, "MC bank:pc W|R reg data"
// (MC = machine cycles since reset, reg = address - 7F00).
`timescale 1ps/1ps
`default_nettype none

module tb_vt520;
	logic clk = 1'b0;
	always #5769 clk = !clk;            // 86.67 MHz
	logic rst_n = 1'b0;
	wire  core_rst_n;

	logic [7:0] rom [524288];
	logic [7:0] dram [655360];
	logic       vt525 = 1'b0;
	initial vt525 = $test$plusargs("vt525");
	logic       vt510 = 1'b0;
	initial vt510 = $test$plusargs("vt510");

	logic        c_req, c_ack, d_req, d_we, d_ack, ce_cpu, dbg_fetch, dbg_hold;
	logic        dbg_reg, dbg_reg_wr, nvr_we, nvr_wrote;
	logic [18:0] c_addr, dbg_pc;
	logic [19:0] d_addr;
	logic [7:0]  c_data, d_wdata, d_rdata, dbg_reg_d, nvr_wdata, nvr_rdata;
	logic [6:0]  dbg_reg_a;
	logic [10:0] nvr_addr;
	logic [2:0]  com_txd, com_rxd;
	logic [2:0] rxl = 3'b111;
	always_ff @(posedge clk) rxl <= {g_feed[2].line, g_feed[1].line, g_feed[0].line};
	assign com_rxd = loop_ext ? com_txd : rxl;
	logic loop_ext = 1'b0;
	longint ms = 0;

	// TD/SMP host on Comm1 (ssu_host.c)
	import "DPI-C" function void ssu_open(input string script, input string log);
	import "DPI-C" function void ssu_rx(input int c, input longint us);
	import "DPI-C" function int ssu_tx(input longint us);
	import "DPI-C" function void ssu_dtr(input int on, input longint us);
	import "DPI-C" function void ssu_final();
	logic   ssu_en = 1'b0;
	longint cyc = 0;
	always_ff @(posedge clk) cyc <= cyc + 1;
	function automatic longint now_us();
		return cyc * 11538 / 1000000;   // 86.67 MHz
	endfunction
	logic ssu_poll;
	assign ssu_poll = cyc[7:0] == 8'd0;
	initial begin
		string sc, sl;
		if ($value$plusargs("ssu=%s", sc)) begin
			if (!$value$plusargs("ssulog=%s", sl)) sl = "";
			ssu_open(sc, sl);
			ssu_en = 1'b1;
		end
	end
	// Comm1 DTR (vt-netd watches it on its port)
	logic [2:0] com_dtr_n;
	logic       dtr_q = 1'b0;
	always_ff @(posedge clk) if (ssu_en && rst_n) begin
		dtr_q <= !com_dtr_n[0];
		if (dtr_q != !com_dtr_n[0]) ssu_dtr(int'(!com_dtr_n[0]), now_us());
	end
	// Comm1 TxD receiver (8N1, sampled mid-bit)
	// +commflow: Comm1 TxD decoded without +ssu, each byte to +hostlog=<file>
	// ("<us> TX <hex>"); the feeder holds after XOFF until XON.
	// +commfollow: the bench's Comm1 rate follows the channel's rate code
	// (DECSCS), taken at the start of each byte.
	bit     flow = 1'b0, follow = 1'b0, host_xoff = 1'b0;
	int     hlog = 0;
	initial begin
		string fn;
		flow = $test$plusargs("commflow");
		follow = $test$plusargs("commfollow");
		if ($value$plusargs("hostlog=%s", fn)) hlog = $fopen(fn, "w");
	end
	localparam int RATE [11] = '{300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 76800, 115200};
	function automatic int follow_bitc(input int d);
		logic [3:0] c;
		c = dut.g_comm[0].u_comm.baud[3:0];
		if (!follow) return d;
		return 86666667 / (c <= 4'd10 ? RATE[c] : 9600);
	endfunction
	logic [7:0] baud_q = 8'h05;
	always_ff @(posedge clk) if (flow) begin
		baud_q <= dut.g_comm[0].u_comm.baud;
		if (dut.g_comm[0].u_comm.baud != baud_q) begin
			$display("%0d us: comm1 rate code %02X", now_us(), dut.g_comm[0].u_comm.baud);
			if (hlog != 0) $fwrite(hlog, "%0d RATE %02X\n", now_us(), dut.g_comm[0].u_comm.baud);
		end
	end
	int ur_bitc = 9028, ur_bc = 9028, ur_ctr = 0, ur_n = 0;
	logic [7:0] ur_sh;
	logic ur_q = 1'b1;
	initial void'($value$plusargs("commbit=%d", ur_bitc));
	always_ff @(posedge clk) if ((ssu_en || flow) && rst_n) begin
		ur_q <= com_txd[0];
		if (ur_n == 0) begin
			if (ur_q && !com_txd[0]) begin
				ur_n <= 1; ur_bc <= follow_bitc(ur_bitc);
				ur_ctr <= follow_bitc(ur_bitc) + follow_bitc(ur_bitc) / 2;
			end
		end else if (ur_ctr != 0) ur_ctr <= ur_ctr - 1;
		else if (ur_n <= 8) begin
			ur_sh <= {com_txd[0], ur_sh[7:1]}; ur_n <= ur_n + 1; ur_ctr <= ur_bc - 1;
		end else begin
			if (ssu_en) begin
				if (com_txd[0]) ssu_rx(int'(ur_sh), now_us());
				else $display("ssu: framing error at %0d us", now_us());
			end else begin
				if (hlog != 0) $fwrite(hlog, "%0d TX %02X%s\n", now_us(), ur_sh, com_txd[0] ? "" : " FE");
				if (ur_sh == 8'h13) host_xoff <= 1'b1;
				if (ur_sh == 8'h11) host_xoff <= 1'b0;
			end
			ur_n <= 0;
		end
	end


	// Comm1 / Comm2 / Comm3 input: one byte per 2 machine ms (as run520 -cg 2), 9600 8N1;
	// +commgap=0 back to back.  Comm1 with +commflow: FFh n in the file waits
	// n ms (not sent), and every byte is logged ("<us> RX <hex>").
	longint comm_gap = 2;
	initial void'($value$plusargs("commgap=%d", comm_gap));
	// one clocked feeder per port (8N1, LSB first)
	for (genvar g = 0; g < 3; g++) begin : g_feed
		logic line = 1'b1, f_en = 1'b0, f_done = 1'b0;
		string arg, fn;
		int fd, cnt = 0, bitc = 9028, cur = 9028, ctr = 0, nb = 0;
		longint f_next = 0;
		logic [9:0] sh = '1;
		initial if (g == 0) void'($value$plusargs("commbit=%d", bitc));
		initial if ($value$plusargs(g == 0 ? "comm=%s" : g == 1 ? "comm2=%s" : "comm3=%s", arg)) begin
			void'($sscanf(arg, "%d,%s", f_next, fn));
			if (g == 0) void'($value$plusargs("commbit=%d", bitc));
			else if (g == 1) void'($value$plusargs("commbit2=%d", bitc));
			fd = $fopen(fn, "rb");
			if (fd == 0) $fatal(1, "+comm: %s", fn);
			f_en = 1'b1;
		end
		always_ff @(posedge clk) begin
			int c;
			if (g == 0 && ssu_en && nb == 0) begin
				if (ssu_poll) begin
					c = ssu_tx(now_us());
					if (c >= 0) begin
						line <= 1'b0; sh <= {2'b11, c[7:0]}; nb <= 10; ctr <= bitc - 1; cur <= bitc;
					end
				end
			end else if (f_en && !f_done && nb == 0 && ms >= f_next && !(g == 0 && flow && host_xoff)) begin
				c = $fgetc(fd);
				if (c < 0) begin
					f_done <= 1'b1;
					$display("comm%0d: %0d bytes sent by %0d ms", g + 1, cnt, ms);
				end else if (g == 0 && flow && c == 255) begin
					c = $fgetc(fd);
					f_next <= ms + longint'(c < 0 ? 0 : c);
				end else begin
					cur <= g == 0 ? follow_bitc(bitc) : bitc;
					line <= 1'b0; sh <= {2'b11, c[7:0]}; nb <= 10;
					ctr <= (g == 0 ? follow_bitc(bitc) : bitc) - 1;
					f_next <= ms + comm_gap; cnt <= cnt + 1;
					if (g == 0 && flow && hlog != 0) $fwrite(hlog, "%0d RX %02X\n", now_us(), c[7:0]);
				end
			end else if (nb != 0) begin
				if (ctr == 0) begin
					line <= sh[0]; sh <= {1'b1, sh[9:1]}; nb <= nb - 1; ctr <= cur - 1;
				end else ctr <= ctr - 1;
			end
		end
	end

	// network port geometry, one line per change
	logic [95:0]  geom;
	logic [2:0]   noscr;
	logic [383:0] sgeom;
	always @(geom, noscr, sgeom)
		if (rst_n) begin
			string l = "";
			for (int p = 0; p < 3; p++) begin
				l = {l, $sformatf(" comm%0d ", p + 1)};
				l = {l, noscr[p] ? "none" : $sformatf("%0dx%0d", geom[32*p +: 16], geom[32*p+16 +: 16])};
				for (int k = 0; k < 4; k++)
					if (sgeom[128*p + 32*k +: 32] != 32'd0)
						l = {l, $sformatf(" %c=%0dx%0d", 8'h41 + 8'(k), sgeom[128*p + 32*k +: 16], sgeom[128*p + 32*k + 16 +: 16])};
			end
			$display("%0d us: geometry%s", now_us(), l);
		end

	// +snd=<file>: tone output, one line per change: "<clk since reset> <signed value>"
	logic [15:0] snd, snd_q = 16'd0;
	longint      clks = 0;
	int          sf = 0;
	string       snd_fn;
	initial if ($value$plusargs("snd=%s", snd_fn)) sf = $fopen(snd_fn, "w");
	always_ff @(posedge clk) begin
		if (rst_n) clks <= clks + 1;
		snd_q <= snd;
		if (sf != 0 && snd != snd_q) $fwrite(sf, "%0d %0d\n", clks, $signed(snd));
	end

	vt520_core dut (
		.clk, .rst_n(core_rst_n), .vt525, .vt510,
		.c_req, .c_addr, .c_ack, .c_data,
		.d_req, .d_we, .d_addr, .d_wdata, .d_ack, .d_rdata,
		.com_txd(com_txd), .com_rxd(com_rxd), .com_rts_n(), .com_dtr_n(com_dtr_n), .com_cts_n(3'b000), .com_dsr_n(3'b000),
		.com_dcd_n(3'b000), .com_ri_n(3'b111), .com_fmt(),
		.key_stb, .key_code, .key_make, .kbd_leds(),
		.nvr_addr, .nvr_we, .nvr_wdata, .nvr_rdata, .nvr_wrote,
		.pool_a, .pool_we, .pool_d, .pool_b, .pool_qb,
		.ce_pix, .pix, .rgb, .hs(), .vs(), .hblank, .vblank, .geom, .noscr, .sgeom, .snd,
		.ce_cpu, .dbg_fetch, .dbg_pc, .dbg_hold,
		.dbg_reg, .dbg_reg_wr, .dbg_reg_a, .dbg_reg_d
	);

	logic [16:0] pool_a, pool_b;
	logic        pool_we, ce_pix, hblank, vblank;
	logic [7:0]  pool_d, pool_qb;
	logic [1:0]  pix;
	logic [17:0] rgb;
	bram_pool #(.WORDS(98304)) u_pool (
		.clk, .a_addr(pool_a), .a_we(pool_we), .a_d(pool_d), .a_q(), .b_addr(pool_b), .b_q(pool_qb)
	);

	// frame dump
	logic [7:0] fb [480][802];
	logic [17:0] cfb [480][802];
	int px_x = 0, px_y = 0, fno = 0, every = 0;
	logic vb_q = 1'b1, hb_q = 1'b1;
	string ppm;
	initial begin
		if (!$value$plusargs("ppm=%s", ppm)) ppm = "";
		void'($value$plusargs("every=%d", every));
	end
	task automatic write_pgm(input string f);
		int fd;
		fd = $fopen(f, "wb");
		$fwrite(fd, "P5\n802 480\n255\n");
		for (int y = 0; y < 480; y++)
			for (int x = 0; x < 802; x++) $fwrite(fd, "%c", fb[y][x]);
		$fclose(fd);
		if (vt525) begin
			fd = $fopen({f.substr(0, f.len() - 5), ".ppm"}, "wb");
			$fwrite(fd, "P6\n802 480\n255\n");
			for (int y = 0; y < 480; y++)
				for (int x = 0; x < 802; x++)
					$fwrite(fd, "%c%c%c", {cfb[y][x][17:12], cfb[y][x][17:16]}, {cfb[y][x][11:6], cfb[y][x][11:10]},
					        {cfb[y][x][5:0], cfb[y][x][5:4]});
			$fclose(fd);
		end
	endtask
	always_ff @(posedge clk) if (ce_pix) begin
		int x, y;
		// the frame's first dot (a VT510 text line 0) goes to 0, 0
		x = (!vblank && vb_q) ? 0 : px_x;
		y = (!vblank && vb_q) ? 0 : px_y;
		vb_q <= vblank; hb_q <= hblank;
		if (!hblank && !vblank) begin
			if (x < 802 && y < 480) begin
				fb[y][x] <= pix == 2'b10 ? 8'd255 : pix == 2'b01 ? 8'd170 : pix == 2'b11 ? 8'd85 : 8'd0;
				cfb[y][x] <= rgb;
			end
			px_x <= x + 1;
		end
		if (hblank && !hb_q && !vblank) begin px_x <= 0; px_y <= px_y + 1; end
		if (vblank && !vb_q) begin
			fno <= fno + 1;
			if (ppm != "" && every > 0 && (fno + 1) % every == 0) write_pgm($sformatf("%s_%04d.pgm", ppm, fno + 1));
		end
		if (!vblank && vb_q) begin px_x <= hblank ? 0 : 1; px_y <= 0; end
	end

	// displayed rows as text (cell codes 20-7E, soft glyphs '?', others '.')
	task automatic write_txt(input string f);
		int fd, r;
		logic [7:0] e, c;
		fd = $fopen(f, "w");
		for (int i = 0; i < 64; i++) begin
			e = dut.u_video.ltab[{dut.regs[7'h31][1], 1'b0, 6'(i)}];
			r = e >> 2;
			$fwrite(fd, "%02X|", e);
			for (int x = 0; x < (dut.regs[7'h32][3] ? 132 : 80); x++) begin
				c = dut.u_video.cmem[r * 136 + x][7:0];
				if (dut.u_video.cmem[r * 136 + x][16]) c = 8'h3F;
				$fwrite(fd, "%c", (c >= 8'h20 && c < 8'h7F) ? c : (c == 8'h00 ? 8'h20 : 8'h2E));
			end
			$fwrite(fd, "|\n");
		end
		$fclose(fd);
	endtask

	logic [10:0] ps2_key = 11'd0;
	logic        key_stb, key_make;
	logic [7:0]  key_code;
	ps2_set3 u_set3 (.clk, .rst_n, .ps2_key, .key_stb, .key_code, .key_make);
	int key_ms = -1, key_c = 0;
	string key_s;
	initial if ($value$plusargs("key=%s", key_s)) begin
		int e0, n;
		n = $sscanf(key_s, "%d,%h,e%d", key_ms, key_c, e0);
		e0 = n == 3;                    // ",e0" present
		ps2_key[8] = e0 != 0;
		$display("key %0d ms: set 2 %02X e0 %0d", key_ms, key_c, e0);
	end
	string keys_f;
	initial if ($value$plusargs("keys=%s", keys_f)) begin
		int fd, t, c, mk, e0, n;
		string line;
		fd = $fopen(keys_f, "r");
		if (fd == 0) $fatal(1, "+keys: %s", keys_f);
		while ($fgets(line, fd)) begin
			e0 = 0;
			n = $sscanf(line, "%d %h %d e%d", t, c, mk, e0);
			if (n < 3) continue;
			e0 = n == 4;                // "e0" present
			wait (ms >= t);
			ps2_key <= {!ps2_key[10], mk[0], e0 != 0, c[7:0]};
			repeat (1000) @(posedge clk);
		end
		$fclose(fd);
	end
	string snap_s;
	initial if ($value$plusargs("snap=%s", snap_s)) begin
		int t, n;
		while (snap_s.len() != 0) begin
			n = 0;
			while (n < snap_s.len() && snap_s[n] != ",") n++;
			t = snap_s.substr(0, n - 1).atoi();
			snap_s = n < snap_s.len() ? snap_s.substr(n + 1, snap_s.len() - 1) : "";
			wait (ms >= t);
			@(posedge vblank);
			write_pgm($sformatf("%s_%0d.pgm", ppm, t));
			write_txt($sformatf("%s_%0d.txt", ppm, t));
		end
	end
	task automatic ps2_ev(input logic make);
		ps2_key[7:0] <= 8'(key_c); ps2_key[9] <= make; ps2_key[10] <= !ps2_key[10];
	endtask

	// code: 3-clock hit latency, as the line cache
	logic [1:0] cw;
	always_ff @(posedge clk) begin
		c_ack <= 1'b0;
		if (c_req && !c_ack) begin
			cw <= cw + 2'd1;
			if (cw == 2'd2) begin c_ack <= 1'b1; c_data <= rom[c_addr]; cw <= 2'd0; end
		end else cw <= 2'd0;
	end
`ifdef SDRAM
	// DRAM through rom_sdram port 3 and the SDRAM model (96 MHz controller clock)
	logic clk_ram = 1'b0;
	initial begin #1733; forever #5208 clk_ram = ~clk_ram; end
	logic ram_rst_n = 1'b0;
	initial begin repeat (4) @(posedge clk_ram); ram_rst_n <= 1'b1; end
	// +rstclr: the reset starts combinationally in the controller's start
	// clock, so d_we is already low when the write's ack comes back
	int  rc_n = -1, rc_cnt = 0, rc_hold = 0, rc_clr = 0;
	initial void'($value$plusargs("rstclr=%d", rc_n));
	wire rc_wr  = u_mem.u_sd.start && u_mem.u_sd.gnt == 3'd3 && u_mem.u_sd.we[3];
	wire rc_now = rc_n >= 0 && rc_wr && dut.clr_on && rc_cnt == rc_n;
	assign core_rst_n = rst_n && !rc_now && rc_hold == 0;
	always_ff @(posedge clk) begin
		if (rc_wr && dut.clr_on && rc_cnt <= rc_n) rc_cnt <= rc_cnt + 1;
		if (rc_now) begin
			rc_hold <= 4;
			$display("rstclr: reset at clear address %05X, %0d ms", dut.clr_a, ms);
		end else if (rc_hold != 0) rc_hold <= rc_hold - 1;
		if (rc_n >= 0 && core_rst_n && dut.clr_on == 1'b0 && rc_clr == 0 && rc_cnt > rc_n) begin
			rc_clr <= 1;
			$display("rstclr: clear done after the reset, %0d ms", ms);
		end
	end
	final if (rc_n >= 0) begin
		if (rc_clr != 0) $display("rstclr: PASS");
		else $display("rstclr: FAIL (clear stuck at %05X, rom_sdram busy %0d)", dut.clr_a, u_mem.dr_busy);
	end
	logic        sd_ready, sd_ras_n, sd_cas_n, sd_we_n, sd_cs_n, sd_dqml, sd_dqmh, sd_clk, sd_cke;
	logic [12:0] sd_a;
	logic [1:0]  sd_ba;
	logic [15:0] sd_dq_i;
	wire  [15:0] sd_dq;
	longint      sd_nrd, sd_nwr, sd_nref;
	rom_sdram u_mem (
		.clk, .rst_n, .ready(sd_ready), .clk_ram, .clk_ck(clk_ram), .rst_ram_n(ram_rst_n),
		.ld_we(1'b0), .ld_addr(25'd0), .ld_data(8'h00), .ld_wait(), .ld_done(1'b0),
		.kb_we(1'b0), .kb_addr(13'd0), .kb_data(8'h00), .kb_done(1'b0), .kb_sel(1'b0), .kr_busy(), .kr_we(), .kr_addr(), .kr_data(),
		.chk_busy(), .chk_valid(), .chk_code(), .chk_txd(),
		.l_model(3'd3), .l_req(1'b0), .l_addr(15'd0), .l_ack(), .l_rvalid(), .l_rdata(),
		.d_req(d_req && sd_ready), .d_we, .d_addr, .d_wdata, .d_ack, .d_rdata,
		.SDRAM_CLK(sd_clk), .SDRAM_CKE(sd_cke), .SDRAM_A(sd_a), .SDRAM_BA(sd_ba), .SDRAM_DQ(sd_dq),
		.SDRAM_DQML(sd_dqml), .SDRAM_DQMH(sd_dqmh), .SDRAM_nCS(sd_cs_n), .SDRAM_nRAS(sd_ras_n),
		.SDRAM_nCAS(sd_cas_n), .SDRAM_nWE(sd_we_n)
	);
	wire sd_dq_oe = u_mem.u_sd.u_ctrl.dq_oe;
	assign sd_dq = sd_dq_oe ? 16'hzzzz : sd_dq_i;
	sdram_model u_sdr (
		.clk(clk_ram), .period(10416), .cs_n(sd_cs_n), .a(sd_a), .ba(sd_ba), .ras_n(sd_ras_n), .cas_n(sd_cas_n),
		.we_n(sd_we_n), .dqm({sd_dqmh, sd_dqml}), .dq_o(u_mem.u_sd.u_ctrl.dq_out), .dq_oe(sd_dq_oe), .dq_i(sd_dq_i),
		.n_read(sd_nrd), .n_write(sd_nwr), .n_ref(sd_nref)
	);
	// keep the array copy for +dram dumps
	always_ff @(posedge clk) if (d_req && d_we && d_ack) dram[d_addr] <= d_wdata;
`else
	assign core_rst_n = rst_n;
	logic [2:0] dw;
	always_ff @(posedge clk) begin
		d_ack <= 1'b0;
		if (d_req && !d_ack) begin
			dw <= dw + 3'd1;
			if (dw == 3'd4) begin
				d_ack <= 1'b1; dw <= 3'd0;
				if (d_we) dram[d_addr] <= d_wdata;
				d_rdata <= dram[d_addr];
			end
		end else dw <= 3'd0;
	end
`endif

	// font copies: DRAM writes that reach a page 2-3 byte or a page 6-7 block
	// after its copy was due but before it was copied
	longint fc_n = 0, fc_late = 0, sf_late = 0;
	logic   fc_on_q = 1'b0;
	always_ff @(posedge clk) begin
		fc_on_q <= dut.u_video.fc_on;
		if (dut.u_video.fc_on && !fc_on_q) fc_n <= fc_n + 1;
		if (dut.u_video.snp_we && dut.u_video.fc_on && dut.u_video.snp_a[18:16] == 3'b001
		    && dut.u_video.snp_a[15:0] >= dut.u_video.fc_a) begin
			if (fc_late < 5) $display("fontcopy: page %0d %04X written at %0d ms, copy at %04X",
				dut.u_video.snp_a[18:15], dut.u_video.snp_a[14:0], ms, dut.u_video.fc_a);
			fc_late <= fc_late + 1;
		end
		if (dut.u_video.snp_we && dut.u_video.snp_a[18:16] == 3'b011
		    && (dut.u_video.sf_pend[dut.u_video.snp_a[15:8]] ||
		        (dut.u_video.sf_on && dut.u_video.sf_blk == dut.u_video.snp_a[15:8]
		         && dut.u_video.snp_a[7:0] >= dut.u_video.sf_off))) begin
			if (sf_late < 5) $display("fontcopy: soft block %02X written at %0d ms before its copy",
				dut.u_video.snp_a[15:8], ms);
			sf_late <= sf_late + 1;
		end
	end
	final $display("fontcopy: %0d page 2-3 copies, %0d writes ahead of the copy, %0d soft-font writes ahead",
		fc_n, fc_late, sf_late);

	// machine cycles
	longint mc = 0;
	int ph = 0;
	always_ff @(posedge clk) if (rst_n && ce_cpu && !dbg_hold) begin
		if (ph == 11) begin ph <= 0; mc <= mc + 1; end else ph <= ph + 1;
	end

	int tf;
	always_ff @(posedge clk) if (dbg_reg && tf != 0)
		$fwrite(tf, "%0d %0d:%04X %s %02X %02X\n", mc, dbg_pc[18:16], dbg_pc[15:0],
		        dbg_reg_wr ? "W" : "R", {1'b1, dbg_reg_a}, dbg_reg_d);

	// +pcfrom=<MC> +pcto=<MC>: every opcode fetch in between
	longint pc_from = -1, pc_to = -1;
	initial begin
		void'($value$plusargs("pcfrom=%d", pc_from));
		void'($value$plusargs("pcto=%d", pc_to));
	end
	always_ff @(posedge clk) if (dbg_fetch && mc >= pc_from && mc <= pc_to)
		$display("PC %0d %0d:%04X A=%02X", mc, dbg_pc[18:16], dbg_pc[15:0], dut.u_cpu.acc);

	// +i2clog: NVR bytes the 24C16 sends
	bit i2clog;
	initial i2clog = $test$plusargs("i2clog");
	always_ff @(posedge clk) if (i2clog && dut.u_nvr.st == 3'd4 && dut.u_nvr.fall && dut.u_nvr.ack_ph
	                            && !(dut.u_nvr.cnt == 4'd8 && !dut.u_nvr.mack))
		$display("I2C %03X %02X MC %0d", dut.u_nvr.cur, dut.u_nvr.q, mc);

	// +iwatch=<hex>[,<hex>...]: IRAM writes to those addresses
	bit iwm [256];
	initial begin
		string s;
		int v, n;
		if ($value$plusargs("iwatch=%s", s)) begin
			v = 0; n = 0;
			for (int i = 0; i <= s.len(); i++) begin
				byte c = i < s.len() ? s[i] : ",";
				if (c >= "0" && c <= "9") begin v = v * 16 + (c - "0"); n++; end
				else if (c >= "a" && c <= "f") begin v = v * 16 + (c - "a" + 10); n++; end
				else if (c >= "A" && c <= "F") begin v = v * 16 + (c - "A" + 10); n++; end
				else begin if (n > 0) iwm[v & 255] = 1'b1; v = 0; n = 0; end
			end
		end
	end
	always_ff @(posedge clk) if (dut.u_cpu.iram_we && iwm[dut.u_cpu.iram_waddr])
		$display("IRAM %02X <= %02X at MC %0d pc %0d:%04X", dut.u_cpu.iram_waddr, dut.u_cpu.iram_wdata, mc,
		         dbg_pc[18:16], dbg_pc[15:0]);

	logic [7:0] nvr_img [2048];
	string fn;
	longint ms_end;
	initial begin
		for (int i = 0; i < 655360; i++) dram[i] = 8'h00;
		for (int i = 0; i < 2048; i++) nvr_img[i] = 8'hFF;
		if (!$value$plusargs("rom=%s", fn)) $fatal(1, "+rom=");
		$readmemh(fn, rom);
		if ($value$plusargs("nvr=%s", fn)) $readmemh(fn, nvr_img);
		if (!$value$plusargs("ms=%d", ms_end)) ms_end = 2000;
		tf = 0;
		if ($value$plusargs("trace=%s", fn)) tf = $fopen(fn, "w");
		nvr_we = 1'b0; nvr_addr = 11'd0; nvr_wdata = 8'h00;
		repeat (4) @(posedge clk);
		for (int i = 0; i < 2048; i++) begin
			nvr_addr <= i[10:0]; nvr_wdata <= nvr_img[i]; nvr_we <= 1'b1;
			@(posedge clk);
		end
		nvr_we <= 1'b0;
		repeat (300) @(posedge clk);
		rst_n <= 1'b1;
		for (ms = 1; ms <= ms_end; ms++) begin
			repeat (86667) @(posedge clk);
			if (ms == key_ms) ps2_ev(1'b1);
			if (ms == key_ms + 100) ps2_ev(1'b0);
			if (ms % 100 == 0) $display("ms %0d mc %0d pc %0d:%04X", ms, mc, dbg_pc[18:16], dbg_pc[15:0]);
			// +snapevery=<ms> +snapdir=<dir>: window end (snapfork.cpp)
			if (snap_ms > 0 && ms % snap_ms == 0 && ms < ms_end) begin
				if (tf != 0) $fflush(tf);
				snap_fork(snapd, longint'(ms));
			end
		end
		if (tf != 0) $fclose(tf);
		if (sf != 0) $fclose(sf);
		if (ppm != "") write_pgm({ppm, "_end.pgm"});
		if ($value$plusargs("txt=%s", fn)) write_txt(fn);
		// +dram=<f>: DRAM pages 0-11; +sfram=<f>: soft-font RAM; +cmem=<f>: cell plane (hex)
		if ($value$plusargs("dram=%s", fn)) $writememh(fn, dram, 0, 12 * 32768 - 1);
		if ($value$plusargs("sfram=%s", fn)) $writememh(fn, dut.u_video.sfram);
		if ($value$plusargs("font=%s", fn)) $writememh(fn, u_pool.mem, 0, 65535);
		if ($value$plusargs("cmem=%s", fn)) $writememh(fn, dut.u_video.cmem);
		if ($value$plusargs("nvrout=%s", fn)) $writememh(fn, dut.u_nvr.mem);
		if (ssu_en) ssu_final();
		snap_end();
		$finish;
	end
	import "DPI-C" function void snap_fork(input string dir, input longint at_ms);
	import "DPI-C" function void snap_end();
	int snap_ms = 0;
	string snapd = ".";
	initial begin
		void'($value$plusargs("snapevery=%d", snap_ms));
		void'($value$plusargs("snapdir=%s", snapd));
	end
endmodule
