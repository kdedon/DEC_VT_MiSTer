// Port shell of the Altera PLL, for linting the MiSTer shell with Verilator.
`default_nettype none
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNDRIVEN */
module pll (
  input  wire refclk,
  input  wire rst,
  output wire outclk_0,
  output wire locked
);
endmodule
module pll_ram (
  input  wire refclk,
  input  wire rst,
  output wire outclk_0,
  output wire outclk_1,
  output wire locked
);
endmodule
module altddio_out #(
  parameter extend_oe_disable = "OFF", parameter intended_device_family = "Cyclone V",
  parameter invert_output = "OFF", parameter lpm_hint = "UNUSED", parameter lpm_type = "altddio_out",
  parameter oe_reg = "UNREGISTERED", parameter power_up_high = "OFF", parameter width = 1
) (
  input  wire [width-1:0] datain_h, datain_l,
  input  wire outclock, outclocken, aclr, aset, sclr, sset, oe,
  output wire [width-1:0] dataout
);
endmodule
/* verilator lint_on UNDRIVEN */
/* verilator lint_on UNUSEDSIGNAL */
`default_nettype wire
