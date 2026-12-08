// DC7166 register file at 0x7FF0-0x7FFF.
//
// Every write shifts the previous value into a second copy (screen 1) and
// stores the new one (screen 2); 7FF6 and 7FFC use both.  Reads return the
// last value, except 7FF6, which reads the 4-bit video signature.
//
// The display copy follows the registers after every write unless either
// 7FF6 copy has an F high nibble (the vertical-blank marker written at the
// end of the active area); the raster reads only the display copy.  The
// smooth-scroll registers 7FF0-7FF2 are not held: the frame routine writes
// them in the blank together with the row table, which the raster reads
// directly, so both reach the next frame's first row.
`default_nettype none

module dc7166_regs (
	input  logic       clk,
	input  logic       rst_n,
	input  logic       wr,
	input  logic [3:0] addr,
	input  logic [7:0] wdata,
	output logic [7:0] rdata,
	input  logic [3:0] signature,

	// live control bits for the CPU side
	output logic       rom_bank,      // 7FF5.2
	output logic       map_vram,      // 7FF5.5
	output logic       swizzle,       // 7FF3.4
	output logic       hz70,          // 7FF4.4
	output logic [7:0] r3_live,
	output logic [7:0] r4_live,

	// display copy
	output logic [7:0] d_r0, d_r1, d_r2, d_r3, d_r4,
	output logic [7:0] d_r6_s1, d_r6_s2, d_rc_s1, d_rc_s2
);

	logic [7:0] r [16];
	logic [7:0] r6p, rcp;          // previous (screen 1) copies

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			for (int i = 0; i < 16; i++) r[i] <= 8'h00;
			r[3] <= 8'hFF;
			r[4] <= 8'hFF;
			r[5] <= 8'hF0;
			r6p <= 8'h00; rcp <= 8'h00;
		end else if (wr) begin
			r[addr] <= wdata;
			if (addr == 4'h6) r6p <= r[6];
			if (addr == 4'hC) rcp <= r[12];
		end
	end

	// state after this clock's write, for the display-copy rule
	wire [7:0] n6  = (wr && addr == 4'h6) ? wdata : r[6];
	wire [7:0] n6p = (wr && addr == 4'h6) ? r[6] : r6p;
	wire vblank_phase = n6[7:4] == 4'hF || n6p[7:4] == 4'hF;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			d_r3 <= 8'hFF; d_r4 <= 8'hFF;
			d_r6_s1 <= 8'h00; d_r6_s2 <= 8'h00; d_rc_s1 <= 8'h00; d_rc_s2 <= 8'h00;
		end else if (wr && !vblank_phase) begin
			d_r3 <= (addr == 4'h3) ? wdata : r[3];
			d_r4 <= (addr == 4'h4) ? wdata : r[4];
			d_r6_s1 <= n6p;
			d_r6_s2 <= n6;
			d_rc_s1 <= (addr == 4'hC) ? r[12] : rcp;
			d_rc_s2 <= (addr == 4'hC) ? wdata : r[12];
		end
	end

	assign d_r0 = r[0];
	assign d_r1 = r[1];
	assign d_r2 = r[2];
	assign rdata = (addr == 4'h6) ? {4'h0, signature} : r[addr];
	assign rom_bank = r[5][2];
	assign map_vram = r[5][5];
	assign swizzle = r[3][4];
	assign hz70 = r[4][4];
	assign r3_live = r[3];
	assign r4_live = r[4];

endmodule
