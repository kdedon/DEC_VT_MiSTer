// Shared block-RAM pool: one true dual-port RAM of WORDS bytes, sized for
// the largest model; each model maps its own memories into it.
//   port A: read/write (CPU side); read data 2 clocks after the address
//           (RAM read, then a register after the block output mux)
//   port B: read-only (video side); read data 1 clock after the address
// Port A returns the new data on a write.  Collisions between a port A
// write and a port B read of the same byte return undefined data on B.
`default_nettype none

module bram_pool #(
	parameter int WORDS = 98304,
	parameter int AW    = $clog2(WORDS)
) (
	input  logic          clk,
	input  logic [AW-1:0] a_addr,
	input  logic          a_we,
	input  logic [7:0]    a_d,
	output logic [7:0]    a_q,
	input  logic [AW-1:0] b_addr,
	output logic [7:0]    b_q
);
	logic [7:0] a_ram;
`ifdef VERILATOR
	logic [7:0] mem [WORDS];
	always_ff @(posedge clk) begin
		if (a_we) begin mem[a_addr] <= a_d; a_ram <= a_d; end
		else a_ram <= mem[a_addr];
	end
	always_ff @(posedge clk) b_q <= mem[b_addr];
`else
	altsyncram #(
		.operation_mode("BIDIR_DUAL_PORT"),
		.width_a(8), .widthad_a(AW), .numwords_a(WORDS),
		.width_b(8), .widthad_b(AW), .numwords_b(WORDS),
		.outdata_reg_a("UNREGISTERED"), .outdata_reg_b("UNREGISTERED"),
		.address_reg_b("CLOCK0"), .indata_reg_b("CLOCK0"), .wrcontrol_wraddress_reg_b("CLOCK0"),
		.read_during_write_mode_port_a("NEW_DATA_NO_NBE_READ"), .read_during_write_mode_port_b("NEW_DATA_NO_NBE_READ"),
		.read_during_write_mode_mixed_ports("DONT_CARE"),
		.outdata_aclr_a("NONE"), .outdata_aclr_b("NONE"),
		.power_up_uninitialized("FALSE"),
		.ram_block_type("M10K"),
		.intended_device_family("Cyclone V"),
		.lpm_type("altsyncram")
	) ram (
		.clock0(clk),
		.address_a(a_addr), .wren_a(a_we), .data_a(a_d), .q_a(a_ram),
		.address_b(b_addr), .wren_b(1'b0), .data_b(8'h00), .q_b(b_q),
		.aclr0(1'b0), .aclr1(1'b0), .addressstall_a(1'b0), .addressstall_b(1'b0),
		.byteena_a(1'b1), .byteena_b(1'b1), .clock1(1'b1), .clocken0(1'b1), .clocken1(1'b1),
		.clocken2(1'b1), .clocken3(1'b1), .eccstatus(), .rden_a(1'b1), .rden_b(1'b1)
	);
`endif
	always_ff @(posedge clk) a_q <= a_ram;
endmodule
