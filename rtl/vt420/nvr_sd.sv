// NVR image on an S-slot: sector 0 holds the 128-byte EEPROM (rest 0xFF),
// or with n512 the whole sector a 512-byte one, or with big sectors 0-3 a
// 2 KB EEPROM.
// A 1024 or 2560-byte file carries one more sector, a tag: "DECVTNVR" and
// the layout code (model) it was made for.  A mount reads the tag first and
// loads the image only when the code matches the running model; a shorter
// file is taken as made for the model running at mount (if its size fits).
// A model change re-runs that check, so a file never loads into, or saves
// from, another model's EEPROM.
// A loaded image's programmed cell marks it dirty, and SAVE_CLKS clocks
// without further writes (or opening the OSD) write it back once the slot
// is idle, unless read-only.
// sd_rd/sd_wr are levels held until the slot's ack rises.
// hold keeps the terminal in reset while a mounted image loads, and after
// reset until the first load ends or BOOT_CLKS pass with nothing mounted.
// rst_n must not follow terminal resets, or a mount during one is lost.
`default_nettype none

module nvr_sd #(
	parameter int SAVE_CLKS = 86666667,       // 1 s
	parameter int BOOT_CLKS = 260000000       // 3 s
) (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        img_mounted,
	input  logic        img_readonly,
	input  logic [63:0] img_size,
	output logic        sd_rd,
	output logic        sd_wr,
	input  logic        sd_ack,
	input  logic [13:0] sd_buff_addr,
	input  logic [7:0]  sd_buff_dout,
	input  logic        sd_buff_wr,
	output logic [7:0]  sd_buff_din,
	input  logic        osd_open,
	input  logic        big,
	input  logic        n512,
	input  logic [2:0]  model,
	output logic [2:0]  lba,

	output logic [10:0] nvr_addr,
	output logic        nvr_we,
	output logic [7:0]  nvr_wdata,
	input  logic [7:0]  nvr_rdata,
	input  logic        nvr_wrote,
	output logic        hold
);

	localparam logic [63:0] MAGIC = "DECVTNVR";
	logic mounted, ro, dirty, due, ack_q, osd_q;
	logic sd_rd_phase;
	logic [26:0] quiet;
	logic [1:0] sect;
	// tag_rd: the read in flight is the tag; fok/fmodel: what it allows
	logic tag_rd, tag_ok, fok, pend, ld;
	logic [2:0] fmodel, lmodel, tlba;
	wire ack_fall = !sd_ack && ack_q;
	wire more = big && sect != 2'd3;      // another sector of this transfer
	wire rd_more = ack_fall && sd_rd_phase && !tag_rd && more;
	wire wr_more = ack_fall && !sd_rd_phase && more;
	wire tag_done = ack_fall && sd_rd_phase && tag_rd;
	wire idle = !sd_rd && !sd_wr && !sd_ack && !ack_q;
	wire has_tag = img_size == 64'd1024 || img_size == 64'd2560;
	wire mchg = mounted && !img_mounted && !pend && !tag_rd && model != lmodel;
	wire decide = pend && idle && !img_mounted;
	wire match = fok && fmodel == model;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			mounted <= 1'b0; ro <= 1'b1; dirty <= 1'b0; due <= 1'b0; sd_rd <= 1'b0; sd_wr <= 1'b0; ack_q <= 1'b0;
			quiet <= 27'd0; osd_q <= 1'b0; sect <= 2'd0;
			tag_rd <= 1'b0; tag_ok <= 1'b0; fok <= 1'b0; pend <= 1'b0; ld <= 1'b0;
			fmodel <= 3'd0; lmodel <= 3'd0; tlba <= 3'd0;
		end else begin
			ack_q <= sd_ack;
			osd_q <= osd_open;
			if (img_mounted) begin
				mounted <= img_size != 64'd0;
				ro <= img_readonly;
				dirty <= 1'b0;
				due <= 1'b0;
				ld <= 1'b0;
				tag_rd <= img_size != 64'd0 && has_tag;
				tag_ok <= 1'b1;
				sd_rd <= img_size != 64'd0 && has_tag;
				tlba <= img_size[11:9] - 3'd1;
				pend <= img_size != 64'd0 && !has_tag;
				fmodel <= model;
				fok <= (img_size[63:11] != 53'd0) == big;
			end
			// tag bytes 0-7 = MAGIC, byte 8 = model
			if (sd_ack && tag_rd && sd_buff_wr) begin
				if (sd_buff_addr[13:3] == 11'd0 && sd_buff_dout != MAGIC[6'd63 - {sd_buff_addr[2:0], 3'd0} -: 8])
					tag_ok <= 1'b0;
				if (sd_buff_addr == 14'd8) begin
					fmodel <= sd_buff_dout[2:0];
					if (sd_buff_dout[7:3] != 5'd0) tag_ok <= 1'b0;
				end
			end
			if (tag_done) begin tag_rd <= 1'b0; fok <= tag_ok; pend <= 1'b1; end
			if (mchg) pend <= 1'b1;
			if (sd_ack && !ack_q) begin sd_rd <= 1'b0; sd_wr <= 1'b0; end
			if (rd_more) begin sd_rd <= 1'b1; sect <= sect + 2'd1; end
			if (wr_more) begin sd_wr <= 1'b1; sect <= sect + 2'd1; end
			if (nvr_wrote) begin dirty <= 1'b1; due <= 1'b0; quiet <= 27'(SAVE_CLKS); end
			else begin
				if (quiet != 27'd0) quiet <= quiet - 27'd1;
				// a save waits here while the slot is busy
				if (dirty && ((quiet == 27'd1) || (osd_open && !osd_q))) due <= 1'b1;
			end
			if (decide) begin
				pend <= 1'b0;
				lmodel <= model;
				ld <= match;
				dirty <= 1'b0;
				due <= 1'b0;
				sd_rd <= match;
				sect <= 2'd0;
			end else if (due && dirty && ld && model == lmodel && !ro && idle && !nvr_wrote) begin
				sd_wr <= 1'b1;
				sect <= 2'd0;
				dirty <= 1'b0;
				due <= 1'b0;
			end
		end
	end
	assign lba = tag_rd ? tlba : {1'b0, sect};

	// one port into the EEPROM array: sector reads write it, writes read it
	wire in_img = (big || n512) ? sd_buff_addr[13:9] == 5'd0 : sd_buff_addr[13:7] == 7'd0;
	assign nvr_addr = (big || n512) ? {sect, sd_buff_addr[8:0]} : {4'd0, sd_buff_addr[6:0]};
	assign nvr_we = sd_ack && sd_rd_phase && !tag_rd && sd_buff_wr && in_img;
	assign nvr_wdata = sd_buff_dout;
	assign sd_buff_din = in_img ? nvr_rdata : 8'hFF;

	// a load ends when its last read's ack falls, or when the check refuses it
	localparam int BW = $clog2(BOOT_CLKS + 1);
	logic [BW-1:0] boot_cnt;
	logic loading;
	wire rd_done = ack_fall && sd_rd_phase && !tag_rd && !more;
	wire ld_end = (rd_done && !pend) || (decide && !match);
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			boot_cnt <= BW'(BOOT_CLKS); loading <= 1'b0; hold <= 1'b1;
		end else begin
			if (ld_end) boot_cnt <= '0;
			else if (boot_cnt != '0) boot_cnt <= boot_cnt - 1'b1;
			if (img_mounted) loading <= img_size != 64'd0;
			else if (mchg) loading <= 1'b1;
			else if (ld_end) loading <= 1'b0;
			hold <= loading || boot_cnt != '0;
		end
	end

	// remember which transfer the ack belongs to
	always_ff @(posedge clk) begin
		if (!rst_n) sd_rd_phase <= 1'b0;
		else if (sd_ack && !ack_q) sd_rd_phase <= sd_rd;
	end

endmodule
