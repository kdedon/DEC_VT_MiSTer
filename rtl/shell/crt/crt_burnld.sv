// Burn-in image from an S slot, read-only.  The file is one byte per
// pixel, row-major at the model's active size, each line padded to a
// multiple of 8 bytes; the top nibble is the burn (0..15).  A file starting "P5" is a PGM whose header fills sector 0
// exactly; that sector is skipped.  Sectors past the end of the file read
// as zeros.
//
// Mount (size > 0): bl_start; unmount: bl_clr.  Each sec_req fetches the
// next sector into a 64 x 32 buffer (eight nibbles per word), sec_done when
// it is complete; crt_persist reads it through sb_ra / sb_q (registered,
// one clock).  sd_rd is a level held until sd_ack rises.  A mount during a
// sector transfer lets the transfer finish without sec_done.
`default_nettype none

module crt_burnld (
	input  wire         clk,
	input  wire         rst_n,
	input  wire         img_mounted,
	input  wire  [63:0] img_size,
	output logic        sd_rd,
	output logic [31:0] sd_lba,
	input  wire         sd_ack,
	/* verilator lint_off UNUSEDSIGNAL */
	input  wire  [13:0] sd_buff_addr,
	/* verilator lint_on UNUSEDSIGNAL */
	input  wire  [7:0]  sd_buff_dout,
	input  wire         sd_buff_wr,

	output logic        bl_start,
	output logic        bl_clr,
	input  wire         sec_req,
	output logic        sec_done,
	input  wire  [5:0]  sb_ra,
	output logic [31:0] sb_q
);

	// Justification: (reg-a) sector buffer, written per eight bytes
	(* ramstyle = "no_rw_check, MLAB" *) logic [31:0] sbuf [64];
	logic        sb_we, zero;
	logic [5:0]  sb_wa;
	logic [31:0] acc;
	always_ff @(posedge clk) begin
		if (sb_we) sbuf[sb_wa] <= acc;
		sb_q <= zero ? 32'd0 : sbuf[sb_ra];
	end

	wire wr = sd_buff_wr && sd_ack;
	always_ff @(posedge clk) begin
		sb_we <= wr && sd_buff_addr[2:0] == 3'd7;
		sb_wa <= sd_buff_addr[8:3];
		if (wr) acc[sd_buff_addr[2:0]*4 +: 4] <= sd_buff_dout[7:4];
	end

	// Justification: (reg-a) file and transfer state
	logic [22:0] nsec;                   // sectors in the file
	logic        first, pgm, ack_q, busy, stale, pend;
	always_ff @(posedge clk) begin
		if (wr && sd_buff_addr[8:1] == 8'd0)
			pgm <= sd_buff_addr[0] ? pgm && sd_buff_dout == 8'h35 : sd_buff_dout == 8'h50;
	end

	wire ack_rise = sd_ack && !ack_q;
	wire ack_fall = !sd_ack && ack_q;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			sd_rd <= 1'b0; busy <= 1'b0; stale <= 1'b0; pend <= 1'b0; ack_q <= 1'b0; zero <= 1'b0;
			bl_start <= 1'b0; bl_clr <= 1'b0; sec_done <= 1'b0; nsec <= 23'd0; sd_lba <= 32'd0; first <= 1'b0;
		end else begin
			ack_q <= sd_ack;
			bl_start <= 1'b0; bl_clr <= 1'b0; sec_done <= 1'b0;
			if (sec_req) pend <= 1'b1;
			if (ack_rise) sd_rd <= 1'b0;
			if (img_mounted) begin
				nsec   <= img_size[31:9] + {22'd0, img_size[8:0] != 9'd0};
				sd_lba <= 32'd0;
				first  <= 1'b1;
				pend   <= 1'b0;
				stale  <= busy;
				if (img_size != 64'd0) bl_start <= 1'b1;
				else bl_clr <= 1'b1;
			end else if (busy) begin
				if (ack_fall) begin
					if (!stale) begin
						sd_lba <= sd_lba + 32'd1;
						first  <= 1'b0;
					end
					if (first && pgm && !stale) sd_rd <= 1'b1;   // header sector: read the next one
					else begin
						busy <= 1'b0;
						sec_done <= !stale;
						stale <= 1'b0;
					end
				end
			end else if (pend) begin
				pend <= 1'b0;
				if (sd_lba[22:0] < nsec && sd_lba[31:23] == 9'd0) begin
					zero <= 1'b0; sd_rd <= 1'b1; busy <= 1'b1;
				end else begin
					zero <= 1'b1; sec_done <= 1'b1;
				end
			end
		end
	end

endmodule
