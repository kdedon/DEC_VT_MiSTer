// Screen size per comm port for the network ports' NAWS words, from the
// VT520/VT525 firmware's own session state, seen as it is written to DRAM.
//
// XDATA (DRAM page 4) holds one block per session at 1800, 3000, 4800 and
// 6000 (23-010ED / 23-011ED):
//   +000B bits 1:0  comm port of the session (Port Select), 0 = off
//   +0002 bits 1:0  lines per screen: 0 = 24, 1 = 36, 2 = 48
//   +08D9           columns (80 or 132)
// The first three blocks + 1400h (2C00, 4400, 5C00) are the comm1-3 port
// state; under TD/SMP the byte at +00BB + 3 (s - 1) is the wire ID of
// session s on that port ('A'-'D' while open, else space).
//
// Port word: the lowest-numbered session on the port; noscr when none
// (the printer port).  Session words (TD/SMP): wire ID 1-4 -> the size of
// the session holding it, 0 when none.  Rows or columns 0 = unknown.
//
// The state is taken after it has held for STABLE_CLKS, so the firmware's
// block copies do not reach the host as size changes.
`default_nettype none

module vt5xx_geom #(
	parameter int STABLE_CLKS = 4333333     // 50 ms at 86.67 MHz
) (
	input  logic         clk,
	input  logic         rst_n,
	input  logic         en,                // VT520 / VT525 layout (not the VT510)
	input  logic         we,                // DRAM byte write
	input  logic [19:0]  wa,                // {page, offset}
	input  logic [7:0]   wd,
	output logic [95:0]  geom,              // {rows, columns} per port, port 0 low
	output logic [2:0]   noscr,             // port has no session
	output logic [383:0] sgeom              // per port: wire IDs 1-4, 32 bits each
);
	localparam logic [4:0] XPAGE = 5'd4;

	function automatic logic [14:0] sblk(input int s);
		return 15'(16'h1800 * (s + 1));
	endfunction

	// Justification: (reg-a) firmware state as written: per session port,
	// lines code and columns; per port and session the TD/SMP wire ID
	logic [1:0] s_port [4];
	logic [1:0] s_lc   [4];
	logic [7:0] s_cols [4];
	logic [2:0] s_wid  [3][4];

	wire x_we = en && we && wa[19:15] == XPAGE;
	wire [14:0] off = wa[14:0];
	wire [2:0]  wid_d = (wd >= 8'h41 && wd <= 8'h44) ? wd[2:0] : 3'd0;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			for (int s = 0; s < 4; s++) begin
				s_port[s] <= 2'd0; s_lc[s] <= 2'd0; s_cols[s] <= 8'd0;
				for (int p = 0; p < 3; p++) s_wid[p][s] <= 3'd0;
			end
		end else if (x_we) begin
			for (int s = 0; s < 4; s++) begin
				if (off == sblk(s) + 15'h000B) s_port[s] <= wd[1:0];
				if (off == sblk(s) + 15'h0002) s_lc[s] <= wd[1:0];
				if (off == sblk(s) + 15'h08D9) s_cols[s] <= wd;
				for (int p = 0; p < 3; p++)
					if (off == sblk(p) + 15'h1400 + 15'h00BB + 15'(3 * s)) s_wid[p][s] <= wid_d;
			end
		end
	end

	localparam int NW = 4 * 12 + 12 * 3;
	logic [NW-1:0] now;
	always_comb begin
		now = '0;
		for (int s = 0; s < 4; s++) begin
			now[12*s +: 12] = {s_port[s], s_lc[s], s_cols[s]};
			for (int p = 0; p < 3; p++) now[48 + 3*(4*p+s) +: 3] = s_wid[p][s];
		end
	end

	localparam int CW = $clog2(STABLE_CLKS + 1);
	// Justification: (reg-a) last state, how long it has held, the stable copy
	logic [NW-1:0] last, st;
	logic [CW-1:0] held;
	always_ff @(posedge clk) begin
		if (!rst_n || now != last) begin
			last <= now; held <= '0;
		end else if (held != CW'(STABLE_CLKS)) begin
			held <= held + 1'b1;
		end
	end
	always_ff @(posedge clk) begin
		if (!rst_n) st <= '0;
		else if (held == CW'(STABLE_CLKS)) st <= last;
	end

	function automatic logic [31:0] size_of(input logic [9:0] v);   // {lines code, columns}
		logic [15:0] r;
		unique case (v[9:8])
			2'd0:    r = 16'd24;
			2'd1:    r = 16'd36;
			2'd2:    r = 16'd48;
			default: r = 16'd0;
		endcase
		return {r, 8'd0, v[7:0]};
	endfunction

	logic [95:0]  g_d;
	logic [2:0]   n_d;
	logic [383:0] sg_d;
	always_comb begin
		g_d = '0; n_d = 3'b111; sg_d = '0;
		for (int p = 0; p < 3; p++) begin
			for (int s = 3; s >= 0; s--)
				if (st[12*s+10 +: 2] == 2'(p + 1)) begin
					g_d[32*p +: 32] = size_of(st[12*s +: 10]);
					n_d[p] = 1'b0;
				end
			for (int s = 0; s < 4; s++)
				for (int k = 1; k <= 4; k++)
					if (st[48 + 3*(4*p+s) +: 3] == 3'(k)) sg_d[128*p + 32*(k-1) +: 32] = size_of(st[12*s +: 10]);
		end
	end

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			geom <= '0; noscr <= 3'b111; sgeom <= '0;
		end else begin
			geom <= g_d; noscr <= n_d; sgeom <= sg_d;
		end
	end

endmodule
