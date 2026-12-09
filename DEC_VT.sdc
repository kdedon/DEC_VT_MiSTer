derive_pll_clocks
derive_clock_uncertainty

# core specific constraints
# clk_ram (pll_ram, 96 MHz) runs the SDRAM controller; it is not related to
# clk_sys.  Every crossing is in vt_sdram: request and completion toggles
# and the controller-ready level through cdc_bit_sync; the operation,
# address and write data (clk_sys registers) are stable for at least one
# clk_ram clock before the controller takes them, and each read word
# (clk_ram register) for at least one clk_sys clock before clk_sys takes it.
# The bitmap port's write and read buffers are dual-clock RAMs: an entry is
# written before the request toggle and read only after the completion
# toggle (write buffer on clk_ram, read buffer on clk_sys), so no RAM path
# between the two clocks is timed.
set ram_clk [get_clocks { *|pll_ram|altera_pll_i|*[*].*|divclk}]
set_clock_groups -asynchronous \
   -group [get_clocks { *|pll|pll_inst|altera_pll_i|*[*].*|divclk}] \
   -group $ram_clk

set_clock_groups -exclusive \
   -group $ram_clk \
   -group [get_clocks { pll_hdmi|pll_hdmi_inst|altera_pll_i|*[0].*|divclk}] \
   -group [get_clocks { pll_audio|pll_audio_inst|altera_pll_i|*[0].*|divclk}] \
   -group [get_clocks { spi_sck}] \
   -group [get_clocks { hdmi_sck}] \
   -group [get_clocks { *|h2f_user0_clk}] \
   -group [get_clocks { FPGA_CLK1_50 }] \
   -group [get_clocks { FPGA_CLK2_50 }] \
   -group [get_clocks { FPGA_CLK3_50 }]
