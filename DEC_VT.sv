//============================================================================
//  DEC video terminals: VT320, VT330, VT340, VT420, VT510, VT520, VT525
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 3 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

assign ADC_BUS  = 'Z;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign LED_POWER = 0;
assign BUTTONS = 0;

// Status bit map
//  0      reset
//  2:1    free (old firmware slot; not reused)
//  4:3    phosphor
//  5      variant (P1.6)
//  6      Esc key
//  8:7    Fn key: Right Ctrl, Right Win, off
//  9      VT340 monitor: colour, mono (shown for the VT340 only)
//  10     glow style: halo, bloom
//  11     DUART clock
//  12     free (old SDRAM check bit; not reused)
//  15:13  Comm1 (host) route
//  18:16  Comm2 (printer) route
//  21:19  model, taken at reset: VT320, VT330, VT340, VT420, VT510, VT520, VT525
//  24:22  Comm3 route (VT520; VT340 printer)
//  25     VT340/VT330 mouse: off, PS/2 mouse (shown for those only)
//  27:26  reserved
//  29:28  persistence
//  31:30  glow
//  33:32  noise
//  35:34  glow noise
//  37:36  glass
//  38     roll band
//  40:39  edge ripple
//  41     invert
//  43:42  curvature
//  44     free (old edge fade bit; not reused)
//  46:45  line wobble
//  48:47  HV breathing
//  50:49  burn-in
//  51     network lines: dial-out / raw (greyed while vt-netd is absent)
//  53:52  vertical hold
//  54     HDR highlights: off, HLG
//  55     SDRAM check line on the MiSTer UART: off, on
//  57:56  border: CRT (default), off (text only), full
//  59:58  edge fade, round corners: off, low, mid, high
//  60     keyboard (LK201 family): LK201, LK401 (hidden for VT5xx)
//  62:61  VT320 flyback whine: off, low, mid, high (shown for the VT320 only)
//  63     keyboard lights on screen: off, on
//  122:121 aspect ratio
//  124:123 scale: 0 is SCALE_DFLT, 1 the other of Normal / V-Integer
`include "build_id.v"
// Default Scale: 0 Normal, 1 V-Integer
localparam SCALE_DFLT = 1'b0;
localparam CONF_STR = {
	"DEC_VT;UART38400:19200:9600:4800:2400:1200:300;",
	"F1,BIN,Load Firmware (this model);",
	"F2,BIN,Load LK201 ROM;",
	"S0,NVR,Mount NVR;",
	"-;",
	"O[21:19],Model,VT320,VT330,VT340,VT420,VT510,VT520,VT525;",
	"P1,CRT effects;",
	"H0O[9],VT340 monitor,Colour,Mono;",
	"H2O[25],Mouse,Off,PS/2 mouse;",
	"O[5],Variant,Worldwide,North American;",
	"H3O[60],Keyboard,LK201,LK401;",
	"O[63],Keyboard LEDs,Off,On;",
	"O[6],Esc key,F11,Ctrl-3;",
	"O[8:7],Fn key (F13-F20),Right Ctrl,Right Win,Off;",
	"O[15:13],Comm1 (host),MiSTer UART,USER port,Network (vt-netd),Loopback,Off;",
	"O[18:16],Comm2 (printer),Off,USER port,MiSTer UART,Network (vt-netd),Loopback;",
	"O[24:22],Comm3 (VT520/VT340 printer),Off,USER port,MiSTer UART,Network (vt-netd),Loopback;",
	"D1O[51],Network lines,Dial-out (Hayes),Raw (pty);",
	"O[11],DUART clock,3.6864 MHz,OSC/12 (-2%);",
	"O[55],SDRAM check on UART,Off,On;",
	"O[122:121],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"O[124:123],Scale,", SCALE_DFLT ? "V-Integer,Normal" : "Normal,V-Integer", ",Narrower HV-Integer,Wider HV-Integer;",
	"P1O[4:3],Phosphor,Amber,Green,White,White (P4);",
	"P1O[57:56],Border,CRT,Off,Full;",
	"P1O[29:28],Persistence,Off,Short,Medium,Long;",
	"P1O[41],Invert,Off,On;",
	"P1O[31:30],Glow,Off,Low,Mid,High;",
	"P1O[10],Glow style,Halo,Bloom;",
	"-;",
	"P1O[33:32],Noise,Off,Low,Mid,High;",
	"P1O[35:34],Glow noise,Off,Low,Mid,High;",
	"P1O[37:36],Glass,Off,Low,Mid,High;",
	"P1O[38],Roll band,Off,On;",
	"P1O[40:39],Edge ripple,Off,Low,Mid,High;",
	"P1O[43:42],Curvature,Off,Low,Mid,High;",
	"P1O[59:58],Edge fade,Off,Low,Mid,High;",
	"P1O[46:45],Line wobble,Off,Low,Mid,High;",
	"P1O[48:47],HV breathing,Off,Low,Mid,High;",
	"P1O[53:52],Vertical hold,Off,Rare,Occasional,Frequent;",
	"P1O[54],HDR highlights,Off,HLG;",
	"H4P1O[62:61],Flyback whine,Off,Low,Medium,High;",
	"P1-;",
	"P1O[50:49],Burn-in,Off,Low,Mid,High;",
	"P1S1,PGMBRN,Mount burn image;",
	"R[0],Reset;",
	"v,2;",
	"I,SDRAM check ok,SDRAM check bad: early,SDRAM check bad: late,SDRAM check bad: data;",
	"V,v",`BUILD_DATE
};

wire         forced_scandoubler;
wire  [1:0]  buttons;
wire [127:0] status;
wire  [10:0] ps2_key;
wire  [24:0] ps2_mouse;
wire         ioctl_download, ioctl_wr;
wire  [15:0] ioctl_index;
wire  [26:0] ioctl_addr;
wire   [7:0] ioctl_dout;
wire   [1:0] img_mounted;
wire         img_readonly;
wire  [63:0] img_size;
wire  [31:0] sd_lba[2];
wire   [1:0] sd_rd, sd_wr, sd_ack;
wire  [13:0] sd_buff_addr;
wire   [7:0] sd_buff_dout;
wire   [7:0] sd_buff_din[2];
wire         sd_buff_wr;

reg        chk_busy_q = 1'b0, chk_info_req = 1'b0;
reg  [7:0] chk_info = 8'd0;

wire         net_link;   // vt-netd answers (rtl/shell/serial)
wire         sys_rst_n, sd_ready, ld_wait;

// OSD model (numeric order) to internal code; the unused value 7 is the VT320
localparam logic [2:0] M_VT420 = 3'd0, M_VT320 = 3'd1, M_VT510 = 3'd2, M_VT520 = 3'd3, M_VT525 = 3'd4, M_VT340 = 3'd5, M_VT330 = 3'd6;
localparam logic [2:0] SD_VT340 = 3'd5;
function automatic logic [2:0] osd_model(input logic [2:0] v);
	case (v)
		3'd1:    return M_VT330;
		3'd2:    return M_VT340;
		3'd3:    return M_VT420;
		3'd4:    return M_VT510;
		3'd5:    return M_VT520;
		3'd6:    return M_VT525;
		default: return M_VT320;
	endcase
endfunction
wire [2:0] sel = osd_model(status[21:19]);
wire       sel_5xx = sel == M_VT510 || sel == M_VT520 || sel == M_VT525;

wire [2:0] usb_leds;

hps_io #(.CONF_STR(CONF_STR), .VDNUM(2), .F12KEYMOD(1)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),
	.forced_scandoubler(forced_scandoubler),
	.buttons(buttons),
	.status(status),
	.status_menumask({11'd0, sel != M_VT320, sel_5xx, sel != M_VT340 && sel != M_VT330, ~net_link, sel != M_VT340}),
	.info_req(chk_info_req),
	.info(chk_info),
	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),
	.ps2_kbd_led_use(3'b111),
	.ps2_kbd_led_status(usb_leds),
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(ld_wait | ~sd_ready | ~sys_rst_n),   // no download byte before the SDRAM is up
	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba),
	.sd_blk_cnt('{6'd0, 6'd0}),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din(sd_buff_din),
	.sd_buff_wr(sd_buff_wr)
);

///////////////////////   CLOCKS   ///////////////////////////////

wire clk_sys;
wire pll_locked;
pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys),
	.locked(pll_locked)
);

wire clk_ram, clk_ram_ck;
wire pll_ram_locked;
pll_ram pll_ram
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_ram),
	.outclk_1(clk_ram_ck),
	.locked(pll_ram_locked)
);

///////////////////////   RESET   ////////////////////////////////

// The NVR slot is reset only by PLL lock, so it sees mounts during resets.
reg [1:0] sys_rst_sync = 2'b11;
always @(posedge clk_sys or negedge pll_locked) begin
	if (!pll_locked) sys_rst_sync <= 2'b11;
	else sys_rst_sync <= {sys_rst_sync[0], 1'b0};
end
assign sys_rst_n = ~sys_rst_sync[1];
// SDRAM controller domain: reset (and power-up sequence) only at PLL lock
reg [1:0] ram_rst_sync = 2'b11;
always @(posedge clk_ram or negedge pll_ram_locked) begin
	if (!pll_ram_locked) ram_rst_sync <= 2'b11;
	else ram_rst_sync <= {ram_rst_sync[0], 1'b0};
end
wire ram_rst_n = ~ram_rst_sync[1];
wire nvr_hold;
// boot0.rom (index 0) firmware, boot1.rom (index 40h) keyboard ROMs, F1
// firmware, F2 LK201 ROM; boot2-3.rom are ignored
wire is_pack = ioctl_index[7:0] == 8'd0;
wire is_kpack = ioctl_index[7:0] == 8'h40;
wire is_f1   = ioctl_index[5:0] == 6'd1;
wire is_f2   = ioctl_index[5:0] == 6'd2;
wire rom_loading = ioctl_download && (is_pack || is_kpack || is_f1 || is_f2);
wire kr_busy;
wire chk_busy;
// Model: the OSD selection runs from the next reset.  Main sends the saved
// status with status[0] set and clears it after the boot ROMs, so the
// machine starts as the saved model.  Internal code = SDRAM model field: 0
// VT420, 1 VT320, 2 VT510, 3 VT520, 4 VT525, 5 VT340 and VT330 (same
// firmware; m330 sets the VT330 strap).
wire [2:0] model_sd = (sel == M_VT330) ? SD_VT340 : sel;
reg  [2:0] model_q = 3'd0;
reg        m330 = 1'b0;
// Terminal reset: RESET (asynchronous, synchronised here) and everything else
// that restarts the terminal; held while a firmware or NVR image loads.  The
// stretch bridges the clock between a download's end and the check's start.
// A keyboard ROM copy holds only the keyboard, as unplugging it would.
wire reset_s;
cdc_bit_sync u_reset_s (.dst_clk(clk_sys), .bit_in(RESET), .bit_out(reset_s));
reg rst_req = 1'b1;
always @(posedge clk_sys)
	rst_req <= reset_s | status[0] | buttons[1] | rom_loading | nvr_hold | chk_busy | ~sd_ready | ~sys_rst_n;
reg [2:0] rst_sync = 3'b111;
always @(posedge clk_sys) begin
	if (rst_req) rst_sync <= 3'b111;
	else rst_sync <= {rst_sync[1:0], 1'b0};
end
// the model is taken at reset release
always @(posedge clk_sys) if (rst_sync[2]) begin
	model_q <= model_sd;
	m330 <= sel == M_VT330;
end
// machine blocks: run only the selected one
wire m320 = model_q == 3'd1;
wire m520 = model_q == 3'd2 || model_q == 3'd3 || model_q == 3'd4;
wire kb_lk401 = status[60] && !m520;
wire m510 = model_q == 3'd2;
wire m525 = model_q == 3'd4;
wire m340 = model_q == SD_VT340;
wire core_rst_n = ~rst_sync[2];
wire vt_rst_n = core_rst_n;

///////////////////////   FIRMWARE LOAD   ////////////////////////

// boot0.rom holds every model's firmware in 512 KB parts, part n going to
// SDRAM model field n (VT420, VT320, VT510, VT520, VT525, VT340/VT330); the
// part 6 slot is unused.  boot1.rom holds the LK201 ROM at 0 and the LK401
// ROM at 1000h.  F1 writes the selected model's field, F2 the LK201 ROM.  The
// VT340 character ROM (offset 28000h) also goes to the bitmap, its CPU B ROM
// (10000h) to block RAM.  kb_sel picks the keyboard ROM image: 0 LK201, 1 LK401.
wire [2:0] ld_model = is_pack ? ioctl_addr[21:19] : model_sd;
wire       ld_fw = ioctl_wr && ((is_pack && ioctl_addr[26:22] == 5'd0 && ioctl_addr[21:19] <= SD_VT340) ||
                                (is_f1 && ioctl_addr[26:19] == 8'd0));
wire       ld_chr = ld_model == SD_VT340 && ioctl_addr[18:15] == 4'b0101;
wire       ld_kb = ioctl_wr && ((is_kpack && ioctl_addr[26:13] == 14'd0) || (is_f2 && ioctl_addr[26:12] == 15'd0));
wire       kb_sel = kb_lk401;
// end of a firmware download: starts the SDRAM self-check
wire       fw_dl = ioctl_download && (is_pack || is_f1);
reg        fw_dl_q = 1'b0;
always @(posedge clk_sys) fw_dl_q <= fw_dl;
wire       ld_done = fw_dl_q & ~fw_dl;
wire       kb_dl = ioctl_download && (is_kpack || is_f2);
reg        kb_dl_q = 1'b0;
always @(posedge clk_sys) kb_dl_q <= kb_dl;
wire       kb_done = kb_dl_q & ~kb_dl;
wire       kr_we;
wire [11:0] kr_addr;
wire  [7:0] kr_data;

///////////////////////   SDRAM   ////////////////////////////////

// Firmware lives in SDRAM, 4 MB per model field; the CPU reads it through
// its line cache.  The controller runs on clk_ram.
wire        m_req, m_ack, m_rvalid;
wire        chk_valid, chk_txd;
wire  [1:0] chk_code;
wire [14:0] m_addr;
wire [15:0] m_rdata;
wire        d_req, d_we, d_ack;
wire [19:0] d_addr;
wire  [7:0] d_wdata, d_rdata;
wire        bm_req, bm_we, bm_ack, bm_done, bm_wb_we;
wire [23:0] bm_addr;
wire  [7:0] bm_n;
wire  [6:0] bm_wb_a, bm_rb_a;
wire [35:0] bm_wb_d;
wire [31:0] bm_rb_q;

rom_sdram rom_sdram
(
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.ready(sd_ready),
	.clk_ram(clk_ram),
	.clk_ck(clk_ram_ck),
	.rst_ram_n(ram_rst_n),
	.ld_we(ld_fw),
	.ld_addr({ld_model, 3'b000, ioctl_addr[18:0]}),
	.ld_data(ioctl_dout),
	.ld_chr(ld_chr),
	.ld_wait(ld_wait),
	.ld_done(ld_done),
	.kb_we(ld_kb),
	.kb_addr(ioctl_addr[12:0]),
	.kb_data(ioctl_dout),
	.kb_done(kb_done),
	.kb_sel(kb_sel),
	.kr_busy(kr_busy),
	.kr_we(kr_we),
	.kr_addr(kr_addr),
	.kr_data(kr_data),
	.chk_busy(chk_busy),
	.chk_valid(chk_valid),
	.chk_code(chk_code),
	.chk_txd(chk_txd),
	.l_model(model_q),
	.l_req(m_req),
	.l_addr(m_addr),
	.l_ack(m_ack),
	.l_rvalid(m_rvalid),
	.l_rdata(m_rdata),
	.d_req(d_req),
	.d_we(d_we),
	.d_addr(d_addr),
	.d_wdata(d_wdata),
	.d_ack(d_ack),
	.d_rdata(d_rdata),
	.bm_req(bm_req),
	.bm_we(bm_we),
	.bm_addr(bm_addr),
	.bm_n(bm_n),
	.bm_ack(bm_ack),
	.bm_done(bm_done),
	.bm_wb_we(bm_wb_we),
	.bm_wb_a(bm_wb_a),
	.bm_wb_d(bm_wb_d),
	.bm_rb_a(bm_rb_a),
	.bm_rb_q(bm_rb_q),
	.SDRAM_CLK(SDRAM_CLK),
	.SDRAM_CKE(SDRAM_CKE),
	.SDRAM_A(SDRAM_A),
	.SDRAM_BA(SDRAM_BA),
	.SDRAM_DQ(SDRAM_DQ),
	.SDRAM_DQML(SDRAM_DQML),
	.SDRAM_DQMH(SDRAM_DQMH),
	.SDRAM_nCS(SDRAM_nCS),
	.SDRAM_nRAS(SDRAM_nRAS),
	.SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_nWE(SDRAM_nWE)
);

// OSD info line with the result once the check has finished;
// LED_DISK lit: the last firmware download read back wrong from SDRAM
assign LED_DISK = {1'b0, chk_valid && chk_code != 2'd0};
always @(posedge clk_sys) begin
	chk_busy_q <= chk_busy;
	chk_info_req <= chk_busy_q & ~chk_busy;
	if (chk_busy_q & ~chk_busy) chk_info <= {6'd0, chk_code} + 8'd1;
end

///////////////////////   TERMINAL   /////////////////////////////

wire        ce_pix, hs, vs, hblank, vblank, tall;
wire  [1:0] pix;
wire [23:0] m_rgb;
wire [143:0] kbd_matrix;
wire  [3:0] kbd_leds, kbd_beep;
wire  [2:0] pc_leds;
wire [15:0] snd5xx;
wire [10:0] nvr_addr;
wire  [2:0] nvr_lba;
wire        nvr_we, nvr_wrote;
wire  [7:0] nvr_wdata, nvr_rdata;
wire        host_txd, host_rts_n, host_dtr_n, aux_txd, aux_dtr_n;
wire        host_rxd, aux_rxd, host_cts_n, host_dsr_n, host_cd_n, aux_dsr_n;
wire  [6:0] host_fmt, aux_fmt, c3_fmt;
wire        c3_txd, c3_dtr_n, c3_rxd, c3_dsr_n;
wire [95:0] vt_geom;
wire  [2:0] vt_noscr;
wire [383:0] vt_sgeom;

vt_machines vt
(
	.clk(clk_sys),
	.rst_n(vt_rst_n),
	.m320(m320),
	.m520(m520),
	.m525(m525),
	.m510(m510),
	.m340(m340),
	.m330(m330),
	.bm_req(bm_req),
	.bm_we(bm_we),
	.bm_addr(bm_addr),
	.bm_n(bm_n),
	.bm_ack(bm_ack),
	.bm_done(bm_done),
	.bm_wb_we(bm_wb_we),
	.bm_wb_a(bm_wb_a),
	.bm_wb_d(bm_wb_d),
	.bm_rb_a(bm_rb_a),
	.bm_rb_q(bm_rb_q),
	.d_req(d_req),
	.d_we(d_we),
	.d_addr(d_addr),
	.d_wdata(d_wdata),
	.d_ack(d_ack),
	.d_rdata(d_rdata),
	.m_req(m_req),
	.m_addr(m_addr),
	.m_ack(m_ack),
	.m_rvalid(m_rvalid),
	.m_rdata(m_rdata),
	.krom_we(kr_we),
	.krom_addr(kr_addr),
	.krom_data(kr_data),
	.brom_we(ld_fw && ld_model == SD_VT340 && ioctl_addr[18:15] == 4'b0010),
	.brom_addr(ioctl_addr[14:0]),
	.brom_data(ioctl_dout),
	.cfg_ww(~status[5]),
	.cfg_x1_exact(~status[11]),
	.cfg_mono(status[9]),
	.ce_pix(ce_pix),
	.pix(pix),
	.rgb(m_rgb),
	.hs(hs),
	.vs(vs),
	.hblank(hblank),
	.vblank(vblank),
	.tall(tall),
	.host_rxd(host_rxd),
	.host_txd(host_txd),
	.host_cts_n(host_cts_n),
	.host_dsr_n(host_dsr_n),
	.host_cd_n(host_cd_n),
	.host_rts_n(host_rts_n),
	.host_dtr_n(host_dtr_n),
	.aux_rxd(aux_rxd),
	.aux_txd(aux_txd),
	.aux_dsr_n(aux_dsr_n),
	.aux_dtr_n(aux_dtr_n),
	.c3_rxd(c3_rxd),
	.c3_txd(c3_txd),
	.c3_dsr_n(c3_dsr_n),
	.c3_dtr_n(c3_dtr_n),
	.host_fmt(host_fmt),
	.aux_fmt(aux_fmt),
	.c3_fmt(c3_fmt),
	.geom(vt_geom),
	.noscr(vt_noscr),
	.sgeom(vt_sgeom),
	.kbd_matrix(kbd_matrix),
	.kbd_lk401(kb_lk401),
	.kbd_hold(kr_busy),
	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),
	.mouse_en(status[25]),
	.kbd_leds(kbd_leds),
	.pc_leds(pc_leds),
	.kbd_beep(kbd_beep),
	.snd5xx(snd5xx),
	.nvr_addr(nvr_addr),
	.nvr_we(nvr_we),
	.nvr_wdata(nvr_wdata),
	.nvr_rdata(nvr_rdata),
	.nvr_wrote(nvr_wrote),
	.dbg_fetch(),
	.dbg_pc(),
	.dbg_late(),
	.dbg_hold(),
	.dbg_hit(),
	.dbg_miss()
);

ps2_lk201 kbd
(
	.clk(clk_sys),
	.rst_n(core_rst_n),
	.ps2_key(ps2_key),
	.osd_open(OSD_STATUS),
	.esc_ctrl3(status[6]),
	.fn_sel(status[8:7] == 2'd0 ? 2'd1 : status[8:7] == 2'd1 ? 2'd2 : 2'd0),
	.lk401(kb_lk401),
	.matrix(kbd_matrix)
);

assign sd_lba[0] = {29'd0, nvr_lba};
nvr_sd nvr_sd
(
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.img_mounted(img_mounted[0]),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_rd(sd_rd[0]),
	.sd_wr(sd_wr[0]),
	.sd_ack(sd_ack[0]),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_wr(sd_buff_wr),
	.sd_buff_din(sd_buff_din[0]),
	.osd_open(OSD_STATUS),
	.big(m520),
	.n512(m340),
	.model(model_q),
	.lba(nvr_lba),
	.nvr_addr(nvr_addr),
	.nvr_we(nvr_we),
	.nvr_wdata(nvr_wdata),
	.nvr_rdata(nvr_rdata),
	.nvr_wrote(nvr_wrote),
	.hold(nvr_hold)
);

// Burn-in image (S1), read-only: streamed into the CRT stage's DDR3 area
wire        bl_start, bl_clr, bl_sec_req, bl_sec_done;
wire  [5:0] bl_sb_ra;
wire [31:0] bl_sb_q;
assign sd_wr[1] = 1'b0;
assign sd_buff_din[1] = 8'd0;
crt_burnld crt_burnld
(
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.img_mounted(img_mounted[1]),
	.img_size(img_size),
	.sd_rd(sd_rd[1]),
	.sd_lba(sd_lba[1]),
	.sd_ack(sd_ack[1]),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_wr(sd_buff_wr),
	.bl_start(bl_start),
	.bl_clr(bl_clr),
	.sec_req(bl_sec_req),
	.sec_done(bl_sec_done),
	.sb_ra(bl_sb_ra),
	.sb_q(bl_sb_q)
);

///////////////////////   SERIAL   ///////////////////////////////

// Comm1 = DUART A, Comm2 (printer) = DUART B, Comm3 (VT520; the VT340's
// printer port), each routed per the OSD
// (rtl/shell/port_router.sv: MiSTer UART, USER port, Network (vt-netd) over
// DDR3, DEC loopback, off).  The SDRAM check line also goes out on the
// MiSTer UART TXD.
wire [2:0] c1_osd = status[15:13], c2_osd = status[18:16];
wire [2:0] c1_mode = (c1_osd > 3'd4) ? 3'd4 : c1_osd;
function automatic [2:0] aux_mode(input [2:0] o);   // Off, USER, UART, Net, Loop
	aux_mode = (o == 3'd1) ? 3'd1 : (o == 3'd2) ? 3'd0 : (o == 3'd3) ? 3'd2 : (o == 3'd4) ? 3'd3 : 3'd4;
endfunction
wire [2:0] c2_mode = aux_mode(c2_osd);
wire [2:0] c3_mode = (m520 || m340) ? aux_mode(status[24:22]) : 3'd4;
wire [6:0] user_in_s;
wire       uart_rxd_s, uart_cts_s, uart_dsr_s;
genvar i;
generate
for (i = 0; i < 7; i++) begin : g_user_sync
	cdc_bit_sync u_s (.dst_clk(clk_sys), .bit_in(USER_IN[i]), .bit_out(user_in_s[i]));
end
endgenerate
cdc_bit_sync u_rxd_s (.dst_clk(clk_sys), .bit_in(UART_RXD), .bit_out(uart_rxd_s));
cdc_bit_sync u_cts_s (.dst_clk(clk_sys), .bit_in(UART_CTS), .bit_out(uart_cts_s));
cdc_bit_sync u_dsr_s (.dst_clk(clk_sys), .bit_in(UART_DSR), .bit_out(uart_dsr_s));

wire       uart_txd;
wire [2:0] t_ri_n;
wire [1:0] open_cts_n, open_dcd_n;   // Comm2/Comm3 have no CTS or DCD input
assign DDRAM_CLK = clk_sys;
// DDRAM: vt-net ring and the persistence levels
wire        net_busy, net_dout_ready, net_rd, net_we, crt_busy, crt_dout_ready, crt_rd, crt_we;
wire  [7:0] net_burstcnt, net_be, crt_burstcnt, crt_be;
wire [28:0] net_addr, crt_addr;
wire [63:0] net_din, crt_din;
wire        fx_busy, fx_dout_ready, fx_rd, fx_we, vh_busy, vh_dout_ready, vh_rd, vh_we;
wire  [7:0] fx_burstcnt, fx_be, vh_burstcnt, vh_be;
wire [28:0] fx_addr, vh_addr;
wire [63:0] fx_din, vh_din;
ddr3_arb ddr3_arb
(
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.a_rd(net_rd), .a_we(net_we), .a_addr(net_addr), .a_burstcnt(net_burstcnt), .a_din(net_din), .a_be(net_be),
	.a_busy(net_busy), .a_dout_ready(net_dout_ready),
	.b_rd(fx_rd), .b_we(fx_we), .b_addr(fx_addr), .b_burstcnt(fx_burstcnt), .b_din(fx_din), .b_be(fx_be),
	.b_busy(fx_busy), .b_dout_ready(fx_dout_ready),
	.ddr_busy(DDRAM_BUSY), .ddr_dout_ready(DDRAM_DOUT_READY),
	.ddr_rd(DDRAM_RD), .ddr_we(DDRAM_WE), .ddr_addr(DDRAM_ADDR), .ddr_burstcnt(DDRAM_BURSTCNT), .ddr_din(DDRAM_DIN), .ddr_be(DDRAM_BE)
);
// the persistence levels and the vertical hold's frames share master B
ddr3_arb crt_arb
(
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.a_rd(crt_rd), .a_we(crt_we), .a_addr(crt_addr), .a_burstcnt(crt_burstcnt), .a_din(crt_din), .a_be(crt_be),
	.a_busy(crt_busy), .a_dout_ready(crt_dout_ready),
	.b_rd(vh_rd), .b_we(vh_we), .b_addr(vh_addr), .b_burstcnt(vh_burstcnt), .b_din(vh_din), .b_be(vh_be),
	.b_busy(vh_busy), .b_dout_ready(vh_dout_ready),
	.ddr_busy(fx_busy), .ddr_dout_ready(fx_dout_ready),
	.ddr_rd(fx_rd), .ddr_we(fx_we), .ddr_addr(fx_addr), .ddr_burstcnt(fx_burstcnt), .ddr_din(fx_din), .ddr_be(fx_be)
);
vt_ports #(.NP(3)) ports
(
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.hold(~vt_rst_n),
	.mode({c3_mode, c2_mode, c1_mode}),
	.t_txd({c3_txd, aux_txd, host_txd}),
	.t_rts_n({2'b11, host_rts_n}),
	.t_dtr_n({c3_dtr_n, aux_dtr_n, host_dtr_n}),
	.t_fmt({c3_fmt, aux_fmt, host_fmt}),
	.t_rxd({c3_rxd, aux_rxd, host_rxd}),
	.t_cts_n({open_cts_n, host_cts_n}),
	.t_dsr_n({c3_dsr_n, aux_dsr_n, host_dsr_n}),
	.t_dcd_n({open_dcd_n, host_cd_n}),
	.t_ri_n(t_ri_n),
	.u_rxd(uart_rxd_s),
	.u_cts_n(uart_cts_s),
	.u_dsr_n(uart_dsr_s),
	.u_txd(uart_txd),
	.u_rts_n(UART_RTS),
	.u_dtr_n(UART_DTR),
	.user_in(user_in_s),
	.user_out(USER_OUT),
	.model_name(m525 ? 64'h0000_0035_3235_5456 : m510 ? 64'h0000_0030_3135_5456 : m520 ? 64'h0000_0030_3235_5456 :
	            m320 ? 64'h0000_0030_3233_5456 : m330 ? 64'h0000_0030_3333_5456 : m340 ? 64'h0000_0030_3433_5456 :
	            64'h0000_0030_3234_5456),   // "VT525" / "VT510" / "VT520" / "VT320" / "VT330" / "VT340" / "VT420"
	.nports((m520 || m340) ? 3'd3 : 3'd2),
	.net_raw(status[51]),
	.geom(vt_geom),
	.noscr(vt_noscr),
	.sgeom(vt_sgeom),
	.net_link(net_link),
	.ddr_busy(net_busy),
	.ddr_burstcnt(net_burstcnt),
	.ddr_addr(net_addr),
	.ddr_dout(DDRAM_DOUT),
	.ddr_dout_ready(net_dout_ready),
	.ddr_rd(net_rd),
	.ddr_din(net_din),
	.ddr_be(net_be),
	.ddr_we(net_we)
);
assign UART_TXD = uart_txd & (chk_txd | ~status[55]);

///////////////////////   VIDEO   ////////////////////////////////

// Border: the active picture is the tube's visible window around the text,
// black outside the text; invert also happens here, on the text only
wire  [2:0] rast = m320 ? 3'd1 : m340 ? 3'd2 : m510 ? (tall ? 3'd5 : 3'd4) : m520 ? 3'd3 : 3'd0;
wire  [1:0] w_pix;
wire [23:0] w_rgb;
wire        w_de, w_txt;
crt_window crt_window (
	.clk(clk_sys),
	.ce(ce_pix),
	.mode(status[57:56] == 2'd0 ? 2'd1 : status[57:56] == 2'd1 ? 2'd0 : status[57:56]),
	.rast(rast),
	.invert(status[41]),
	.colour((m340 || m525) && !m330),
	.grey(m330),
	.pix(pix),
	.rgb(m_rgb),
	.hs(hs),
	.vs(vs),
	.hblank(hblank),
	.vblank(vblank),
	.pix_o(w_pix),
	.rgb_o(w_rgb),
	.de_o(w_de),
	.txt_o(w_txt)
);

// Vertical hold: during an event the picture comes from the frame stored in DDR3
wire  [1:0] vh_pix;
wire [23:0] vh_rgb;
crt_vhold crt_vhold (
	.clk(clk_sys),
	.rst_n(sys_rst_n),
	.ce(ce_pix),
	.hold(status[53:52]),
	.force_ev(1'b0),
	.colour((m340 || m525) && !m330),
	.grey(m330),
	.pix(w_pix),
	.rgb(w_rgb),
	.hs(hs),
	.vs(vs),
	.de(w_de),
	.pix_o(vh_pix),
	.rgb_o(vh_rgb),
	.ddr_busy(vh_busy),
	.ddr_dout(DDRAM_DOUT),
	.ddr_dout_ready(vh_dout_ready),
	.ddr_rd(vh_rd),
	.ddr_we(vh_we),
	.ddr_addr(vh_addr),
	.ddr_burstcnt(vh_burstcnt),
	.ddr_din(vh_din),
	.ddr_be(vh_be)
);

// CRT look: phosphor tint for the mono models (the VT330's grey level n in
// m_rgb[23:22]), RGB for the colour models, glow
wire [23:0] rgb;
wire        hs_q, vs_q, de_q;
crt_fx crt_fx (
	.clk(clk_sys),
	.ce(ce_pix),
	.colour((m340 || m525) && !m330),
	.grey(m330),
	.phos(status[4:3]),
	.glow(status[31:30]),
	.halo(~status[10]),
	.wide(m320),
	.pix(vh_pix),
	.rgb(vh_rgb),
	.hs(hs),
	.vs(vs),
	.de(w_de),
	.txt(w_txt),
	.noise(status[33:32]),
	.gnoise(status[35:34]),
	.glass(status[37:36]),
	.band(status[38]),
	.ripple(status[40:39]),
	.rst_n(sys_rst_n),
	.persist(status[29:28]),
	.invert(1'b0),
	.burn(status[50:49]),
	.bl_start(bl_start),
	.bl_clr(bl_clr),
	.sec_req(bl_sec_req),
	.sec_done(bl_sec_done),
	.sb_ra(bl_sb_ra),
	.sb_q(bl_sb_q),
	.ddr_busy(crt_busy),
	.ddr_dout(DDRAM_DOUT),
	.ddr_dout_ready(crt_dout_ready),
	.ddr_rd(crt_rd),
	.ddr_we(crt_we),
	.ddr_addr(crt_addr),
	.ddr_burstcnt(crt_burstcnt),
	.ddr_din(crt_din),
	.ddr_be(crt_be),
	.curve(status[43:42]),
	.efade(status[59:58]),
	.wobble(status[46:45]),
	.breath(status[48:47]),
	.hdr(status[54]),
	.rgb_o(rgb),
	.hs_o(hs_q),
	.vs_o(vs_q),
	.de_o(de_q)
);

// Keyboard lights over the picture: LK, or PC for the VT5xx
wire hb_o, vs_o;
lk_led_ovl lk_led_ovl (
	.clk(clk_sys),
	.ce_pix(ce_pix),
	.en(status[63]),
	.pc(m520),
	.leds(m520 ? {1'b0, pc_leds} : kbd_leds),
	.r(rgb[23:16]),
	.g(rgb[15:8]),
	.b(rgb[7:0]),
	.hs(hs_q),
	.vs(vs_q),
	.hblank(~de_q),
	.vblank(1'b0),
	.r_o(VGA_R),
	.g_o(VGA_G),
	.b_o(VGA_B),
	.hs_o(VGA_HS),
	.vs_o(vs_o),
	.hblank_o(hb_o),
	.vblank_o()
);
assign VGA_VS = vs_o;

assign CLK_VIDEO = clk_sys;
assign CE_PIXEL  = ce_pix;

// Aspect: the physical shape of the active picture (text area or window);
// Full Screen, [ARC1], [ARC2] and the integer scales as on other cores
wire [11:0] arx, ary;
crt_aspect crt_aspect (
	.clk(clk_sys),
	.ce(ce_pix),
	.rast(rast),
	.grey(m330),
	.de(de_q),
	.vs(vs_q),
	.arx(arx),
	.ary(ary)
);
wire [1:0] ar = status[122:121];
video_freak video_freak (
	.CLK_VIDEO(clk_sys),
	.CE_PIXEL(ce_pix),
	.VGA_VS(vs_o),
	.HDMI_WIDTH(HDMI_WIDTH),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE(VGA_DE),
	.VIDEO_ARX(VIDEO_ARX),
	.VIDEO_ARY(VIDEO_ARY),
	.VGA_DE_IN(~hb_o),
	.ARX((ar == 2'd0) ? arx : {10'd0, ar - 2'd1}),
	.ARY((ar == 2'd0) ? ary : 12'd0),
	.CROP_SIZE(12'd0),
	.CROP_OFF(5'd0),
	.SCALE({1'b0, status[124:123] ^ {1'b0, SCALE_DFLT & ~status[124]}})
);

///////////////////////   AUDIO   ////////////////////////////////

// LK201 beeper: a 2 kHz square wave while P2.3 is low, volume 15 - P2[3:0]
reg [15:0] tone_cnt;
reg        tone;
always @(posedge clk_sys) begin
	if (tone_cnt == 16'd21666) begin tone_cnt <= 16'd0; tone <= ~tone; end
	else tone_cnt <= tone_cnt + 16'd1;
end
wire [3:0] vol = 4'hF - kbd_beep;
reg [15:0] snd;
// VT510/VT520/VT525: the gate array's tone generator (the LK201 is idle)
wire [15:0] snd_t = m520 ? snd5xx : kbd_beep[3] ? 16'd0 : (tone ? {1'b0, vol, 11'd0} : -{1'b0, vol, 11'd0});
// VT320 flyback whine, added with saturation
wire signed [15:0] whine;
crt_whine crt_whine (
	.clk(clk_sys),
	.rst_n(vt_rst_n),
	.en(m320),
	.level(status[62:61]),
	.ce(ce_pix),
	.hs(hs),
	.snd(whine)
);
wire [16:0] snd_sum = {snd_t[15], snd_t} + {whine[15], whine};
always @(posedge clk_sys) snd <= (snd_sum[16] != snd_sum[15]) ? {snd_sum[16], {15{~snd_sum[16]}}} : snd_sum[15:0];
assign AUDIO_S = 1;
assign AUDIO_L = snd;
assign AUDIO_R = snd;
assign AUDIO_MIX = 0;

assign LED_USER = 0;
// USB keyboard {Scroll, Num, Caps}: LK Hold Screen, Compose, Lock
assign usb_leds = m520 ? pc_leds : {kbd_leds[3], kbd_leds[1], kbd_leds[2]};

endmodule
