// VT340 scan-out: bitmap rows through a two-row line buffer, colour map
// lookup, RGB888.  GPL-3.0-or-later.
//
// Display row y = scan, pixel x counts visible dots from hblank end, so the
// visible window shows bitmap (0..799, 0..499) for the power-up timing.
// While row y is shown, row y + 1 (row 0 during vblank) is fetched into the
// other half: 128 groups {y[12:0], g[6:0]} of 4 planes x 8 pixels, one
// req/ack at a time (req and address held until ack, data taken with ack;
// a new row starts between groups).  Rows y < YL at x < XL are read from
// memory row (y + PYOF) mod YL.
// Colour map entry {mono << 4 | R, G << 4 | B}; mono selects the mono gun
// on all three outputs.  vt330: planes 0-1 only, grey level 0-3 from gmap
// bits 2p+1:2p for pixel p (gmap = byte 0 of the map), on all three outputs.  Outputs are registered on ce_dot, one dot after
// the timing inputs.
`default_nettype none

module vt340_video (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        ce_dot,
	input  logic        hsync_n_i,
	input  logic        vsync_n_i,
	input  logic        hblank_i,
	input  logic        vblank_i,
	input  logic [9:0]  scan,
	input  logic [15:0] pyof,
	input  logic [15:0] xl,
	input  logic [15:0] yl,

	output logic        vid_req,
	output logic [19:0] vid_addr,
	input  logic [31:0] vid_rdata,
	input  logic        vid_ack,

	output logic [3:0]  map_idx,
	input  logic [15:0] map_q,
	input  logic        mono,
	input  logic        vt330,
	input  logic [7:0]  gmap,

	output logic [7:0]  r,
	output logic [7:0]  g,
	output logic [7:0]  b,
	output logic        hsync_n,
	output logic        vsync_n,
	output logic        hblank,
	output logic        vblank
);
	// Justification: (reg-a) line buffer: two rows of 128 groups
	logic [31:0] lb [256];
	logic [31:0] lb_q;
	// Justification: (reg-a) fetch row, group, busy; display column
	logic [9:0]  scan_q;
	logic [12:0] f_row, f_mrow;
	logic [6:0]  f_g;
	logic        f_new, f_run;
	logic [9:0]  x;
	logic [2:0]  x_bit;

	wire [9:0] next_row = vblank_i ? 10'd0 : scan + 10'd1;
	wire [16:0] next_sum = {7'h00, next_row} + {1'b0, pyof};
	wire [16:0] next_off = (next_sum >= {1'b0, yl}) ? next_sum - {1'b0, yl} : next_sum;
	wire       unused_off = &next_off[16:13];

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			scan_q <= 10'h3FF; f_new <= 1'b0; f_run <= 1'b0; vid_req <= 1'b0; f_g <= 7'd0; f_row <= 13'd0;
		end else begin
			scan_q <= scan;
			if (scan != scan_q) f_new <= 1'b1;
			if (f_new && !vid_req) begin
				f_new <= 1'b0; f_run <= 1'b1; f_g <= 7'd0; f_row <= {3'b000, next_row};
				f_mrow <= ({6'h00, next_row} < yl) ? next_off[12:0] : {3'b000, next_row};
			end else if (f_run) begin
				vid_req <= 1'b1;
				if (vid_req && vid_ack) begin
					vid_req <= 1'b0; f_g <= f_g + 7'd1;
					if (f_g == 7'd127) f_run <= 1'b0;
				end
			end
		end
	end
	assign vid_addr = {({6'h00, f_g, 3'b000} < xl) ? f_mrow : f_row, f_g};

	always_ff @(posedge clk) begin
		if (vid_req && vid_ack) lb[{f_row[0], f_g}] <= vid_rdata;
		lb_q <= lb[{scan[0], x[9:3]}];
	end

	always_ff @(posedge clk) begin
		if (!rst_n) x <= 10'd0;
		else if (ce_dot) x <= hblank_i ? 10'd0 : x + 10'd1;
	end
	always_ff @(posedge clk) x_bit <= x[2:0];

	assign map_idx = {lb_q[24 + 32'(x_bit)], lb_q[16 + 32'(x_bit)], lb_q[8 + 32'(x_bit)], lb_q[32'(x_bit)]};

	wire [1:0] grey = gmap[{map_idx[1:0], 1'b0} +: 2];

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			r <= 8'h00; g <= 8'h00; b <= 8'h00;
			hsync_n <= 1'b1; vsync_n <= 1'b1; hblank <= 1'b1; vblank <= 1'b1;
		end else if (ce_dot) begin
			hsync_n <= hsync_n_i; vsync_n <= vsync_n_i; hblank <= hblank_i; vblank <= vblank_i;
			if (hblank_i || vblank_i) begin r <= 8'h00; g <= 8'h00; b <= 8'h00; end
			else if (vt330) begin r <= {4{grey}}; g <= {4{grey}}; b <= {4{grey}}; end
			else if (mono) begin r <= {2{map_q[15:12]}}; g <= {2{map_q[15:12]}}; b <= {2{map_q[15:12]}}; end
			else begin r <= {2{map_q[11:8]}}; g <= {2{map_q[7:4]}}; b <= {2{map_q[3:0]}}; end
		end
	end
endmodule
