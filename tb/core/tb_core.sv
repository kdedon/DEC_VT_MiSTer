// Whole VT420 bench: firmware through the load port, then run.
//   +rom=<hex 128K>  +krom=<hex 4K>  +nvr=<hex 128 B, optional>
//   +ms=<machine time>  +out=<dir>  +frame=<every n frames, 0 = off>
//   +key=<row>,<col>,<down ms>,<up ms>   (up to 40, +key0..+key39)
//   +sdmount=<ms>  NVR image (+nvr) mounted through nvr_sd at <ms>, -1 = never;
//                  the array starts cleared and nvr_sd may hold the reset
//   +remount=<ms>  with +sdmount, mount again at <ms>: the image as last written back
//   +nohold        with +sdmount, ignore the hold
//   +hostloop  MiSTer UART looped back outside the core (TXD -> RXD)
//   +port0=<m> +port1=<m>  Comm1/Comm2 route: uart (Comm1 default), user, net,
//              loop (Comm2 default), off.  net: vt-netd on the serial-bridge ring
//              (vtpeer.cpp, echo host; +netrx=<text> +netat=<ms> +netbrk=<ms>;
//              +netrx1=<text> +netat1=<ms>: to Comm2;
//              +netfile=<path>: the window is shared with a real vt-netd -m <path>;
//              +netraw: network ports in raw mode (a pty each), else dial-out;
//              +netd=<script> [+netdlog=<log>]: vt-netd inside the bench (NETD=1),
//              a scripted peer on its ptys, see tb/common/netd_host.cpp)
//   +keyfile=<path>  more keys, "<row> <col> <down ms> <up ms>" per line, read as added
//   +nettx=<text> +nettxat=<ms>  also sent on Comm1's TXD into the port
//              router at the DUART's own rate ("\r", "\e" escapes), as if typed
//   +regtrace  log DC7166/DUART writes   +nvrtrace  log EEPROM commands and data
//   +pcmark=<hex>[,<hex>...]  log each fetch at these bank:PC values (up to 16, e.g. 1548C)
//   +hostrx=<text> or +hostfile=<path> (read at +hostat=<ms>), +baud=<n>: Comm1 host line
//   +scrolllog=<file>  per-frame row walk and smooth-scroll writes (scrollcheck.py)
//   +framefrom=<ms>  no frame dumps before then
//   +lk401     the keyboard is an LK401 (+krom = its ROM; +key cells: row * 8 + col = count)
//   +kbsw=<ms> +krom2=<hex 4K>  keyboard swapped at <ms> (the OSD Keyboard option):
//              held in reset while +krom2 is written, LK201 <-> LK401
//   +vt320     run the VT320 machine (+rom = its 64 KB ROM; frames 1200 x 300)
//   +snapevery=<ms> +snapdir=<dir>  end a window every <ms> (snapfork.cpp): the
//              process exits, a forked copy waits in <dir> to run the next one;
//              +snapfrom=<ms>: the first window ends there; +snapvram: vram_<ms>.hex
//              and nvr_<ms>.hex at each window end
// Output in <out>: trace.txt, frame_NNNN.ppm, vram.hex, nvr.hex, run.log lines on stdout.
`default_nettype none
`timescale 1ps/1ps

module tb_core;
	parameter int VA0 = 114;
	logic clk = 1'b0;
	always #5769 clk = ~clk;                  // 86.67 MHz
	logic rst_n = 1'b0;

	logic        rom_we = 1'b0, krom_we = 1'b0;
	logic [24:0] rom_addr = 25'd0;
	logic [11:0] krom_addr = 12'd0;
	logic [7:0]  rom_data = 8'd0, krom_data = 8'd0;
	logic        ce_pix, hs, vs, hblank, vblank;
	logic [1:0]  pix;
	logic        host_txd, host_rts_n, host_dtr_n, aux_txd, aux_dtr_n;
	logic [143:0] kbd_matrix = '0;
	logic        kb_lk401 = 1'b0;
	initial kb_lk401 = $test$plusargs("lk401");
	logic [3:0]  kbd_leds, kbd_beep;
	logic [10:0] nvr_addr = 11'd0;
	logic        nvr_we = 1'b0;
	logic [7:0]  nvr_wdata = 8'd0, nvr_rdata;
	logic        nvr_wrote, dbg_fetch, dbg_late;
	logic [16:0] dbg_pc;
	logic        host_rxd = 1'b1;
	bit          hostloop = 0, netraw = 0;
	initial hostloop = $test$plusargs("hostloop");
	initial netraw = $test$plusargs("netraw");
	bit          is320 = 0;
	initial is320 = $test$plusargs("vt320");
	int          fbw = 800, fbh = 417;
	initial if ($test$plusargs("vt320")) begin fbw = 1200; fbh = 300; end

	int          sdmount = -2;               // -2: array preloaded, no nvr_sd
	int          remount = -1;
	bit          nohold = 0;
	logic        img_mounted = 1'b0, sd_ack = 1'b0, sd_buff_wr = 1'b0, sd_rd, sd_wr, nvr_hold;
	logic [13:0] sd_buff_addr = 14'd0;
	logic [7:0]  sd_buff_dout = 8'd0, sd_buff_din, sd_nvr_wdata;
	logic [10:0] sd_nvr_addr;
	logic        sd_nvr_we;
	wire         sd_on = sdmount != -2;
	wire         core_rst_n = rst_n && !(sd_on && !nohold && nvr_hold);
	nvr_sd u_sd (.clk, .rst_n, .img_mounted, .img_readonly(1'b0), .img_size(64'd512), .sd_rd, .sd_wr, .sd_ack,
		.sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din, .osd_open(1'b0),
		.big(1'b0), .n512(1'b0), .model(3'd0), .lba(), .nvr_addr(sd_nvr_addr), .nvr_we(sd_nvr_we), .nvr_wdata(sd_nvr_wdata), .nvr_rdata, .nvr_wrote, .hold(nvr_hold));
	logic        sys_rst_n = 1'b0;
	initial begin repeat (4) @(posedge clk); sys_rst_n <= 1'b1; end
	// ports: router, virtual lines and the ring engine, as in the emu
	function automatic logic [2:0] port_mode(input string n, input logic [2:0] d);
		string v;
		if (!$value$plusargs({n, "=%s"}, v)) return d;
		return v == "uart" ? 3'd0 : v == "user" ? 3'd1 : v == "net" ? 3'd2 : v == "loop" ? 3'd3 : 3'd4;
	endfunction
	logic [2:0]  pm0, pm1;
	logic [95:0] core_geom;
	logic [2:0]  core_noscr;
	logic [383:0] core_sgeom;
	initial begin pm0 = port_mode("port0", 3'd0); pm1 = port_mode("port1", 3'd3); end
	logic        host_rx_in, host_cts_n, host_dsr_n, host_cd_n, aux_rxd, aux_dsr_n, open_cts_n, open_dcd_n;
	logic        u_txd, u_rts_n, u_dtr_n, net_link;
	logic [1:0]  t_ri_n;
	logic [6:0]  host_fmt, aux_fmt, user_out;
	logic        ddr_busy = 1'b1, ddr_rd, ddr_we, ddr_dready = 1'b0;
	logic [7:0]  ddr_bc, ddr_be;
	logic [28:0] ddr_addr;
	logic [63:0] ddr_din, ddr_dout = 64'd0;
	vt_ports #(.NP(2)) u_ports (
		.clk, .rst_n(sys_rst_n), .hold(!core_rst_n), .mode({pm1, pm0}),
		.t_txd({aux_txd, host_txd & inj_txd}), .t_rts_n({1'b1, host_rts_n}), .t_dtr_n({aux_dtr_n, host_dtr_n}),
		.t_fmt({aux_fmt, host_fmt}), .t_rxd({aux_rxd, host_rx_in}), .t_cts_n({open_cts_n, host_cts_n}),
		.t_dsr_n({aux_dsr_n, host_dsr_n}), .t_dcd_n({open_dcd_n, host_cd_n}), .t_ri_n,
		.u_rxd(hostloop ? u_txd : host_rxd), .u_cts_n(1'b0), .u_dsr_n(1'b0), .u_txd, .u_rts_n, .u_dtr_n,
		.user_in(7'h7F), .user_out,
		.model_name(64'h0000_0030_3234_5456), .nports(3'd2), .net_raw(netraw), .geom(core_geom[63:0]), .noscr(core_noscr[1:0]),
		.sgeom(core_sgeom[255:0]), .net_link,
		.ddr_busy(n_busy), .ddr_burstcnt(n_bc), .ddr_addr(n_addr), .ddr_dout, .ddr_dout_ready(n_dready),
		.ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we)
	);

	// DDRAM arbiter as in the core; +crtload: a second client with
	// persistence-like bursts (up to 128 words, reads checked) in its area
	logic        n_busy, n_dready, n_rd, n_we, c_busy, c_dready;
	logic [7:0]  n_bc, n_be;
	logic [28:0] n_addr;
	logic [63:0] n_din;
	logic        c_rd = 1'b0, c_we = 1'b0;
	logic [28:0] c_addr = 29'h060C_0000;
	logic [7:0]  c_bc = 8'd1;
	logic [63:0] c_din = 64'd0;
	ddr3_arb u_arb (
		.clk, .rst_n(sys_rst_n),
		.a_rd(n_rd), .a_we(n_we), .a_addr(n_addr), .a_burstcnt(n_bc), .a_din(n_din), .a_be(n_be), .a_busy(n_busy), .a_dout_ready(n_dready),
		.b_rd(c_rd), .b_we(c_we), .b_addr(c_addr), .b_burstcnt(c_bc), .b_din(c_din), .b_be(8'hFF), .b_busy(c_busy), .b_dout_ready(c_dready),
		.ddr_busy, .ddr_dout_ready(ddr_dready), .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt(ddr_bc), .ddr_din, .ddr_be
	);
	bit          crtload;
	initial crtload = $test$plusargs("crtload");
	logic [63:0] c_sh [1024];
	initial for (int i = 0; i < 1024; i++) c_sh[i] = 64'd0;
	int          c_wl = 0, c_wix = 0, c_left = 0, c_ix = 0;
	longint      c_n = 0;
	always @(posedge clk) if (crtload && sys_rst_n) begin
		if (c_we && !c_busy) begin
			c_sh[c_wix] = c_din; c_wix++; c_wl--; c_we <= 1'b0;
			if (c_wl == 0) c_n++;
		end else if (c_rd && !c_busy) begin
			c_rd <= 1'b0; c_n++;
		end else if (!c_we && !c_rd && c_wl != 0) begin
			c_we <= 1'b1; c_din <= {$urandom, $urandom};
		end else if (!c_we && !c_rd && c_wl == 0 && c_left == 0 && $urandom_range(0, 63) == 0) begin
			int n = $urandom_range(64, 128), ad = $urandom_range(0, 1024 - n);
			c_addr <= 29'h060C_0000 + 29'(ad); c_bc <= 8'(n);
			if ($urandom_range(0, 1) == 0) begin c_we <= 1'b1; c_din <= {$urandom, $urandom}; c_wl = n; c_wix = ad; end
			else begin c_rd <= 1'b1; c_left = n; c_ix = ad; end
		end
		if (c_dready) begin
			if (c_left == 0 || ddr_dout !== c_sh[c_ix]) $fatal(1, "CRT client read %0d wrong", c_ix);
			c_ix++; c_left--;
		end
	end
	final if (crtload) $display("CRT client: %0d bursts", c_n);

	// DDR3 window with random BUSY and read latency, one read in flight;
	// vt-netd polls it every 1 ms (vtpeer.cpp)
	import "DPI-C" function void    vp_init(input string text, input longint at_ms, input longint brk_ms, input string geom,
	                                         input string file, input int modes);
	import "DPI-C" function void    vp_rx1(input string text, input longint at_ms);
	import "DPI-C" function longint vp_rd(input int idx);
	import "DPI-C" function void    vp_wr(input int idx, input longint d, input byte be, input longint ns);
	import "DPI-C" function void    vp_poll(input longint ns);
	import "DPI-C" function void    vp_final();
	import "DPI-C" function void    vp_netd(input string script, input string log);
	int          vp_wbeats = 0, vp_rn = 0, vp_ra = 0, vp_rat = 0;
	logic [63:0] c_mem [int];
	bit          c_wb = 1'b0, c_rb = 1'b0;
	logic [28:0] vp_wa;
	longint      vp_clk = 0, n_link = 0;
	initial begin
		string t, g, f;
		longint at, brk;
		if (!$value$plusargs("netrx=%s", t)) t = "";
		if (!$value$plusargs("netat=%d", at)) at = 0;
		if (!$value$plusargs("netbrk=%d", brk)) brk = -1;
		if (!$value$plusargs("netgeom=%s", g)) g = "";
		if (!$value$plusargs("netfile=%s", f)) f = "";
		vp_init(t, at, brk, g, f, {24'd0, pm1 == 3'd2 ? (netraw ? 4'd3 : 4'd1) : 4'd0,
			pm0 == 3'd2 ? (netraw ? 4'd3 : 4'd1) : 4'd0});
		if (!$value$plusargs("netrx1=%s", t)) t = "";
		if (!$value$plusargs("netat1=%d", at)) at = 0;
		vp_rx1(t, at);
		if ($value$plusargs("netd=%s", t)) begin
			if (!$value$plusargs("netdlog=%s", g)) g = "";
			vp_netd(t, g);
		end
	end
	// characters each VT420 DUART channel receives
	int n_rx_a = 0, n_rx_b = 0;
	always_ff @(posedge clk) if (rst_n && !is320) begin
		if (dut.u_vt420.u_duart.u_a.push) begin
			n_rx_a <= n_rx_a + 1;
			$fwrite(fd, "%0d DUART A RX %02X\n", us(), dut.u_vt420.u_duart.u_a.push_w[7:0]);
		end
		if (dut.u_vt420.u_duart.u_b.push) begin
			n_rx_b <= n_rx_b + 1;
			$fwrite(fd, "%0d DUART B RX %02X\n", us(), dut.u_vt420.u_duart.u_b.push_w[7:0]);
		end
	end
	always_ff @(posedge clk) if (rst_n && is320 && dut.u_vt320.u_duart.u_a.push)
		$fwrite(fd, "%0d DUART A RX %03X\n", us(), dut.u_vt320.u_duart.u_a.push_w);
	final if (!is320) $display("DUART RX: channel A %0d, channel B %0d", n_rx_a, n_rx_b);
	final vp_final();
	function automatic int vp_idx(input logic [28:0] a);
		if (a < 29'h060A_0000 || a >= 29'h060A_2000) $fatal(1, "DDR access outside the serial-bridge window: %h", a);
		return int'(a - 29'h060A_0000);
	endfunction
	always @(posedge clk) begin
		vp_clk <= vp_clk + 1;
		ddr_dready <= 1'b0;
		if (net_link) n_link <= n_link + 1;
		if (ddr_we && !ddr_busy) begin
			if (vp_wbeats == 0) begin
				if (ddr_bc == 8'd0) $fatal(1, "DDR burst count 0");
				vp_wbeats = int'(ddr_bc);
				vp_wa = ddr_addr;
				c_wb = ddr_addr >= 29'h060C_0000;
			end
			if (c_wb) c_mem[int'(vp_wa)] = ddr_din;
			else vp_wr(vp_idx(vp_wa), ddr_din, ddr_be, vp_clk * 1000 * 3 / 260);
			vp_wa = vp_wa + 29'd1;
			vp_wbeats = vp_wbeats - 1;
		end
		if (ddr_rd && !ddr_busy) begin
			if (vp_wbeats != 0 || vp_rn != 0) $fatal(1, "DDR read inside a burst");
			if (ddr_we) $fatal(1, "DDR read and write together");
			c_rb <= ddr_addr >= 29'h060C_0000;
			vp_ra <= (ddr_addr >= 29'h060C_0000) ? int'(ddr_addr) : vp_idx(ddr_addr);
			vp_rn <= int'(ddr_bc);
			vp_rat <= 4 + int'($urandom_range(0, 40));
		end else if (vp_rn != 0) begin
			if (vp_rat != 0) vp_rat <= vp_rat - 1;
			else if ($urandom_range(0, 3) != 0) begin
				ddr_dready <= 1'b1;
				ddr_dout <= c_rb ? (c_mem.exists(vp_ra) ? c_mem[vp_ra] : 64'd0) : vp_rd(vp_ra);
				vp_ra <= vp_ra + 1;
				vp_rn <= vp_rn - 1;
			end
		end
		ddr_busy <= $urandom_range(0, 3) == 0;
		if (vp_clk % 64'd86667 == 0) vp_poll(vp_clk * 1000 * 3 / 260);
	end
	// modem lines and breaks seen by the terminal
	longint rx_low = 0, rx_low_max = 0;
	logic   dtr_q = 1'b1, dsr_q = 1'b1;
	always_ff @(posedge clk) if (rst_n) begin
		if (!host_rx_in) rx_low <= rx_low + 1;
		else begin if (rx_low > rx_low_max) rx_low_max <= rx_low; rx_low <= 0; end
		dtr_q <= host_dtr_n; dsr_q <= host_dsr_n;
		if (dtr_q != host_dtr_n || dsr_q != host_dsr_n)
			$fwrite(fd, "%0d COMM1 DTR_n %0d DSR_n %0d CTS_n %0d DCD_n %0d RTS_n %0d\n", us(), host_dtr_n, host_dsr_n,
				host_cts_n, host_cd_n, host_rts_n);
	end
	function automatic string route(input logic [2:0] m);
		return m == 3'd0 ? "uart" : m == 3'd1 ? "user" : m == 3'd2 ? "net" : m == 3'd3 ? "loop" : "off";
	endfunction
	final $display("ports: comm1 route %s, comm2 route %s; link up %0d clocks; longest comm1 RXD low %0d us; geometry %h, no screen %b, TD/SMP %h",
		route(pm0), route(pm1), n_link, rx_low_max * 3 / 260, core_geom[63:0], core_noscr[1:0], core_sgeom[127:0]);

	// +nettx: frames on Comm1's TXD, one bit per 16 of the DUART's TX 16x enables
	logic inj_txd = 1'b1;
	initial begin
		string tx;
		longint at;
		if ($value$plusargs("nettx=%s", tx)) begin
			byte q[$];
			if (!$value$plusargs("nettxat=%d", at)) at = 0;
			for (int i = 0; i < tx.len(); i++)
				if (tx[i] == "\\" && i + 1 < tx.len() && (tx[i + 1] == "r" || tx[i + 1] == "e")) begin
					q.push_back(tx[i + 1] == "r" ? 8'h0D : 8'h1B); i++;
				end else q.push_back(tx[i]);
			wait (rst_n);
			wait (us_cnt >= at * 1000);
			$display("%0d us: Comm1 TXD sends %0d bytes", us(), q.size());
			foreach (q[i]) begin
				int nb;
				logic [11:0] f;
				nb = 5 + int'(host_fmt[1:0]);
				f = 12'hFFF;
				for (int k = 0; k < nb; k++) f[k + 1] = q[i][k];
				f[0] = 1'b0;
				for (int k = 0; k < nb + 3 + (host_fmt[4:3] != 2'b10 ? 1 : 0); k++) begin
					inj_txd = f[k];
					repeat (16) @(posedge clk iff host_fmt[5]);
				end
			end
		end
	end

	// host line: +hostrx=<text> sent from +hostat=<ms> at +baud=<n> (8N1); host_txd decoded to the trace.
	// +hostfile=<path>: the text is read from that file at +hostat instead (a snapshot taken
	// earlier can be resumed with other text).  The sender holds while the terminal's last
	// byte was XOFF (+hostnoxoff: never holds).  +host8n1: bytes back to back (else one idle bit after each); FFh n in
	// the file waits n ms, and each byte sent is traced ("HOSTRX").
	bit host8n1 = 1'b0;
	string hostrx = "", hostfile = "";
	longint hostat = 0;
	int baud = 9600;
	int bitclk;
	bit host_xoff = 1'b0;
	bit host_noxoff = 1'b0;
	initial host_noxoff = $test$plusargs("hostnoxoff");
	initial begin
		void'($value$plusargs("hostrx=%s", hostrx));
		void'($value$plusargs("hostat=%d", hostat));
		void'($value$plusargs("baud=%d", baud));
		void'($value$plusargs("hostfile=%s", hostfile));
		bitclk = 86666667 / baud;
		if (hostrx.len() > 0 || hostfile.len() > 0) begin
			wait (rst_n);
			wait (us_cnt >= hostat * 1000);
			if (hostfile.len() > 0) begin
				int hf, c;
				hostrx = "";
				hf = $fopen(hostfile, "rb");
				if (hf == 0) $fatal(1, "+hostfile %s missing", hostfile);
				for (c = $fgetc(hf); c >= 0; c = $fgetc(hf)) hostrx = {hostrx, string'(byte'(c))};
				$fclose(hf);
				$display("%0d us: host sends %0d bytes from %s", us(), hostrx.len(), hostfile);
			end
			host8n1 = $test$plusargs("host8n1");
			for (int i = 0; i < hostrx.len(); i++) begin
				logic [9:0] f;
				wait (!host_xoff);
				if (host8n1 && hostrx[i] == 8'hFF && i + 1 < hostrx.len()) begin
					longint t;
					i++;
					t = us_cnt + longint'(hostrx[i]) * 1000;
					wait (us_cnt >= t);
					continue;
				end
				f = {1'b1, hostrx[i], 1'b0};
				if (host8n1) $fwrite(fd, "%0d HOSTRX %02X\n", us(), hostrx[i]);
				for (int k = 0; k < 10; k++) begin
					@(negedge clk); host_rxd = f[k];
					repeat (bitclk - 1) @(negedge clk);
				end
				if (!host8n1) repeat (bitclk) @(negedge clk);
			end
		end
	end
	uart_mon #(.BIT(9028), .NAME("CHK")) m_chk (.clk, .on(1'b1), .line(chk_txd), .fd);
	uart_mon #(.BIT(18432), .NAME("KBD<")) m_k2t (.clk, .on(rst_n), .line(dut.k_rxd), .fd);
	uart_mon #(.BIT(18056), .NAME("KBD>")) m_t2k (.clk, .on(rst_n), .line(dut.kbd_txd), .fd);
	int tx_st = 0, tx_cnt = 0;
	logic [7:0] tx_sh;
	always_ff @(posedge clk) begin
		if (tx_st == 0) begin
			if (rst_n && !host_txd) begin tx_st <= 1; tx_cnt <= bitclk / 2; end
		end else if (tx_cnt >= bitclk) begin
			tx_cnt <= 0;
			if (tx_st == 1) tx_st <= 2;
			else if (tx_st <= 9) begin tx_sh <= {host_txd, tx_sh[7:1]}; tx_st <= tx_st + 1; end
			else begin
				$fwrite(fd, "%0d HOSTTX %02X\n", us(), tx_sh); tx_st <= 0;
				if (tx_sh == 8'h13 && !host_noxoff) host_xoff <= 1'b1;
				if (tx_sh == 8'h11) host_xoff <= 1'b0;
			end
		end else tx_cnt <= tx_cnt + 1;
	end

	// firmware in SDRAM: loader + controller (reset at time 0), SDRAM model
	logic        sd_ready, ld_wait, m_req, m_ack, m_rvalid;
	logic [14:0] m_addr;
	logic [15:0] m_rdata, sd_dq_i;
	logic [12:0] sd_a;
	logic [1:0]  sd_ba;
	logic        sd_ras_n, sd_cas_n, sd_we_n, sd_cs_n, sd_dqml, sd_dqmh, sd_clk, sd_cke;
	wire  [15:0] sd_dq;
	// controller clock, not related to clk (96 MHz, own phase)
	logic clk_ram = 1'b0;
	initial begin #1733; forever #5208 clk_ram = ~clk_ram; end
	logic ram_rst_n = 1'b0;
	initial begin repeat (4) @(posedge clk_ram); ram_rst_n <= 1'b1; end
	logic        ld_done = 1'b0, chk_busy, chk_valid, chk_txd;
	logic [1:0]  chk_code;
	longint      sd_nrd, sd_nwr, sd_nref;
	rom_sdram u_mem (
		.clk, .rst_n(sys_rst_n), .ready(sd_ready), .clk_ram, .clk_ck(clk_ram), .rst_ram_n(ram_rst_n),
		.ld_we(rom_we), .ld_addr(rom_addr), .ld_data(rom_data), .ld_chr(1'b0), .ld_wait, .ld_done,
		.kb_we(1'b0), .kb_addr(13'd0), .kb_data(8'h00), .kb_done(1'b0), .kb_sel(1'b0), .kr_busy(), .kr_we(), .kr_addr(), .kr_data(),
		.chk_busy, .chk_valid, .chk_code, .chk_txd,
		.l_model(is320 ? 3'd1 : 3'd0), .l_req(m_req), .l_addr(m_addr), .l_ack(m_ack), .l_rvalid(m_rvalid), .l_rdata(m_rdata),
		.d_req(1'b0), .d_we(1'b0), .d_addr(19'd0), .d_wdata(8'h00), .d_ack(), .d_rdata(),
		.bm_req(1'b0), .bm_we(1'b0), .bm_addr(24'd0), .bm_n(8'd0), .bm_ack(), .bm_done(),
		.bm_wb_we(1'b0), .bm_wb_a(7'd0), .bm_wb_d(36'd0), .bm_rb_a(7'd0), .bm_rb_q(),
		.SDRAM_CLK(sd_clk), .SDRAM_CKE(sd_cke), .SDRAM_A(sd_a), .SDRAM_BA(sd_ba), .SDRAM_DQ(sd_dq),
		.SDRAM_DQML(sd_dqml), .SDRAM_DQMH(sd_dqmh), .SDRAM_nCS(sd_cs_n), .SDRAM_nRAS(sd_ras_n),
		.SDRAM_nCAS(sd_cas_n), .SDRAM_nWE(sd_we_n)
	);
	// DQ: the controller's output register and enable (simulation copy), the
	// model's word on the pins otherwise
	wire        sd_dq_oe = u_mem.u_sd.u_ctrl.dq_oe;
	assign sd_dq = sd_dq_oe ? 16'hzzzz : sd_dq_i;
	sdram_model u_sdr (
		.clk(clk_ram), .period(10416), .cs_n(sd_cs_n), .a(sd_a), .ba(sd_ba), .ras_n(sd_ras_n), .cas_n(sd_cas_n),
		.we_n(sd_we_n), .dqm({sd_dqmh, sd_dqml}), .dq_o(u_mem.u_sd.u_ctrl.dq_out), .dq_oe(sd_dq_oe), .dq_i(sd_dq_i),
		.n_read(sd_nrd), .n_write(sd_nwr), .n_ref(sd_nref)
	);
	// refresh scheduling: forced refreshes, requests that came during a refresh
	longint n_ref_forced = 0, n_ref_wait = 0;
	logic   ref_wait_q = 1'b0;
	wire    ref_wait = u_mem.u_sd.busy_q && u_mem.u_sd.op_q == 2'd2 && |u_mem.u_sd.req;
	always_ff @(posedge clk) begin
		ref_wait_q <= ref_wait;
		if (ref_wait && !ref_wait_q) n_ref_wait <= n_ref_wait + 1;
		if (u_mem.u_sd.ref_go && u_mem.u_sd.ref_cnt_q == 10'(560) && sd_ready) n_ref_forced <= n_ref_forced + 1;
	end
	logic dbg_hold, dbg_hit, dbg_miss;
	longint n_hold = 0, n_hit = 0, n_miss = 0, n_osc = 0, n_bad = 0;
	always_ff @(posedge clk) if (rst_n) begin
		if (dbg_hold) n_hold <= n_hold + 1;
		if (dbg_hit) n_hit <= n_hit + 1;
		if (dbg_miss) n_miss <= n_miss + 1;
		if (dut.ce_cpu) n_osc <= n_osc + 1;
	end
	function automatic string cache_stats();
		return $sformatf("code mismatches %0d; cache: %0d lookups, %0d misses (hit rate %0.3f%%), %0d of %0d osc periods held (%0.4f%%), sdram %0d reads %0d writes %0d refreshes (%0d forced, %0d requests waited behind one)",
			n_bad, n_hit, n_miss, n_hit > 0 ? 100.0 * (n_hit - n_miss) / n_hit : 0.0, n_hold, n_osc,
			n_osc > 0 ? 100.0 * n_hold / n_osc : 0.0, sd_nrd, sd_nwr, sd_nref, n_ref_forced, n_ref_wait);
	endfunction

	vt_machines #(.VA0(VA0), .NVR_BUSY_CLKS(346667)) dut (
		.clk, .rst_n(core_rst_n), .m320(is320), .m520(1'b0), .m340(1'b0), .m330(1'b0),
		.bm_req(), .bm_we(), .bm_addr(), .bm_n(), .bm_ack(1'b0), .bm_done(1'b0),
		.bm_wb_we(), .bm_wb_a(), .bm_wb_d(), .bm_rb_a(), .bm_rb_q(32'd0),
		.d_req(), .d_we(), .d_addr(), .d_wdata(), .d_ack(1'b0), .d_rdata(8'h00),
		.m_req, .m_addr, .m_ack, .m_rvalid, .m_rdata,
		.krom_we, .krom_addr, .krom_data,
		.brom_we(1'b0), .brom_addr(15'd0), .brom_data(8'h00),
		.cfg_ww(1'b1), .cfg_x1_exact(1'b1), .cfg_mono(1'b0),
		.ce_pix, .pix, .rgb(), .hs, .vs, .hblank, .vblank,
		.host_rxd(host_rx_in), .host_txd, .host_cts_n, .host_dsr_n, .host_cd_n,
		.host_rts_n, .host_dtr_n,
		.aux_rxd, .aux_txd, .aux_dsr_n, .aux_dtr_n, .host_fmt, .aux_fmt,
		.c3_rxd(1'b1), .c3_txd(), .c3_dsr_n(1'b1), .c3_dtr_n(), .c3_fmt(),
		.kbd_matrix, .kbd_lk401(kb_lk401), .kbd_hold(kbd_hold), .ps2_key(11'd0), .ps2_mouse(25'd0), .mouse_en(1'b0), .kbd_leds, .kbd_beep,
		.nvr_addr(sd_on ? sd_nvr_addr : nvr_addr), .nvr_we(sd_on ? sd_nvr_we : nvr_we),
		.nvr_wdata(sd_on ? sd_nvr_wdata : nvr_wdata), .nvr_rdata, .nvr_wrote,
		.geom(core_geom), .noscr(core_noscr), .sgeom(core_sgeom),
		.dbg_fetch, .dbg_pc, .dbg_late, .dbg_hold, .dbg_hit, .dbg_miss
	);

	logic [7:0] rom_img [131072];
	logic [7:0] krom_img [4096];
	logic [7:0] nvr_img [128];
	string romf, kromf, nvrf, outd;
	longint ms = 1000;
	int every = 0;
	int fd;
	bit regtrace = 0, nvrtrace = 0;

	// key schedule (+keyN, then +keyfile lines as they appear)
	int key_row [200], key_col [200];
	longint key_dn [200], key_up [200];
	int nkeys = 0;
	bit key_dn_done [200], key_up_done [200];
	string keyfile = "";
	bit kf_on = 0;
	initial kf_on = $value$plusargs("keyfile=%s", keyfile) != 0;
	import "DPI-C" function int kf_next(input string path, output int r, output int c, output longint d, output longint u);

	// time in machine microseconds (86.667 clocks per us: 3 us per 260 clocks)
	longint cyc = 0;
	longint us_cnt = 0;
	int us_acc = 0;
	always_ff @(posedge clk) begin
		cyc <= cyc + 1;
		if (us_acc + 3 >= 260) begin us_acc <= us_acc + 3 - 260; us_cnt <= us_cnt + 1; end
		else us_acc <= us_acc + 3;
	end
	function automatic longint us();
		return us_cnt;
	endfunction

	initial begin
		if (!$value$plusargs("rom=%s", romf)) $fatal(1, "+rom missing");
		if (!$value$plusargs("krom=%s", kromf)) $fatal(1, "+krom missing");
		if (!$value$plusargs("out=%s", outd)) outd = ".";
		void'($value$plusargs("ms=%d", ms));
		void'($value$plusargs("frame=%d", every));
		regtrace = $test$plusargs("regtrace");
		nvrtrace = $test$plusargs("nvrtrace");
		void'($value$plusargs("sdmount=%d", sdmount));
		void'($value$plusargs("remount=%d", remount));
		nohold = $test$plusargs("nohold");
		for (int i = 0; i < 40; i++) begin
			string k, v;
			k = $sformatf("key%0d=%%s", i);
			if ($value$plusargs(k, v)) begin
				int r, c, d, u;
				void'($sscanf(v, "%d,%d,%d,%d", r, c, d, u));
				key_row[nkeys] = r; key_col[nkeys] = c; key_dn[nkeys] = d; key_up[nkeys] = u;
				nkeys++;
			end
		end
		$readmemh(romf, rom_img);
		$readmemh(kromf, krom_img);
		fd = $fopen({outd, "/trace.txt"}, "w");
		// load through the core's ports
		// like the download: one byte per strobe, wait while ld_wait
		wait (sys_rst_n);
		@(posedge clk);
		for (int i = 0; i < (is320 ? 65536 : 131072); i++) begin
			rom_we <= 1'b1; rom_addr <= is320 ? {3'd1, 22'(i)} : 25'(i); rom_data <= rom_img[i];
			@(posedge clk); rom_we <= 1'b0;
			@(posedge clk);
			while (ld_wait) @(posedge clk);
		end
		while (ld_wait) @(posedge clk);
		repeat (20) @(posedge clk);
		$display("firmware in SDRAM (%0d writes)", sd_nwr);
		// self-check of the download, as at the end of a firmware download
		ld_done <= 1'b1; @(posedge clk); ld_done <= 1'b0; @(posedge clk);
		while (chk_busy) @(posedge clk);
		$display("sdram check: %s", chk_code == 2'd0 ? "ok" : chk_code == 2'd1 ? "bad E (early)" :
			chk_code == 2'd2 ? "bad L (late)" : "bad X (data)");
		for (int i = 0; i < 4096; i++) begin
			krom_we <= 1'b1; krom_addr <= 12'(i); krom_data <= krom_img[i];
			@(posedge clk);
		end
		krom_we <= 1'b0;
		for (int i = 0; i < 128; i++) nvr_img[i] = 8'hFF;
		if ($value$plusargs("nvr=%s", nvrf)) $readmemh(nvrf, nvr_img);
		if (!sd_on) for (int i = 0; i < 128; i++) begin
			nvr_we <= 1'b1; nvr_addr <= 11'(i); nvr_wdata <= nvr_img[i];
			@(posedge clk);
		end
		nvr_we <= 1'b0;
		repeat (10) @(posedge clk);
		rst_n <= 1'b1;
		cyc = 0; us_cnt = 0; us_acc = 0;
		$display("reset released");
	end

	// +kbsw: keyboard swap while the terminal runs
	logic kbd_hold = 1'b0;
	initial begin
		int    sw_ms;
		string f2;
		if ($value$plusargs("kbsw=%d", sw_ms)) begin
			if (!$value$plusargs("krom2=%s", f2)) f2 = kromf;
			wait (rst_n);
			wait (us() >= longint'(sw_ms) * 1000);
			@(posedge clk);
			kbd_hold <= 1'b1;
			$fwrite(fd, "%0d KBSW\n", us());
			$readmemh(f2, krom_img);
			for (int i = 0; i < 4096; i++) begin
				krom_we <= 1'b1; krom_addr <= 12'(i); krom_data <= krom_img[i];
				@(posedge clk);
			end
			krom_we <= 1'b0;
			kb_lk401 <= !kb_lk401;
			repeat (20000) @(posedge clk);
			kbd_hold <= 1'b0;
		end
	end

	// S-slot host: mount, answer the sector read; keep what the core writes back
	task automatic mount();
		@(negedge clk); img_mounted = 1'b1; @(negedge clk); img_mounted = 1'b0;
		$fwrite(fd, "%0d NVR mounted\n", us());
		wait (sd_rd); repeat (100) @(negedge clk); sd_ack = 1'b1;
		for (int i = 0; i < 512; i++) begin
			@(negedge clk); sd_buff_addr = 14'(i); sd_buff_dout = (i < 128) ? nvr_img[i] : 8'hFF; sd_buff_wr = 1'b1;
			@(negedge clk); sd_buff_wr = 1'b0;
		end
		@(negedge clk); sd_ack = 1'b0;
		$display("%0d us: NVR image loaded", us());
	endtask
	initial begin
		wait (rst_n);
		if (sdmount >= 0) begin
			while (us_cnt < longint'(sdmount) * 1000) @(posedge clk);
			mount();
			if (remount >= 0) begin
				while (us_cnt < longint'(remount) * 1000) @(posedge clk);
				mount();
			end
		end
	end
	always @(posedge core_rst_n) if (sd_on) $display("%0d us: terminal reset released", us());
	initial forever begin
		@(posedge sd_wr); repeat (100) @(negedge clk); sd_ack = 1'b1;
		for (int i = 0; i < 128; i++) begin
			@(negedge clk); sd_buff_addr = 14'(i);
			@(negedge clk); nvr_img[i] = sd_buff_din;
		end
		@(negedge clk); sd_ack = 1'b0;
		$display("%0d us: NVR write-back", us());
		$fwrite(fd, "%0d NVR write-back\n", us());
	end

	// every code byte the cache returns must match the ROM image
	always_ff @(posedge clk) if (rst_n && dut.code_ack) begin
		if (dut.code_data !== rom_img[dut.code_addr[16:0]]) begin
			if (n_bad < 10) $display("%0d us: code %05X read %02X, ROM %02X", us(), dut.code_addr[16:0],
				dut.code_data, rom_img[dut.code_addr[16:0]]);
			n_bad <= n_bad + 1;
		end
	end

	// keys
	always_ff @(posedge clk) if ((nkeys > 0 || kf_on) && us_acc == 0) begin
		if (kf_on && us() % 1000 == 0 && nkeys < 200) begin
			int r, c;
			longint d, u;
			if (kf_next(keyfile, r, c, d, u) != 0) begin
				key_row[nkeys] = r; key_col[nkeys] = c; key_dn[nkeys] = d; key_up[nkeys] = u;
				nkeys = nkeys + 1;
			end
		end
		for (int i = 0; i < nkeys; i++) begin
			if (!key_dn_done[i] && us() >= key_dn[i] * 1000) begin
				key_dn_done[i] = 1;
				kbd_matrix[key_row[i] * 8 + key_col[i]] <= 1'b1;
				$fwrite(fd, "%0d KEY down %0d,%0d\n", us(), key_row[i], key_col[i]);
			end
			if (!key_up_done[i] && us() >= key_up[i] * 1000) begin
				key_up_done[i] = 1;
				kbd_matrix[key_row[i] * 8 + key_col[i]] <= 1'b0;
				$fwrite(fd, "%0d KEY up %0d,%0d\n", us(), key_row[i], key_col[i]);
			end
		end
	end

	// register / bus trace
	wire [15:0] xa = dut.u_vt420.xaddr;
	always_ff @(posedge clk) begin
		if (rst_n && !is320 && regtrace && dut.u_vt420.xstb && dut.u_vt420.xwr && xa[15:5] == 11'b0111_1111_111)
			$fwrite(fd, "%0d W %04X=%02X pc %05X\n", us(), xa, dut.u_vt420.xdout, dbg_pc);
		if (rst_n && !is320 && regtrace && dut.u_vt420.xstb && dut.u_vt420.xrd && xa == 16'h7FF6)
			$fwrite(fd, "%0d R 7FF6=%02X pc %05X\n", us(), dut.u_vt420.regs_rdata, dbg_pc);
	end
	// VT320: DC7081 register and DUART writes, DUART reads other than status
	wire [15:0] xb = dut.u_vt320.xaddr;
	always_ff @(posedge clk) begin
		if (rst_n && is320 && regtrace && dut.u_vt320.xstb && dut.u_vt320.xwr && xb[15:12] >= 4'hD)
			$fwrite(fd, "%0d W %04X=%02X pc %04X\n", us(), xb, dut.u_vt320.xdout, dbg_pc);
		if (rst_n && is320 && regtrace && dut.u_vt320.xstb && dut.u_vt320.xrd && xb[15:12] == 4'hD && xb[3:0] != 4'h1 && xb[3:0] != 4'h9)
			$fwrite(fd, "%0d R %04X=%02X pc %04X\n", us(), xb, dut.u_vt320.duart_rdata, dbg_pc);
		if (rst_n && is320 && dbg_fetch && (dbg_pc == 17'h02A15 || dbg_pc == 17'h029F1 || dbg_pc == 17'h02A65))
			$fwrite(fd, "%0d PC %04X R3=%02X\n", us(), dbg_pc, dut.u_vt320.u_cpu.iram[3]);
	end

	// +scrolllog=<file>: per frame, the row walk (line, page, first glyph line, height), smooth-scroll
	// register writes, row-table writes and display-copy changes, each with the raster position
	int  sfd = 0;
	initial begin
		string f;
		if ($value$plusargs("scrolllog=%s", f)) sfd = $fopen(f, "w");
	end
	logic [7:0] sl_r0 = 8'h00, sl_r1 = 8'h00, sl_r2 = 8'h00;
	always_ff @(posedge clk) if (rst_n && !is320 && sfd != 0) begin
		if (dut.u_vt420.u_video.frame_kick)
			$fwrite(sfd, "F %0d\n", us());
		if (dut.u_vt420.u_video.pst == 4'd7 && dut.u_vt420.u_video.row_y == 5'd0 &&
		    dut.u_vt420.u_video.row_h != 5'd0)
			$fwrite(sfd, "R %0d %02X %0d %0d %0d\n", dut.u_vt420.u_video.pl_line, dut.u_vt420.u_video.row_page,
				dut.u_vt420.u_video.row_start, dut.u_vt420.u_video.row_h, dut.u_vt420.u_video.row_st);
		if (dut.u_vt420.xstb && dut.u_vt420.xwr && (dut.u_vt420.xaddr[15:2] == 14'h1FFC || dut.u_vt420.xaddr == 16'h7FF6 || dut.u_vt420.xaddr < 16'h0100))
			$fwrite(sfd, "W %04X=%02X v=%0d h=%0d pc %05X\n", dut.u_vt420.xaddr, dut.u_vt420.xdout,
				dut.u_vt420.u_video.vc, dut.u_vt420.u_video.hc, dbg_pc);
		sl_r0 <= dut.u_vt420.u_regs.d_r0; sl_r1 <= dut.u_vt420.u_regs.d_r1; sl_r2 <= dut.u_vt420.u_regs.d_r2;
		if (sl_r0 != dut.u_vt420.u_regs.d_r0 || sl_r1 != dut.u_vt420.u_regs.d_r1 || sl_r2 != dut.u_vt420.u_regs.d_r2)
			$fwrite(sfd, "D %02X %02X %02X v=%0d h=%0d\n", dut.u_vt420.u_regs.d_r0, dut.u_vt420.u_regs.d_r1,
				dut.u_vt420.u_regs.d_r2, dut.u_vt420.u_video.vc, dut.u_vt420.u_video.hc);
		if (dbg_fetch && (dbg_pc[15:0] == 16'h0944 || dbg_pc[15:0] == 16'h0AB4 || dbg_pc[15:0] == 16'h0B62 ||
		                  dbg_pc[15:0] == 16'h0BD3 || dbg_pc[15:0] == 16'h0C34))
			$fwrite(sfd, "P %05X v=%0d h=%0d\n", dbg_pc, dut.u_vt420.u_video.vc, dut.u_vt420.u_video.hc);
	end
	final if (sfd != 0) $fclose(sfd);

	// EEPROM commands and read data
	always_ff @(posedge clk) begin
		if (rst_n && nvrtrace) begin
			if (dut.u_nvr.st == dut.u_nvr.StCmd && dut.u_nvr.sk_rise && dut.u_nvr.nbit == 4'd12 && dut.u_nvr.sh[10])
				$fwrite(fd, "%0d EE op %b a %02X pc %05X\n", us(), dut.u_nvr.sh[9:6], {dut.u_nvr.sh[5:0], dut.u_nvr.di}, dbg_pc);
			if (dut.u_nvr.st == dut.u_nvr.StRead && dut.u_nvr.sk_fall && dut.u_nvr.nbit == 4'd8)
				$fwrite(fd, "%0d EE rd %02X=%02X\n", us(), dut.u_nvr.addr, dut.u_nvr.a_q);
			if (dut.u_nvr.a_we && dut.u_nvr.st == dut.u_nvr.StWrite)
				$fwrite(fd, "%0d EE wr %02X=%02X\n", us(), dut.u_nvr.a_addr, dut.u_nvr.a_wdata);
		end
	end

	// +pcmark fetch log
	logic [16:0] pcmark [16];
	int npcmark = 0;
	initial begin
		string t;
		if ($value$plusargs("pcmark=%s", t)) begin
			int i = 0;
			while (i < t.len() && npcmark < 16) begin
				int j = i;
				while (j < t.len() && t[j] != ",") j++;
				pcmark[npcmark] = 17'(t.substr(i, j - 1).atohex());
				npcmark++;
				i = j + 1;
			end
		end
	end
	always_ff @(posedge clk)
		if (rst_n && dbg_fetch)
			for (int i = 0; i < npcmark; i++)
				if (dbg_pc == pcmark[i]) $fwrite(fd, "%0d PCMARK %05X\n", us(), dbg_pc);

	// PC milestones (V1.4 and B1.4; V1.3 where it differs)
	wire v13 = rom_img[16'h0C48] == 8'h90;
	wire [16:0] pc_vterr = v13 ? 17'h16130 : 17'h1613C;
	wire [16:0] pc_vs = v13 ? 17'h02074 : 17'h02081;
	wire [16:0] pc_vsret = v13 ? 17'h02038 : 17'h02040;
	always_ff @(posedge clk) begin
		if (rst_n && !is320 && dbg_fetch) begin
			if (dbg_pc == pc_vterr) $fwrite(fd, "%0d PC 1:%04X self-test video error\n", us(), dbg_pc[15:0]);
			if (dbg_pc == pc_vs) $fwrite(fd, "%0d PC 0:%04X wait_for_vsync\n", us(), dbg_pc[15:0]);
			if (dbg_pc == pc_vsret) $fwrite(fd, "%0d PC 0:%04X wait_for_vsync returned, v=%0d h=%0d\n", us(), dbg_pc[15:0], dut.u_vt420.u_video.vc, dut.u_vt420.u_video.hc);
			if (dbg_pc == 17'h00AB4 && regtrace && us() < 3000000 + 13000000) $fwrite(fd, "%0d PC 0:0AB4 phase B v=%0d h=%0d\n", us(), dut.u_vt420.u_video.vc, dut.u_vt420.u_video.hc);
			if (dbg_pc == 17'h00944 && regtrace) $fwrite(fd, "%0d PC 0:0944 phase A v=%0d\n", us(), dut.u_vt420.u_video.vc);
		end
		if (rst_n && dbg_late) $fwrite(fd, "%0d LATE line plan v=%0d\n", us(), dut.u_vt420.u_video.vc);
	end


	// frame capture
	logic [7:0] fb [1200 * 417];
	int fx = 0, fy = 0;
	int frames = 0;
	longint framefrom = 0;	// +framefrom=<ms>: no frame dumps before this
	initial void'($value$plusargs("framefrom=%d", framefrom));
	logic vblank_q = 1'b1, hblank_q = 1'b1;
	always_ff @(posedge clk) begin
		if (ce_pix) begin
			hblank_q <= hblank;
			vblank_q <= vblank;
			if (!hblank && !vblank) begin
				if (fx < fbw && fy < fbh) fb[fy * fbw + fx] <= {6'd0, pix};
				fx <= fx + 1;
			end
			if (hblank && !hblank_q) begin fx <= 0; if (!vblank) fy <= fy + 1; end
			if (vblank && !vblank_q) begin
				frames <= frames + 1;
				if (every > 0 && (frames % every) == every - 1 && us() >= framefrom * 1000) dump_frame(frames);
				fy <= 0;
			end
		end
	end

	task automatic dump_frame(input int n);
		int f;
		f = $fopen($sformatf("%s/frame_%04d.ppm", outd, n), "wb");
		$fwrite(f, "P6\n%0d %0d\n255\n", fbw, fbh);
		for (int i = 0; i < fbw * fbh; i++) begin
			unique case (fb[i][1:0])
				2'd1: $fwrite(f, "%c%c%c", 8'd207, 8'd159, 8'd64);
				2'd2: $fwrite(f, "%c%c%c", 8'd249, 8'd218, 8'd76);
				default: $fwrite(f, "%c%c%c", 8'd10, 8'd10, 8'd10);
			endcase
		end
		$fclose(f);
		$display("%0d us: frame %0d dumped", us(), n);
	endtask

	// end of run
	always_ff @(posedge clk) begin
		if (rst_n && us_acc == 0 && us() >= ms * 1000) begin
			int f;
			dump_frame(frames);
			f = $fopen({outd, "/vram.hex"}, "w");
			for (int i = 0; i < 65536; i++) $fwrite(f, "%02X\n", dut.u_pool.mem[i]);
			$fclose(f);
			f = $fopen({outd, "/nvr.hex"}, "w");
			for (int i = 0; i < 128; i++) $fwrite(f, "%02X\n", dut.u_nvr.mem[i]);
			$fclose(f);
			f = $fopen({outd, "/regs.txt"}, "w");
			if (is320) $fwrite(f, "E000=%02X E800=%02X F000=%02X F800=%02X\n", dut.u_vt320.r_scroll,
				dut.u_vt320.r_top, dut.u_vt320.r_bot, dut.u_vt320.r_mode);
			else for (int i = 0; i < 16; i++) $fwrite(f, "7FF%h=%02X\n", i[3:0], dut.u_vt420.u_regs.r[i]);
			$fclose(f);
			$fclose(fd);
			$display("%s", cache_stats());
			$display("end at %0d us, %0d frames", us(), frames);
			$finish;
		end
	end

	// restartable windows
	import "DPI-C" function void snap_fork(input string dir, input longint at_ms);
	import "DPI-C" function void snap_end();
	final snap_end();	// after the final blocks above
	longint snap_ms = 0, snap_next = 0;
	bit snapvram = 0;
	string snapd = ".";
	initial begin
		void'($value$plusargs("snapevery=%d", snap_ms));
		void'($value$plusargs("snapdir=%s", snapd));
		snap_next = snap_ms;
		void'($value$plusargs("snapfrom=%d", snap_next));
		snapvram = $test$plusargs("snapvram");
	end
	always_ff @(posedge clk) begin
		if (snap_ms > 0 && rst_n && us_acc == 0 && us() >= snap_next * 1000 && snap_next < ms) begin
			$display("%0d us: window end, frames %0d", us(), frames);
			if (snapvram) begin
				int f;
				f = $fopen($sformatf("%s/vram_%0d.hex", outd, snap_next), "w");
				for (int i = 0; i < 65536; i++) $fwrite(f, "%02X\n", dut.u_pool.mem[i]);
				$fclose(f);
				f = $fopen($sformatf("%s/nvr_%0d.hex", outd, snap_next), "w");
				for (int i = 0; i < 128; i++) $fwrite(f, "%02X\n", dut.u_nvr.mem[i]);
				$fclose(f);
			end
			$fflush(fd);
			snap_fork(snapd, snap_next);
			$display("%0d us: window start", us());
			snap_next <= snap_next + snap_ms;
		end
	end

	// progress
	always_ff @(posedge clk) begin
		if (rst_n && regtrace && us_acc == 0 && us_cnt % 50000 == 0 && cyc > 0) $fwrite(fd, "%0d PCS %05X\n", us(), dbg_pc);
		if (rst_n && us_acc == 0 && us_cnt % 1000000 == 0 && cyc > 0) begin $display("%0d s, pc %05X, frames %0d; %s", us() / 1000000, dbg_pc, frames, cache_stats()); $fflush(fd); end
	end
endmodule

// 8N1 line monitor: one trace line per byte
module uart_mon #(parameter int BIT = 9028, parameter string NAME = "UART") (
	input logic clk, input logic on, input logic line, input int fd
);
	int st = 0, cnt = 0;
	logic [7:0] sh;
	always_ff @(posedge clk) begin
		if (st == 0) begin
			if (on && !line) begin st <= 1; cnt <= BIT / 2; end
		end else if (cnt >= BIT) begin
			cnt <= 0;
			if (st == 1) st <= 2;
			else if (st <= 9) begin sh <= {line, sh[7:1]}; st <= st + 1; end
			else begin $fwrite(fd, "%0d %s %02X\n", tb_core.us(), NAME, sh); st <= 0; end
		end else cnt <= cnt + 1;
	end
endmodule
