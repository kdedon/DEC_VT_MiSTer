# SDRAM pin timing for scripts/sdram_sta.tcl (analysis only, not in the
# build): AS4C32M16SB-7 at CL2 (tAC 6.0, tOH 2.5, tIS 1.5, tIH 0.8 ns),
# board trace 0.2 to 0.8 ns each way (estimate).  SDRAM_CLK is pll_ram
# outclk_1 (clk_ram + 1042 ps) inverted by the controller's DDIO output.
#   quartus_sta -t scripts/sdram_sta.tcl scripts/sdram_io.sdc
set ram_src [get_pins -compatibility_mode {*|pll_ram|altera_pll_i|*[1].*|divclk}]
create_generated_clock -name sdram_ck -source $ram_src -invert [get_ports {SDRAM_CLK}]
set ram_clk [get_clocks {*|pll_ram|altera_pll_i|*[0].*|divclk}]

set brd_max 0.8
set brd_min 0.2
set sd_out [get_ports {SDRAM_A* SDRAM_BA* SDRAM_DQ* SDRAM_nCS SDRAM_nRAS SDRAM_nCAS SDRAM_nWE SDRAM_DQM*}]
# outputs: tIS / tIH at the chip, clock and data on traces of the same range
set_output_delay -clock sdram_ck -max [expr {1.5 + $brd_max - $brd_min}] $sd_out
set_output_delay -clock sdram_ck -min [expr {-0.8 + $brd_min - $brd_max}] $sd_out
# inputs: launched by chip edge READ + CL - 1, valid tAC + clock trace +
# data trace after it until tOH + traces after the next edge; the
# controller samples three clk_ram edges after its READ edge, i.e. one and
# a half clk_ram periods less 1042 ps after the launching chip edge: setup
# on the second rising edge after the launch, hold (default after the setup
# multicycle) against the edge before it.
set_input_delay -clock sdram_ck -max [expr {6.0 + 2 * $brd_max}] [get_ports {SDRAM_DQ*}]
set_input_delay -clock sdram_ck -min [expr {2.5 + 2 * $brd_min}] [get_ports {SDRAM_DQ*}]
set_multicycle_path -setup -end 2 -from [get_clocks sdram_ck] -to $ram_clk
