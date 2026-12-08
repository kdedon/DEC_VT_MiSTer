// VT340 bitmap memory: the Adder's group port and the scan-out's row port
// on the SDRAM bitmap port.  GPL-3.0-or-later.
//
// Group {y[12:0], g[6:0]} (4 planes x 8 pixels, plane p in bits 8p+7:8p) is
// the word pair BASE + {y, g, 0}: word 0 = planes 1:0, word 1 = planes 3:2;
// a row is 256 words, two rows per SDRAM row.
// Scan-out: a request for a group of a row not yet fetched reads the whole
// row in one burst; the row's groups are then served from the read buffer,
// one per clock, and no Adder access starts until group 127 has gone.
// Adder writes are posted: acked once in the write buffer, collected while
// they continue one row in ascending groups (up to the row end), written as
// one burst before any other write, any read of that row, or a full buffer.
// Adder reads fetch the aligned block of 8 groups and serve the block from
// the read buffer until a write to that row or another fetch.
// Both ports: req held with the address (and data) until ack (one clock),
// read data valid with ack.
`default_nettype none

module vt340_bmem #(
	parameter logic [23:0] BASE = 24'h080000   // word address
) (
	input  logic        clk,
	input  logic        rst_n,

	input  logic        bm_req,
	input  logic        bm_we,
	input  logic [19:0] bm_addr,
	input  logic [31:0] bm_wdata,
	output logic [31:0] bm_rdata,
	output logic        bm_ack,

	input  logic        vid_req,
	input  logic [19:0] vid_addr,
	output logic [31:0] vid_rdata,
	output logic        vid_ack,

	output logic        s_req,
	output logic        s_we,
	output logic [23:0] s_addr,
	output logic [7:0]  s_n,
	input  logic        s_ack,
	input  logic        s_done,
	output logic        s_wb_we,
	output logic [6:0]  s_wb_a,
	output logic [35:0] s_wb_d,
	output logic [6:0]  s_rb_a,
	input  logic [31:0] s_rb_q
);
	typedef enum logic [2:0] { MIdle, MRow, MServe, MFlush, MBlk, MARd, MAck } mst_e;
	// Justification: (reg-a) FSM; scan-out row; read block; posted writes
	mst_e        st;
	logic [12:0] lrow, rrow, wrow;
	logic        lval, lbusy, rval;
	logic [3:0]  rblk;
	logic [6:0]  wg0, wn;            // first group, count - 1
	logic        wpend;

	wire [12:0] a_row  = bm_addr[19:7];
	wire [6:0]  a_g    = bm_addr[6:0];
	wire        row_hit = lval && vid_addr[19:7] == lrow;
	wire        blk_hit = rval && a_row == rrow && a_g[6:3] == rblk;
	// a posted write may join the pending run
	wire        w_join = wpend && a_row == wrow && {1'b0, a_g} == {1'b0, wg0} + {1'b0, wn} + 8'd1;
	wire        w_same = wpend && a_row == wrow && a_g == wg0 + wn;
	// the pending run must go before this access
	wire        v_flush = wpend && vid_addr[19:7] == wrow;
	wire        a_flush = wpend && (bm_we ? !(w_join || w_same) : a_row == wrow);

	assign bm_rdata  = s_rb_q;
	assign vid_rdata = s_rb_q;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			st <= MIdle; lval <= 1'b0; lbusy <= 1'b0; rval <= 1'b0; wpend <= 1'b0;
			s_req <= 1'b0; s_we <= 1'b0; s_wb_we <= 1'b0; bm_ack <= 1'b0; vid_ack <= 1'b0;
			s_rb_a <= 7'd0; s_wb_a <= 7'd0; s_wb_d <= 36'd0; s_addr <= 24'd0; s_n <= 8'd0;
			lrow <= 13'd0; rrow <= 13'd0; wrow <= 13'd0; rblk <= 4'd0; wg0 <= 7'd0; wn <= 7'd0;
		end else begin
			bm_ack <= 1'b0;
			vid_ack <= 1'b0;
			s_wb_we <= 1'b0;
			unique case (st)
				MIdle:
					if (vid_req && !row_hit && v_flush || bm_req && !lbusy && !vid_req && a_flush) begin
						s_req <= 1'b1; s_we <= 1'b1; s_n <= {wn, 1'b1};
						s_addr <= BASE + {3'b000, wrow, wg0, 1'b0};
						wpend <= 1'b0;
						st <= MFlush;
					end else if (vid_req && !row_hit) begin
						s_req <= 1'b1; s_we <= 1'b0; s_n <= 8'd255;
						s_addr <= BASE + {3'b000, vid_addr[19:7], 8'h00};
						lrow <= vid_addr[19:7]; lval <= 1'b0; lbusy <= 1'b1; rval <= 1'b0;
						st <= MRow;
					end else if (vid_req) begin
						s_rb_a <= vid_addr[6:0]; st <= MServe;
					end else if (bm_req && !lbusy && bm_we) begin
						// posted: into the write buffer at its place in the run
						if (!wpend) begin wpend <= 1'b1; wrow <= a_row; wg0 <= a_g; wn <= 7'd0; end
						else if (w_join) wn <= wn + 7'd1;
						s_wb_we <= 1'b1; s_wb_a <= wpend ? a_g - wg0 : 7'd0; s_wb_d <= {4'hF, bm_wdata};
						if (rval && a_row == rrow) rval <= 1'b0;
						if (lval && a_row == lrow) lval <= 1'b0;
						bm_ack <= 1'b1; st <= MAck;
					end else if (bm_req && !lbusy && blk_hit) begin
						s_rb_a <= {4'd0, a_g[2:0]}; st <= MARd;
					end else if (bm_req && !lbusy) begin
						s_req <= 1'b1; s_we <= 1'b0; s_n <= 8'd15;
						s_addr <= BASE + {3'b000, a_row, a_g[6:3], 4'h0};
						rrow <= a_row; rblk <= a_g[6:3]; rval <= 1'b0; lval <= 1'b0;
						st <= MBlk;
					end
				MRow: begin
					if (s_ack) s_req <= 1'b0;
					if (s_done) begin lval <= 1'b1; st <= MIdle; end
				end
				// s_rb_q holds the group this clock
				MServe: begin
					vid_ack <= 1'b1;
					if (s_rb_a == 7'd127) lbusy <= 1'b0;
					st <= MAck;
				end
				MFlush: begin
					if (s_ack) s_req <= 1'b0;
					if (s_done) st <= MIdle;
				end
				MBlk: begin
					if (s_ack) s_req <= 1'b0;
					if (s_done) begin rval <= 1'b1; st <= MIdle; end
				end
				MARd: begin bm_ack <= 1'b1; st <= MAck; end
				// the client drops req on ack
				MAck: st <= MIdle;
				default: st <= MIdle;
			endcase
		end
	end
endmodule
