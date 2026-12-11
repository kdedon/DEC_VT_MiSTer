// emu-level bench: DEC_VT.sv as built, with the scripted HPS (emu_sim.sv),
// the SDRAM chip model and a DDR3 port that follows the f2sdram Avalon
// rules (waitrequest at any time, commands only on RD/WE && !BUSY, write
// bursts beat by beat, read data only on DOUT_READY with variable latency).
//   +ms=<n>       machine time            +status=<hex> OSD status
//   +rom/+krom    firmware hex            +nvr=<hex>, +s0=<ms>  NVR on S0
//   +romsz=<n>    bytes of +rom to download as boot0.rom (default 128 KB)
//   +pack         +rom is a packed boot0.rom: check each part's destination
//   +s1=<ms>      burn image on S1        +s1bytes, +s1val
//   +ring         require the ring header written, magic refreshed
//   +burn         require the burn image in the persistence store
//   +slow         long waitrequest stretches and read latency; Main polling
//                 ms apart with ms file reads
//   +pgm          S1 is a PGM (header sector first)
//   +mgl          S0/S1 mounts go through Main's MGL lookup of the OSD entry,
//                 top page only and with page entries; require both to land
//                 on the item's own S entry
//   +cs=<file>    the MGL lookup reads this CONF_STR text instead
//   +boot=<ms>    require the CPU out of reset and running by then
//   +modelsw=<ms> +modelto=<v>  OSD Model changed to v at <ms>, OSD Reset
//                 20 ms later: require the running machine untouched until
//                 the reset, then model v running.  The first release must
//                 run the +status model.
//   +kbsw=<ms>    OSD Keyboard flipped at <ms>: require the terminal left
//                 running, the keyboard held while its ROM is rewritten with
//                 the other image, then running again
//   +audio=<file> AUDIO_L every 1806 clk_sys (48 kHz), 16-bit little-endian
//   +rstburst=<ms> after then, RESET (Main's reset_req) in the middle of a
//                 persistence or vertical-hold write burst, held RSTHOLD
//                 clocks; require the HPS port out of the burst at release
//                 and the ring header and magic rewritten after it
// TERM defined: sys/f2sdram_safe_terminator sits between the core and the
// port, as in sysmem; the port then takes WE gaps (legal Avalon) and holds a
// read off with waitrequest while a write burst is open.
// Ends with PASS or $fatal.
`timescale 1ps/1ps
`default_nettype none
module tb_emu;
	logic clk50 = 1'b0;
	initial forever #10000 clk50 = ~clk50;

	wire        ddr_clk, ddr_rd, ddr_we;
	wire  [7:0] ddr_bc, ddr_be;
	wire [28:0] ddr_addr;
	wire [63:0] ddr_din;
	wire        ddr_busy;
	logic       ddr_dready = 1'b0;
	logic [63:0] ddr_dout = 64'd0;
	logic       core_reset = 1'b0;
	// HPS side of the port
	wire        s_rd, s_we, s_wait;
	wire  [7:0] s_bc, s_be;
	wire [28:0] s_addr;
	logic       busy_r = 1'b1;

	wire        sd_clk, sd_cke, sd_dqml, sd_dqmh, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
	wire [12:0] sd_a;
	wire  [1:0] sd_ba;
	wire [15:0] sd_dq, sd_dq_i;
	wire  [7:0] vga_r, vga_g, vga_b;
	wire        vga_hs, vga_vs, vga_de, ce_pix, clk_vid;

	emu emu (
		.CLK_50M(clk50), .RESET(core_reset), .HPS_BUS(),
		.CLK_VIDEO(clk_vid), .CE_PIXEL(ce_pix), .VGA_R(vga_r), .VGA_G(vga_g), .VGA_B(vga_b),
		.VGA_HS(vga_hs), .VGA_VS(vga_vs), .VGA_DE(vga_de),
		.HDMI_WIDTH(12'd0), .HDMI_HEIGHT(12'd0), .LFB_FMT(6'd0), .LFB_BASE(32'd0), .LFB_WIDTH(12'd0),
		.LFB_HEIGHT(12'd0), .LFB_STRIDE(14'd0),
		.CLK_AUDIO(1'b0), .ADC_BUS(), .SD_MISO(1'b1), .SD_CD(1'b1),
		.DDRAM_CLK(ddr_clk), .DDRAM_BUSY(ddr_busy), .DDRAM_BURSTCNT(ddr_bc), .DDRAM_ADDR(ddr_addr),
		.DDRAM_DOUT(ddr_dout), .DDRAM_DOUT_READY(ddr_dready), .DDRAM_RD(ddr_rd), .DDRAM_DIN(ddr_din),
		.DDRAM_BE(ddr_be), .DDRAM_WE(ddr_we),
		.SDRAM_CLK(sd_clk), .SDRAM_CKE(sd_cke), .SDRAM_A(sd_a), .SDRAM_BA(sd_ba), .SDRAM_DQ(sd_dq),
		.SDRAM_DQML(sd_dqml), .SDRAM_DQMH(sd_dqmh), .SDRAM_nCS(sd_cs_n), .SDRAM_nRAS(sd_ras_n),
		.SDRAM_nCAS(sd_cas_n), .SDRAM_nWE(sd_we_n),
		.UART_CTS(1'b0), .UART_RXD(1'b1), .UART_DSR(1'b0), .USER_IN(7'h7F), .OSD_STATUS(1'b0)
	);

	// SDRAM chip as in tb/core
	wire sd_dq_oe = emu.rom_sdram.u_sd.u_ctrl.dq_oe;
	assign sd_dq = sd_dq_oe ? 16'hzzzz : sd_dq_i;
	sdram_model u_sdr (
		.clk(emu.clk_ram), .period(10416), .cs_n(sd_cs_n), .a(sd_a), .ba(sd_ba), .ras_n(sd_ras_n), .cas_n(sd_cas_n),
		.we_n(sd_we_n), .dqm({sd_dqmh, sd_dqml}), .dq_o(emu.rom_sdram.u_sd.u_ctrl.dq_out), .dq_oe(sd_dq_oe), .dq_i(sd_dq_i),
		.n_read(), .n_write(), .n_ref()
	);

	// +pack: the boot0.rom download (+rom, +romsz bytes) is the packed image;
	// require parts 0-5 in their SDRAM model fields.  +kpack (boot1.rom):
	// both keyboard ROMs in SDRAM, the one kb_sel picks in the keyboard's ROM;
	// +krom (F2): that ROM in the keyboard's ROM.
	initial if ($test$plusargs("pack")) begin
		int n = 131072, bad = 0, nchk = 0, nk = 0, k0;
		string kf;
		void'($value$plusargs("romsz=%d", n));
		k0 = $value$plusargs("kpack=%s", kf) ? 0 : $value$plusargs("krom=%s", kf) ? 8192 : 12288;
		wait (emu.hps_io.fw_done);
		repeat (200) @(posedge emu.clk_sys);
		wait (!emu.kr_busy);
		repeat (2) @(posedge emu.clk_sys);
		for (int a = 0; a < n; a++) begin
			int m = a >> 19, o = a & 'h7FFFF;
			logic [7:0] want = emu.hps_io.rom[a], got;
			logic [15:0] w;
			if (m > 5) continue;
			w = u_sdr.mem[24'((m << 21) | (o >> 1))];
			got = o[0] ? w[15:8] : w[7:0];
			nchk++;
			if (got !== want) begin
				if (bad < 8) $display("pack: offset %h part %0d: %h, want %h", a, m, got, want);
				bad++;
			end
		end
		for (int a = k0; a < 8192 + 4096; a++) begin
			logic [7:0] want = emu.hps_io.krom[a < 8192 ? a : (emu.kb_sel ? 'h1000 : 0) | (a & 'hFFF)], got;
			logic [15:0] w;
			if (a < 8192) begin
				w = u_sdr.mem[24'hF00000 | 24'(a >> 1)];
				got = a[0] ? w[15:8] : w[7:0];
			end else got = emu.vt.u_kbd.rom[a & 'hFFF];
			nk++;
			if (got !== want) begin
				if (bad < 8) $display("pack: boot1 %s %h: %h, want %h", a < 8192 ? "offset" : "keyboard ROM", a & 'h1FFF, got, want);
				bad++;
			end
		end
		nchk += nk;
		$display("pack: %0d bytes checked (%0d keyboard, %s in the keyboard), %0d wrong", nchk, nk, emu.kb_sel ? "LK401" : "LK201", bad);
		if (bad != 0 || nchk == 0) $fatal(1, "FAIL: packed firmware not where its model reads it");
	end

	// ---------------- DDR3 port ----------------
	localparam logic [28:0] RING = 29'h060A_0000, PERS = 29'h060C_0000, VH = 29'h0610_0000;
	logic [63:0] mem [logic [28:0]];
	int          wleft = 0;
	logic [28:0] wa;
	typedef struct { logic [28:0] a; int n; longint t; } rq_t;
	rq_t         rq [$];
	longint      cyc = 0;
	int          n_ring_w = 0, n_hdr0 = 0, n_magic = 0, n_pers_w = 0, n_vh = 0, n_rd = 0;
	longint      last_magic = 0;
	logic [63:0] hdr0;
	bit          slow = 1'b0;
	initial slow = $test$plusargs("slow");
	int          bstretch = 0;
	int          burnt = 0, max_rbc = 0, max_wbc = 0;

	initial begin
		// stale header as found on the board: epoch 0x48, 2 ports, magic cleared
		mem[RING]     = 64'h5643_4544_0000_0248;
		mem[RING + 6] = 64'h0000_0000_0000_0201;
		mem[RING + 7] = 64'd0;
	end

	function automatic logic [63:0] rdw(input logic [28:0] a);
		return mem.exists(a) ? mem[a] : 64'd0;
	endfunction

`ifdef TERM
	// reset_out through sysmem's two synchroniser flops
	logic [1:0] trst = 2'b11;
	always @(posedge ddr_clk) trst <= {trst[0], core_reset};
	f2sdram_safe_terminator #(64, 8) u_term (
		.clk(ddr_clk), .rst_req_sync(trst[1]),
		.waitrequest_master(s_wait), .burstcount_master(s_bc), .address_master(s_addr),
		.readdata_master(ddr_dout), .readdatavalid_master(ddr_dready), .read_master(s_rd),
		.writedata_master(), .byteenable_master(s_be), .write_master(s_we),
		.waitrequest_slave(ddr_busy), .burstcount_slave(ddr_bc), .address_slave(ddr_addr),
		.readdata_slave(), .readdatavalid_slave(), .read_slave(ddr_rd),
		.writedata_slave(ddr_din), .byteenable_slave(ddr_be), .write_slave(ddr_we)
	);
	localparam bit TERM = 1'b1;
`else
	assign {s_rd, s_we, s_bc, s_be, s_addr} = {ddr_rd, ddr_we, ddr_bc, ddr_be, ddr_addr};
	assign ddr_busy = s_wait;
	localparam bit TERM = 1'b0;
`endif
	// waitrequest comes and goes, also when idle; with the terminator, a read
	// waits while a write burst is open (the HPS port is still in the burst)
	assign s_wait = busy_r | (TERM && s_rd && wleft != 0);

	// +rstburst
	longint      rst_at = -1, rst_cyc = -1, rel_cyc = -1, rst_hold = 4000;
	int          n_gap = 0, rel_wleft = 0, rel_bc = 0, n_ring_rd = 0;
	int          ring_w0 = 0, hdr0_0 = 0, magic_0 = 0, ring_rd0 = 0;
	initial begin
		void'($value$plusargs("rstburst=%d", rst_at));
		void'($value$plusargs("rsthold=%d", rst_hold));
	end
	int          bc_open = 0;

	always @(posedge ddr_clk) begin
		cyc <= cyc + 1;
		// +slow: stretches of up to 600 clocks (Linux, refresh)
		if (slow && bstretch == 0 && ($urandom % 2000) == 0) bstretch = 1 + int'($urandom % 600);
		if (bstretch != 0) begin bstretch--; busy_r <= 1'b1; end
		else busy_r <= ($urandom % 4) == 0;
		if (s_rd && s_we) $fatal(1, "DDR: RD and WE together");
		// sys/f2sdram_safe_terminator counts a beat on every clock without
		// waitrequest inside a burst, so WE must stay up until the last beat
		if (wleft != 0 && !s_we && !s_wait) begin
			if (!TERM) $fatal(1, "DDR: WE low inside a write burst (%0d beats left)", wleft);
			n_gap++;
		end
		if (s_we && !s_wait) begin
			logic [28:0] a;
			logic [63:0] o;
			if (wleft == 0) begin
				if (s_bc == 8'd0) $fatal(1, "DDR: write burst count 0");
				wleft = int'(s_bc); bc_open = wleft; wa = s_addr; if (wleft > max_wbc) max_wbc = wleft;
			end
			a = wa; o = rdw(a);
			for (int i = 0; i < 8; i++) if (s_be[i]) o[8*i +: 8] = ddr_din[8*i +: 8];
			mem[a] = o;
			wa = wa + 29'd1; wleft = wleft - 1;
			if (a >= RING && a < RING + 29'h2000) begin
				n_ring_w++;
				if (a == RING) begin n_hdr0++; hdr0 = o; end
				if (a == RING + 7 && o == 64'h4C52_4553_5254_534D) begin n_magic++; last_magic = cyc; end
			end else if (a >= PERS && a < VH) begin
				n_pers_w++;
			end else if (a >= VH && a < VH + 29'h0010_0000) n_vh++;
			else $fatal(1, "DDR: write outside the core's windows: %h", a);
			// RESET in mid-burst: two beats taken, at least two to go
			if (rst_at >= 0 && rst_cyc < 0 && $time >= rst_at * 64'd1_000_000_000 && a >= PERS && bc_open >= 4 &&
			    bc_open - wleft >= 2 && wleft >= 2) begin
				core_reset <= 1'b1; rst_cyc = cyc;
				$display("[%0t] RESET at beat %0d of a %0d-beat burst at %h (WE gaps so far %0d)", $time, bc_open - wleft, bc_open, a, n_gap);
			end
		end
		if (s_rd && !s_wait) begin
			if (wleft != 0) $fatal(1, "DDR: read inside a write burst");
			if (s_bc == 8'd0) $fatal(1, "DDR: read burst count 0");
			begin rq_t e; e.a = s_addr; e.n = int'(s_bc); e.t = cyc + 15 + longint'($urandom % (slow ? 400 : 30)); rq.push_back(e); end
			n_rd++; if (int'(s_bc) > max_rbc) max_rbc = int'(s_bc);
			if (s_addr >= RING && s_addr < RING + 29'h2000) n_ring_rd++;
		end
		if (rst_cyc >= 0 && rel_cyc < 0 && cyc >= rst_cyc + rst_hold) begin
			core_reset <= 1'b0; rel_cyc = cyc; rel_wleft = wleft; rel_bc = bc_open;
			ring_w0 = n_ring_w; hdr0_0 = n_hdr0; magic_0 = n_magic; ring_rd0 = n_ring_rd;
			if (wleft != 0) $display("[%0t] RESET released: HPS port left inside a %0d-beat write burst, %0d beats to go", $time, bc_open, wleft);
			else $display("[%0t] RESET released: HPS port idle", $time);
		end
		ddr_dready <= 1'b0;
		if (rq.size() != 0 && rq[0].t <= cyc && ($urandom % 8) != 0) begin
			ddr_dready <= 1'b1;
			ddr_dout <= rdw(rq[0].a);
			rq[0].a = rq[0].a + 29'd1; rq[0].n = rq[0].n - 1;
			if (rq[0].n == 0) void'(rq.pop_front());
		end
	end

	// ---------------- run ----------------
	longint ms = 200, boot_ms = -1;
	bit     need_ring, need_burn;
	longint rst_rel = -1;
	// OSD model value to {internal model code, VT330 strap}
	function automatic logic [3:0] osd_model(input logic [2:0] v);
		case (v)
			3'd1: return {3'd5, 1'b1};
			3'd2: return {3'd5, 1'b0};
			3'd3: return {3'd0, 1'b0};
			3'd4: return {3'd2, 1'b0};
			3'd5: return {3'd3, 1'b0};
			3'd6: return {3'd4, 1'b0};
			default: return {3'd1, 1'b0};
		endcase
	endfunction
	always @(posedge emu.clk_sys) if (rst_rel < 0 && emu.vt_rst_n) begin
		rst_rel = $time / 1000_000_000;
		$display("[%0t] terminal out of reset, model %0d%s", $time, emu.model_q, emu.m330 ? " (VT330)" : "");
		if ({emu.model_q, emu.m330} != osd_model(emu.status[21:19]))
			$fatal(1, "FAIL: OSD model %0d started as model %0d", emu.status[21:19], emu.model_q);
	end

	initial begin
		int sw_ms, to, npc;
		logic [3:0] q0;
		logic [16:0] pc;
		if ($value$plusargs("modelsw=%d", sw_ms)) begin
			if (!$value$plusargs("modelto=%d", to)) to = 0;
			wait (emu.status[21:19] == 3'(to));
			q0 = {emu.model_q, emu.m330};
			if (!emu.vt_rst_n) $fatal(1, "FAIL: modelsw: terminal not running at the switch");
			while (!emu.status[0]) begin
				@(posedge emu.clk_sys);
				if (emu.status[0]) break;
				if (!emu.vt_rst_n || {emu.model_q, emu.m330} != q0)
					$fatal(1, "FAIL: modelsw: model change reset or altered the machine (model %0d)", emu.model_q);
			end
			$display("modelsw: machine untouched until the OSD Reset (model %0d)", q0[3:1]);
			wait (!emu.status[0]);
			wait (emu.vt_rst_n);
			if ({emu.model_q, emu.m330} != osd_model(3'(to)))
				$fatal(1, "FAIL: modelsw: after the reset model %0d, want %0d", emu.model_q, osd_model(3'(to)) >> 1);
			npc = 0; pc = emu.vt.dbg_pc;
			repeat (500000) begin
				@(posedge emu.clk_sys);
				if (emu.vt.dbg_pc != pc) begin npc++; pc = emu.vt.dbg_pc; end
			end
			$display("modelsw: model %0d%s running after the reset, %0d PC changes in 500000 clocks",
				emu.model_q, emu.m330 ? " (VT330)" : "", npc);
			if (npc < 1000) $fatal(1, "FAIL: modelsw: new model not running");
		end
	end
	initial begin
		int kb_ms, npc;
		logic [15:0] pc;
		if ($value$plusargs("kbsw=%d", kb_ms)) begin
			wait (emu.status[60] != emu.hps_io.st[60]);
			if (!emu.vt_rst_n) $fatal(1, "FAIL: kbsw: terminal not running at the swap");
			fork
				begin
					wait (!emu.vt_rst_n);
					$fatal(1, "FAIL: kbsw: the swap reset the terminal");
				end
			join_none
			wait (!emu.vt.rstkb_n);
			wait (!emu.kr_busy);
			@(posedge emu.clk_sys);
			if (!emu.vt.rstkb_n) $fatal(1, "FAIL: kbsw: keyboard still held after the copy");
			for (int a = 0; a < 4096; a++)
				if (emu.vt.u_kbd.rom[a] !== emu.hps_io.krom[(emu.kb_sel ? 'h1000 : 0) | a])
					$fatal(1, "FAIL: kbsw: keyboard ROM %h: %h, want %h", a, emu.vt.u_kbd.rom[a],
					       emu.hps_io.krom[(emu.kb_sel ? 'h1000 : 0) | a]);
			npc = 0; pc = emu.vt.u_kbd.u_cpu.pc;
			repeat (200000) begin
				@(posedge emu.clk_sys);
				if (emu.vt.u_kbd.u_cpu.pc != pc) begin npc++; pc = emu.vt.u_kbd.u_cpu.pc; end
			end
			$display("kbsw: terminal running, keyboard %s from its new ROM, %0d PC changes in 200000 clocks",
			         emu.kb_sel ? "LK401" : "LK201", npc);
			if (npc < 1000) $fatal(1, "FAIL: kbsw: keyboard not running");
		end
	end
	integer     afd = 0;
	string      afile;
	logic [10:0] adiv = 11'd0;
	initial if ($value$plusargs("audio=%s", afile)) afd = $fopen(afile, "wb");
	always @(posedge emu.clk_sys) if (afd != 0) begin
		adiv <= (adiv == 11'd1805) ? 11'd0 : adiv + 11'd1;
		if (adiv == 11'd0) $fwrite(afd, "%c%c", emu.AUDIO_L[7:0], emu.AUDIO_L[15:8]);
	end
	initial begin
		void'($value$plusargs("ms=%d", ms));
		void'($value$plusargs("boot=%d", boot_ms));
		need_ring = $test$plusargs("ring");
		need_burn = $test$plusargs("burn");
		for (longint t = 0; t < ms; t += 10) begin
			#(64'd10_000_000_000);
			$display("[%0d ms] vt_rst_n %0d pc %h | ring writes %0d hdr0 %0d magic %0d | pers writes %0d vh %0d | reads %0d max burst r%0d w%0d | S0 %0d S1 %0d sectors",
				t + 10, emu.vt_rst_n, emu.vt.dbg_pc, n_ring_w, n_hdr0, n_magic, n_pers_w, n_vh, n_rd, max_rbc, max_wbc,
				emu.hps_io.nsec[0], emu.hps_io.nsec[1]);
		end
		if (boot_ms >= 0 && (rst_rel < 0 || rst_rel > boot_ms)) $fatal(1, "FAIL: terminal not out of reset by %0d ms", boot_ms);
		if (need_ring) begin
			if (n_hdr0 == 0) $fatal(1, "FAIL: ring header word 0 never written");
			if (hdr0[7:0] == 8'h48 || hdr0[7:0] == 8'h00) $fatal(1, "FAIL: ring epoch not advanced: %h", hdr0);
			if (n_magic < 2) $fatal(1, "FAIL: ring magic written %0d times (need the start and a refresh)", n_magic);
			$display("ring: header %h, magic written %0d times", hdr0, n_magic);
		end
		if (rst_at >= 0) begin
			$display("rstburst: ring after release: writes %0d hdr0 %0d magic %0d reads %0d; WE gaps %0d",
				n_ring_w - ring_w0, n_hdr0 - hdr0_0, n_magic - magic_0, n_ring_rd - ring_rd0, n_gap);
			if (rel_cyc < 0) $fatal(1, "FAIL: no write burst to reset in");
			if (rel_wleft != 0) $display("FAIL: HPS port left inside a write burst (%0d of %0d beats to go)", rel_wleft, rel_bc);
			if (n_ring_rd == ring_rd0 && n_ring_w == ring_w0) $display("FAIL: no ring access after the reset");
			if (n_hdr0 == hdr0_0 || n_magic - magic_0 < (need_ring ? 2 : 1)) $display("FAIL: ring header or magic not rewritten after the reset");
			if (rel_wleft != 0 || n_hdr0 == hdr0_0 || n_magic - magic_0 < (need_ring ? 2 : 1)) $fatal(1, "FAIL: rstburst");
		end
		if (emu.hps_io.mgl && emu.hps_io.mgl_miss != 0) $fatal(1, "FAIL: %0d MGL mounts did not reach their S entry", emu.hps_io.mgl_miss);
		if (need_burn) begin
			foreach (mem[a]) if (a >= PERS && a < VH) for (int i = 0; i < 8; i++) if (mem[a][8*i+4 +: 4] != 4'd0) burnt++;
			if (burnt == 0) $fatal(1, "FAIL: no burn levels in the persistence store (%0d writes)", n_pers_w);
			$display("burn: %0d store bytes with burn set", burnt);
		end
		if (afd != 0) $fclose(afd);
		$display("PASS");
		$finish;
	end
endmodule
`default_nettype wire
