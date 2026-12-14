# RTL source lists, shared by the top Makefile and tb/emu.
CORE_SRCS := rtl/mcs51/mcs51_tmr.sv rtl/mcs51/mcs51_uart.sv rtl/mcs51/mcs51.sv \
  rtl/vt420/scn2681_chan.sv rtl/vt420/scn2681.sv rtl/vt420/er5911.sv \
  rtl/vt420/dc7166_regs.sv rtl/vt420/dc7166_sig.sv rtl/vt420/dc7166_video.sv rtl/vt420/dc7166_geom.sv \
  rtl/shell/bram_pool.sv rtl/shell/rom_cache.sv rtl/vt420/vt420_core.sv rtl/lk201/lk201.sv \
  rtl/vt320/dc7081_video.sv rtl/vt320/vt320_core.sv \
  rtl/vt520/i2c_24c16.sv rtl/vt520/vt520_kbd.sv rtl/vt520/vt520_comm.sv rtl/vt520/ps2_set3.sv rtl/vt520/vt520_video.sv rtl/vt520/vt5xx_tone.sv rtl/vt520/vt5xx_geom.sv rtl/vt520/vt520_core.sv \
  rtl/vt340/scn2641.sv rtl/vt340/x2804.sv rtl/vt340/vt340_walk.sv rtl/vt340/vt340_adder.sv rtl/vt340/vt340_video.sv rtl/vt340/vt340_core.sv rtl/vt340/vt340_bmem.sv rtl/vsxxx/vsxxx_ser.sv rtl/vsxxx/vsxxx_mouse.sv rtl/shell/vt_machines.sv
# Verilator has no procedural tristate: the controller is simulated and
# linted from a patched copy (tb/common/sdram_sim.patch, the DQ driver as an
# output and an enable register, as Quartus builds it).
SDRAM_SIM := obj_dir/sdram/sdram.sv
SDRAM_SRCS := rtl/shell/sdram_bm.sv rtl/shell/cdc_bit_sync.sv rtl/shell/vt_sdram.sv rtl/shell/sdram_check.sv rtl/shell/rom_sdram.sv
PORT_SRCS := rtl/shell/port_router.sv rtl/shell/vuart.sv rtl/shell/serial/mstr_serial_ring.sv rtl/shell/vt_ports.sv
CRT_SRCS := rtl/shell/crt/crt_lum.sv rtl/shell/crt/crt_persist.sv rtl/shell/crt/crt_glow.sv rtl/shell/crt/crt_tint.sv rtl/shell/crt/crt_noise.sv rtl/shell/crt/crt_glass.sv rtl/shell/crt/crt_lines.sv rtl/shell/crt/crt_rcp.sv rtl/shell/crt/crt_wram.sv rtl/shell/crt/crt_warp.sv rtl/shell/crt/crt_mask.sv rtl/shell/crt/crt_dither.sv rtl/shell/crt/crt_burnld.sv rtl/shell/crt/crt_fx.sv
SHELL_SRCS := $(CRT_SRCS) rtl/shell/crt/crt_vhold.sv rtl/shell/crt/crt_window.sv rtl/shell/crt/crt_aspect.sv rtl/shell/crt/crt_whine.sv rtl/lk201/lk_led_ovl.sv rtl/shell/ddr3_arb.sv $(PORT_SRCS) rtl/vt420/nvr_sd.sv rtl/vt420/ps2_lk201.sv $(SDRAM_SRCS)
