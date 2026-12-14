// Simulation shells for the emu bench: the two PLLs as free-running clocks
// and hps_io as a scripted HPS (firmware download, S-slot mounts, sector
// reads).  hps_io keeps the framework's port names; HPS_BUS is unused.
`timescale 1ps/1ps
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNUSEDPARAM */
module pll #(parameter int HALF = 5769) (   // 86.67 MHz
	input  wire refclk,
	input  wire rst,
	output logic outclk_0 = 1'b0,
	output logic locked = 1'b0
);
	initial begin #1000; forever #HALF outclk_0 = ~outclk_0; end
	initial begin #200000; locked = 1'b1; end
endmodule

module pll_ram #(parameter int HALF = 5208) (   // 96 MHz
	input  wire refclk,
	input  wire rst,
	output logic outclk_0 = 1'b0,
	output wire  outclk_1,
	output logic locked = 1'b0
);
	initial begin #1733; forever #HALF outclk_0 = ~outclk_0; end
	assign #1042 outclk_1 = outclk_0;
	initial begin #200000; locked = 1'b1; end
endmodule

module hps_io #(parameter CONF_STR = "", parameter int VDNUM = 1, parameter int F12KEYMOD = 0) (
	input  wire         clk_sys,
	inout  wire  [45:0] HPS_BUS,
	inout  wire  [35:0] EXT_BUS,
	inout  wire  [21:0] gamma_bus,
	output logic        forced_scandoubler,
	output logic [1:0]  buttons,
	output logic [127:0] status,
	input  wire  [15:0] status_menumask,
	input  wire         info_req,
	input  wire  [7:0]  info,
	input  wire  [2:0]  ps2_kbd_led_status,
	input  wire  [2:0]  ps2_kbd_led_use,
	output logic [10:0] ps2_key,
	output logic [24:0] ps2_mouse,
	output logic        ioctl_download,
	output logic [15:0] ioctl_index,
	output logic        ioctl_wr,
	output logic [26:0] ioctl_addr,
	output logic [7:0]  ioctl_dout,
	input  wire         ioctl_wait,
	output logic [VDNUM-1:0] img_mounted,
	output logic        img_readonly,
	output logic [63:0] img_size,
	input  wire  [31:0] sd_lba[VDNUM],
	input  wire  [5:0]  sd_blk_cnt[VDNUM],
	input  wire  [VDNUM-1:0] sd_rd,
	input  wire  [VDNUM-1:0] sd_wr,
	output logic [VDNUM-1:0] sd_ack,
	output logic [13:0] sd_buff_addr,
	output logic [7:0]  sd_buff_dout,
	input  wire  [7:0]  sd_buff_din[VDNUM],
	output logic        sd_buff_wr
);
	assign forced_scandoubler = 1'b0;
	assign buttons = 2'b00;
	assign ps2_key = 11'd0;
	assign ps2_mouse = 25'd0;

	// images: S0 NVR (512 bytes), S1 burn image (generated)
	logic [7:0] rom [32'h301000];
	logic [7:0] krom [8192];
	logic [7:0] nvr [512];
	int         s1_bytes, s0_ms, s1_ms, s1_val;
	logic [127:0] st;
	// one driver for status: +status, Main's reset bit, the +modelsw model
	logic       st_rst = 1'b0, st_msw = 1'b0, st_kb = 1'b0;
	logic [2:0] st_model = 3'd0;
	assign status = {st[127:61], st[60] ^ st_kb, st[59:22], st_msw ? st_model : st[21:19], st[18:1], st[0] | st_rst};
	string      f;

	initial begin
		st = 128'd0; ioctl_download = 1'b0; ioctl_index = 16'd0; ioctl_wr = 1'b0; ioctl_addr = 27'd0;
		ioctl_dout = 8'd0; img_mounted = '0; img_readonly = 1'b1; img_size = 64'd0; sd_ack = '0;
		sd_buff_addr = 14'd0; sd_buff_dout = 8'd0; sd_buff_wr = 1'b0;
		for (int i = 0; i < 512; i++) nvr[i] = 8'hFF;
		void'($value$plusargs("status=%h", st));
		if (!$value$plusargs("s0=%d", s0_ms)) s0_ms = -1;
		if (!$value$plusargs("s1=%d", s1_ms)) s1_ms = -1;
		if (!$value$plusargs("s1bytes=%d", s1_bytes)) s1_bytes = 800 * 416;
		if (!$value$plusargs("s1val=%h", s1_val)) s1_val = 'hF0;
		if ($value$plusargs("nvr=%s", f)) $readmemh(f, nvr, 0, 127);
	end

	// src: 0 firmware, 1 keyboard ROM (F2 or boot1.rom), 2 the S1 image file, 3 the S0 image file
	task automatic download(input logic [15:0] idx, input int n, input int src);
		@(posedge clk_sys);
		ioctl_index <= idx; ioctl_download <= 1'b1;
		for (int a = 0; a < n; a++) begin
			repeat (4) @(posedge clk_sys);
			while (ioctl_wait) @(posedge clk_sys);
			ioctl_addr <= 27'(a); ioctl_dout <= (src >= 2) ? img_byte(3 - src, longint'(a)) : (src == 1) ? krom[a] : rom[a];
			ioctl_wr <= 1'b1;
			@(posedge clk_sys); ioctl_wr <= 1'b0;
		end
		repeat (4) @(posedge clk_sys);
		ioctl_download <= 1'b0; ioctl_addr <= 27'(n);
		$display("[%0t] hps: download index %0d, %0d bytes", $time, idx, n);
	endtask

	// Main_MiSTer as seen through hps_io: one thread, so mounts and sector
	// service are serialised.  Each user_io_poll() issues up to four
	// UIO_GET_SDSTAT (0x16) reads; hps_io answers with the first requesting
	// slot from its round-robin pointer (advanced by every 0x16) and that
	// slot's LBA, and the loop stops at the first answer with no request.
	// A read is UIO_SECTOR_RD (0x17): sd_ack[slot] from the command's first
	// word to its end, sd_buff_addr cleared at the start, one byte per word
	// (sd_buff_wr one clock, the address stepping two clocks after).  Main
	// reads the file 16 KB at a time from the requested LBA and serves later
	// sectors in that window from memory; past the end of the file the
	// sector is zeros.  A mount is UIO_SET_SDINFO (0x1d, img_size) then
	// UIO_SET_SDSTAT (0x1c): img_mounted for the length of that command.
	// +slow: polls ms apart and file reads of several ms, irregular.
	localparam int SPI = 12;               // clk_sys clocks per bus word
	int  rrb = 0, nsec[VDNUM];
	longint blba [VDNUM];
	bit  slow, pgm, s0_done = 1'b0, s1_done = 1'b0;
	initial begin
		slow = $test$plusargs("slow");
		pgm  = $test$plusargs("pgm");
		for (int i = 0; i < VDNUM; i++) begin nsec[i] = 0; blba[i] = -1; end
		if (slow) $display("hps: slow Main (polls 0.2-3 ms apart, file reads 1-8 ms)");
	end
	function automatic longint img_bytes(input int s);
		return (s == 0) ? 512 : longint'(s1_bytes) + (pgm ? 512 : 0);
	endfunction
	function automatic logic [7:0] img_byte(input int s, input longint o);
		if (o >= img_bytes(s)) return 8'h00;
		if (s == 0) return nvr[o];
		if (pgm) begin
			if (o < 512) return (o == 0) ? 8'h50 : (o == 1) ? 8'h35 : (o == 511) ? 8'h0A : 8'h20;
			o = o - 512;
		end
		return (o < s1_bytes) ? 8'(s1_val) : 8'h00;
	endfunction
	task automatic words(input int n); repeat (n * SPI) @(posedge clk_sys); endtask
	task automatic us(input int n); #(longint'(n) * 1000_000); endtask
	task automatic mount(input int slot, input longint size);
		words(5);
		img_size <= 64'(size);                       // 0x1d
		words(3);
		img_readonly <= slot != 0; img_mounted[slot] <= 1'b1;   // 0x1c
		words(2);
		img_mounted <= '0;
		blba[slot] = -1;
		$display("[%0t] hps: S%0d mounted, %0d bytes", $time, slot, size);
	endtask

	// +mgl: an MGL <file type="s" index=N> item goes through Main's OSD
	// lookup.  Main counts the selectable CONF_STR entries and takes the
	// index of the last F/S entry whose type and number match.  Main before
	// November 2026 counts the top page only (P1..P9 entries are skipped);
	// later Main also counts page entries while an MGL runs.  The later
	// lookup must land on the item's own entry; with +mgltop the top-page
	// lookup must too.  The entry number starts at 0 and
	// is never set when nothing matches, so the item then acts on entry 0,
	// whatever that is: an F entry downloads the file as that ioctl index.
	// +cs=<file>: look up this CONF_STR text instead of the core's.
	int  CL;
	byte csb [];
	bit mgl;
	int mgl_miss = 0;
	initial begin
		string cf;
		int fd, c;
		mgl = $test$plusargs("mgl");
		if ($value$plusargs("cs=%s", cf)) begin
			fd = $fopen(cf, "r");
			if (fd == 0) $fatal(1, "hps: cannot open %s", cf);
			CL = 0;
			csb = new [65536];
			while ((c = $fgetc(fd)) >= 0 && CL < 65536) if (c != 10) begin csb[CL] = byte'(c); CL++; end
			$fclose(fd);
		end else begin
			CL = $bits(CONF_STR) / 8;
			csb = new [CL];
			for (int i = 0; i < CL; i++) csb[i] = CONF_STR[8 * (CL - 1 - i) +: 8];
		end
	end
	function automatic logic [7:0] cs(input int i);
		return (i >= 0 && i < CL) ? csb[i] : 8'd0;
	endfunction
	// start of field n, or -1; fields are ';'-separated and empty ends the list
	function automatic int fld(input int n);
		int i = 0;
		for (int k = 0; k < n; k++) begin
			while (i < CL && cs(i) != ";") i++;
			if (i >= CL) return -1;
			i++;
		end
		return (i >= CL || cs(i) == ";") ? -1 : i;
	endfunction
	function automatic int flen(input int i);
		int n = 0;
		while (i + n < CL && cs(i + n) != ";") n++;
		return n;
	endfunction
	// skip H/D/h/d flags and a page prefix; returns the entry start, -1 if
	// hidden, or on a page and allp is clear
	function automatic int top_entry(input int i0, input bit allp);
		int  i = i0;
		bit  h = 1'b0, f;
		logic [7:0] c;
		for (int k = 0; k < 8; k++) begin
			c = cs(i);
			if (!(c == "H" || c == "D" || c == "h" || c == "d") || flen(i) <= 2) break;
			f = status_menumask[4'(cs(i + 1) - 8'h30)];
			if (c == "H") h = h | f;
			if (c == "h") h = h | ~f;
			i = i + 2;
		end
		if (cs(i) == "P" && cs(i + 2) != ",") begin
			if (cs(i + 1) != "0" && !allp) return -1;
			i = i + 2;
		end
		return h ? -1 : i;
	endfunction
	function automatic int ent_num(input int i);
		int k;
		k = i + 1;
		if (cs(i) == "F" && cs(k) == "S") k = k + 1;
		if (cs(k) == "C") k = k + 1;
		return (cs(k) >= "0" && cs(k) <= "9") ? int'(cs(k) - 8'h30) : 0;
	endfunction
	// the entry an MGL item acts on, as a CONF_STR offset (-1: none)
	function automatic int mgl_find(input logic [7:0] typ, input int index, input bit allp);
		int sub, sel, ent, i, n;
		sub = 0; sel = 0; ent = 0;
		for (n = 2; n < 256; n = n + 1) begin
			if (fld(n) < 0) break;
			i = top_entry(fld(n), allp);
			if (i >= 0 && (cs(i) == "P" || cs(i) == "F" || cs(i) == "S" || cs(i) == "C" || cs(i) == "T" ||
			               cs(i) == "R" || cs(i) == "t" || cs(i) == "r" || cs(i) == "O" || cs(i) == "o")) begin
				if (cs(i) == typ && (typ == "F" || typ == "S") && ent_num(i) == index) sub = sel;
				sel = sel + 1;
			end
		end
		for (n = 2; n < 256; n = n + 1) begin
			if (fld(n) < 0) break;
			i = top_entry(fld(n), allp);
			if (i >= 0 && cs(i) >= "A" && cs(i) != "f") begin
				if (ent == sub) return i;
				ent = ent + 1;
			end
		end
		return -1;
	endfunction
	task automatic mgl_load(input logic [7:0] typ, input int index);
		int p, q;
		bit ok;
		q = -1;
		for (int allp = $test$plusargs("mgltop") ? 0 : 1; allp < 2; allp++) begin
			p = mgl_find(typ, index, allp[0]);
			ok = p >= 0 && cs(p) == typ && ent_num(p) == index;
			$display("[%0t] hps: MGL %c%0d -> OSD entry %c%0d (%s)%s", $time, typ, index, (p >= 0) ? cs(p) : "-",
			         (p >= 0) ? ent_num(p) : 0, allp ? "Main with page entries" : "Main, top page only", ok ? "" : ": MISS");
			if (!ok && q < 0) begin mgl_miss++; q = p; end
		end
		if (q < 0) begin
			if (typ == "S") mount(index, img_bytes(index));
		end else if (cs(q) == "F") download(16'(ent_num(q)), int'(img_bytes(index)), 3 - index);
		else if (cs(q) == "S") mount(ent_num(q), img_bytes(index));
	endtask

	// firmware first (as an MGL), then the mounts at their times.  As Main
	// does, status[0] (reset) stays set until the boot ROMs are in.
	bit fw_done = 1'b0;
	initial begin
		string rf, kf;
		#1 st_rst = 1'b1;
		if ($value$plusargs("rom=%s", rf)) begin
			int n = 131072;
			void'($value$plusargs("romsz=%d", n));
			$readmemh(rf, rom, 0, n - 1);
			if ($value$plusargs("krom=%s", kf)) begin $readmemh(kf, krom, 0, 4095); download(16'd2, 4096, 1); end
			download(16'd0, n, 0);
			if ($value$plusargs("kpack=%s", kf)) begin $readmemh(kf, krom); download(16'h0040, 8192, 1); end
		end
		st_rst = 1'b0;
		fw_done = 1'b1;
	end

	// +modelsw=<ms> +modelto=<v>: OSD Model set to v at <ms>, OSD Reset 20 ms later
	initial begin
		int sw_ms, to;
		if ($value$plusargs("modelsw=%d", sw_ms)) begin
			if (!$value$plusargs("modelto=%d", to)) to = 0;
			#(longint'(sw_ms) * 1000_000_000);
			st_model = 3'(to); st_msw = 1'b1;
			$display("[%0t] hps: OSD Model = %0d", $time, to);
			#(64'd20_000_000_000);
			st_rst = 1'b1;
			words(8);
			st_rst = 1'b0;
			$display("[%0t] hps: OSD Reset", $time);
		end
	end

	// +kbsw=<ms>: OSD Keyboard flipped at <ms>
	initial begin
		int kb_ms;
		if ($value$plusargs("kbsw=%d", kb_ms)) begin
			#(longint'(kb_ms) * 1000_000_000);
			st_kb = 1'b1;
			$display("[%0t] hps: OSD Keyboard = %s", $time, status[60] ? "LK401" : "LK201");
		end
	end

	always begin
		wait (fw_done);
		// between polls
		if (slow) us(200 + int'($urandom % 2800)); else us(20 + int'($urandom % 80));
		if (!s0_done && s0_ms >= 0 && $time >= longint'(s0_ms) * 1000_000_000) begin s0_done = 1'b1; if (mgl) mgl_load("S", 0); else mount(0, 512); end
		if (!s1_done && s1_ms >= 0 && $time >= longint'(s1_ms) * 1000_000_000) begin s1_done = 1'b1; if (mgl) mgl_load("S", 1); else mount(1, img_bytes(1)); end
		for (int it = 0; it < 4; it++) begin
			int s;
			bit rd, wr;
			logic [31:0] lba;
			// 0x16
			@(posedge clk_sys);
			s = 0;
			for (int k = VDNUM - 1; k >= 0; k--) if (sd_rd[(k + rrb) % VDNUM] || sd_wr[(k + rrb) % VDNUM]) s = (k + rrb) % VDNUM;
			rd = sd_rd[s]; wr = sd_wr[s];
			words(1); rrb = (rrb + 1) % VDNUM;
			words(1); lba = sd_lba[s];
			words(2);
			if (!rd && !wr) break;
			if (wr) begin
				// 0x18
				sd_buff_addr <= 14'd0; sd_ack[s] <= 1'b1;
				for (int a = 0; a < 512; a++) begin
					words(1);
					if (s == 0) nvr[a] = sd_buff_din[s];
					sd_buff_addr <= sd_buff_addr + 14'd1;
				end
				words(1); sd_ack[s] <= 1'b0;
				blba[s] = -1;
				if (slow) us(1000 + int'($urandom % 7000)); else us(100);
			end else begin
				if (blba[s] < 0 || longint'(lba) < blba[s] || longint'(lba) >= blba[s] + 32) begin
					if (slow) us(1000 + int'($urandom % 7000)); else us(100);
					blba[s] = longint'(lba);
				end
				// 0x17
				sd_buff_addr <= 14'd0; sd_ack[s] <= 1'b1;
				for (int a = 0; a < 512; a++) begin
					repeat (SPI - 4) @(posedge clk_sys);
					sd_buff_dout <= img_byte(s, longint'(lba) * 512 + a);
					@(posedge clk_sys); sd_buff_wr <= 1'b1;
					@(posedge clk_sys); sd_buff_wr <= 1'b0;
					@(posedge clk_sys); @(posedge clk_sys);
					sd_buff_addr <= sd_buff_addr + 14'd1;
				end
				words(1); sd_ack[s] <= 1'b0;
				// read-ahead when the window's last sector went out
				if (longint'(lba) == blba[s] + 31) begin
					if (slow) us(1000 + int'($urandom % 7000)); else us(100);
					blba[s] = blba[s] + 32;
				end
			end
			nsec[s]++;
		end
	end
endmodule
/* verilator lint_on UNUSEDPARAM */
/* verilator lint_on UNUSEDSIGNAL */
