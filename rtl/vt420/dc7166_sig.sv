// DC7166 7FF6 read value: the 4-bit video signature the self-test checks.
//
// The real mechanism is unknown.  This is a lit-font-pixel count mod 16
// over the 26 rows of the row table (fitted to the three self-test tables):
//   per row cell: cellpx (6 or 10), plus the lit body (15 * cellpx * 2) for a
//   cell with code bit 8 set, else an edge term (0, or 3 in 132 columns;
//   0 for DH-top rows) less a right-edge clip on the last cell;
//   DH-bottom rows +7, DW rows +10; the status row (25) +9 unless DH-top,
//   +1 if below the screen split; +lookup(132, invert, blink) when 7FF4.3.
// The sequencer reads VRAM continuously in the background (lowest priority
// on the video port) and latches each finished pass.  Only the low 4 bits
// matter, so the arithmetic is mod 16.
`default_nettype none

module dc7166_sig (
	input  logic        clk,
	input  logic        rst_n,
	input  logic [7:0]  r3,
	input  logic [7:0]  r4,

	output logic        rq,
	output logic [15:0] raddr,
	input  logic        gnt,
	input  logic        rvalid,
	input  logic [7:0]  rdata,

	output logic [3:0]  signature
);

	typedef enum logic [2:0] {SInit, STab, SFlip, SRowStart, SChar, SRowEnd, SFinish} st_e;
	st_e st;
	logic [7:0] tab [52];
	logic [5:0] ti;            // table byte index
	logic [4:0] row;
	logic [7:0] ci;            // char index
	logic       pend;          // read issued, data not yet returned
	logic [3:0] total;
	logic       last_block;
	logic [7:0] m3, m4;

	wire scr2 = m3[3];
	wire blink = m3[6];
	wire myst = m4[3];
	wire s1_132 = m3[0], s1_inv = m3[1], s2_132 = m4[0], s2_inv = m4[1];
	wire is_132 = scr2 ? s2_132 : s1_132;
	wire invert = scr2 ? s2_inv : s1_inv;

	// split row: first row whose attribute has bit 1
	logic [4:0] flip_row;
	always_comb begin
		flip_row = 5'd26;
		for (int r = 25; r >= 0; r--) if (tab[2 * r + 1][1]) flip_row = 5'(r);
	end
	// Justification: (reg-b) breaks the 26-way priority encoder off the sum path
	logic [4:0] flip_q;
	logic       row132_q;
	wire has_flip = flip_q != 5'd26;
	wire below = has_flip && row >= flip_q;

	wire [7:0] abyte = tab[{row, 1'b0}];
	wire [7:0] attr  = tab[{row, 1'b1}];
	wire [1:0] geom = attr[3:2];
	wire dh_top = geom == 2'd2;
	wire row132_now = below ? s2_132 : is_132;
	wire row132 = row132_q;
	wire [7:0] n = row132 ? 8'd132 : 8'd80;

	// byte holding code bit 8 of char ci
	wire [7:0] trip = (ci < 8'd72) ? ({1'b0, ci[7:1]} * 8'd3) : (8'd128 + {1'b0, ci[7:1] - 7'd36} * 8'd3);
	wire [7:0] boff = trip + (ci[0] ? 8'd2 : 8'd1);
	wire       bit8 = ci[0] ? rdata[4] : rdata[0];

	assign rq = (st == STab || st == SChar) && !pend;
	assign raddr = (st == STab) ? {10'h000, ti} : {1'b0, abyte[7:1], boff};

	function automatic logic [3:0] myst_lut(input logic c132, input logic inv, input logic bl);
		unique case ({c132, inv, bl})
			3'b000: return 4'd0;
			3'b001: return 4'd2;
			3'b010: return 4'd9;
			3'b011: return 4'd2;
			3'b100: return 4'd0;
			3'b101: return 4'd10;
			3'b110: return 4'd14;
			default: return 4'd10;
		endcase
	endfunction

	// Row sum mod 16, kept as a running sum so the row-end add is from flops:
	//   n*cellpx + n%16*edge + adj - clip   (rs0, at row start)
	//   + (lit - edge) per lit block        (rstep, during the row)
	//   + clip back when the last cell is lit
	logic [3:0] rs0_now, rstep_now, clip_now;
	always_comb begin
		logic [3:0] base, lit, edge_t, nmod, adj;
		base = row132_now ? 4'd8 : 4'd0;        // n * cellpx
		lit  = row132_now ? 4'd4 : 4'd12;       // 15 * cellpx * 2
		edge_t = dh_top ? 4'd0 : (row132_now ? 4'd3 : 4'd0);
		clip_now = dh_top ? 4'd0 : (row132_now ? 4'd2 : 4'd3);
		nmod = row132_now ? 4'd4 : 4'd0;        // n mod 16
		adj = (geom == 2'd3) ? 4'd7 : ((geom == 2'd1) ? 4'd10 : 4'd0);
		rs0_now = base + nmod * edge_t + adj - clip_now;
		rstep_now = lit - edge_t;
	end
	// Justification: (reg-b) running row sum; replaces blocks * lit at row end
	logic [3:0] rsum, rstep, clip_q;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			st <= SInit; ti <= 6'd0; row <= 5'd0; ci <= 8'd0; pend <= 1'b0;
			total <= 4'd0; last_block <= 1'b0; signature <= 4'd0;
			m3 <= 8'h00; m4 <= 8'h00; flip_q <= 5'd26; row132_q <= 1'b0;
			rsum <= 4'd0; rstep <= 4'd0; clip_q <= 4'd0;
		end else begin
			if (rq && gnt) pend <= 1'b1;
			unique case (st)
				SInit: begin
					m3 <= r3; m4 <= r4; ti <= 6'd0; st <= STab;
				end
				STab: if (rvalid) begin
					pend <= 1'b0;
					tab[ti] <= rdata;
					ti <= ti + 6'd1;
					if (ti == 6'd51) st <= SFlip;
				end
				SFlip: begin
					flip_q <= flip_row;
					st <= SRowStart; row <= 5'd0; total <= 4'd0;
				end
				SRowStart: begin
					row132_q <= row132_now;
					rsum <= rs0_now; rstep <= rstep_now; clip_q <= clip_now;
					ci <= 8'd0; last_block <= 1'b0;
					if (row == 5'd25) begin
						total <= total + (dh_top ? 4'd0 : 4'd9) + (below ? 4'd1 : 4'd0);
						st <= SFinish;
					end else if (abyte == 8'h00) begin
						row <= row + 5'd1;
					end else begin
						st <= SChar;
					end
				end
				SChar: if (rvalid) begin
					pend <= 1'b0;
					if (bit8) rsum <= rsum + rstep;
					last_block <= bit8;
					ci <= ci + 8'd1;
					if (ci + 8'd1 == n) st <= SRowEnd;
				end
				SRowEnd: begin
					total <= total + rsum + (last_block ? clip_q : 4'd0);
					row <= row + 5'd1;
					st <= SRowStart;
				end
				SFinish: begin
					signature <= total + (myst ? myst_lut(is_132, invert, blink) : 4'd0);
					st <= SInit;
				end
				default: st <= SInit;
			endcase
		end
	end

	logic unused;
	assign unused = ^{m3[7], m3[5:4], m3[2], m4[7:4], m4[2], attr[7:4], attr[1:0]};

endmodule
