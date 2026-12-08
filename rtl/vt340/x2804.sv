// 2804 EEPROM, 512 x 8, parallel bus.  Writes complete at once (the 10 ms
// programming cycle is not modelled).  q is the cell at addr one clock
// earlier (registered read).
// Port h gives the host (save file) access to the array.
// wrote pulses for every bus write: the M10K returns new data on a
// same-port read during write, so the old cell cannot be compared.  The
// firmware writes only cells that differ.
`default_nettype none

module x2804 (
	input  logic       clk,
	input  logic [8:0] addr,
	input  logic       wr,
	input  logic [7:0] wdata,
	output logic [7:0] q,
	output logic       wrote,       // pulse: a cell programmed
	input  logic [8:0] h_addr,
	input  logic       h_we,
	input  logic [7:0] h_wdata,
	output logic [7:0] h_rdata
);
	(* ramstyle = "no_rw_check" *) logic [7:0] mem [512];

	always_ff @(posedge clk) begin
		if (wr) mem[addr] <= wdata;
		q <= mem[addr];
	end
	always_ff @(posedge clk) wrote <= wr;

	always_ff @(posedge clk) begin
		if (h_we) mem[h_addr] <= h_wdata;
		h_rdata <= mem[h_addr];
	end
endmodule
