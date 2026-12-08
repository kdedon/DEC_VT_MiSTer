// Screen size per session (display register bits and row heights), for the
// network ports' NAWS words ({rows, columns}, 0 = unknown).
//
// Inputs per session: 132 columns, and the row height (16 = 24 lines,
// 10 = 36, 8 = 48; 0 means 16).
//
// The words follow the registers only while the picture is on (7FF3.5
// clear) and after a value has held for STABLE_CLKS, so the firmware's
// reconfiguration steps do not reach the host as size changes.  Same clock
// as the network bridge.
`default_nettype none

module dc7166_geom #(
	parameter int STABLE_CLKS = 4333333     // 50 ms at 86.67 MHz
) (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        blank,              // 7FF3.5
	input  logic        c132_1,             // 7FF3.0
	input  logic        c132_2,             // 7FF4.0
	input  logic [3:0]  rh_1,               // row heights
	input  logic [3:0]  rh_2,
	output logic [63:0] geom                // session 2, session 1
);

	function automatic logic [15:0] rows_of(input logic [3:0] rh);
		unique case (rh)
			4'd0:    return 16'd24;          // 16 lines per row
			4'd10:   return 16'd36;
			4'd8:    return 16'd48;
			default: return 16'd0;
		endcase
	endfunction
	function automatic logic [31:0] size_of(input logic c132, input logic [3:0] rh);
		return {rows_of(rh), c132 ? 16'd132 : 16'd80};
	endfunction

	wire [63:0] now = {size_of(c132_2, rh_2), size_of(c132_1, rh_1)};

	localparam int CW = $clog2(STABLE_CLKS + 1);
	// Justification: (reg-a) last decoded value and how long it has held
	logic [63:0]   last;
	logic [CW-1:0] held;
	always_ff @(posedge clk) begin
		if (!rst_n || blank || now != last) begin
			last <= now; held <= '0;
		end else if (held != CW'(STABLE_CLKS)) begin
			held <= held + 1'b1;
		end
	end

	always_ff @(posedge clk) begin
		if (!rst_n) geom <= 64'd0;
		else if (held == CW'(STABLE_CLKS)) geom <= last;
	end

endmodule
