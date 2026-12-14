# DEC_VT: lint and benches.
#   make lint       Verilator -Wall over the core and each block
#   make lint-emu   DEC_VT.sv with the core, the framework parts it uses and a PLL shell
#   make tb         CPU differential bench, 7FF6 signature, screen size, DUART, vuart, serial bridge, NVR S-slot, VSXXX mouse, LK201, PS/2 Fn layer, CRT stage, flyback whine, keyboard light overlay
#   make tb-core    whole machine from reset (minutes; needs the ROMs)
#   make tb-emu     DEC_VT.sv as built: DDR3 ring header and refresh, burn image on S1, boot (minutes; needs the ROMs)
#   make build      full Quartus compile (scripts/build.sh)
#   make regress    chunked regression suite (scripts/regress.sh, docs/regress.md)
VERILATOR ?= verilator
include srcs.mk
EMU_SYS := sys/hps_io.sv sys/video_freak.sv sys/math.sv

.PHONY: lint lint-emu tb tb-core tb-smooth tb-emu build regress
$(SDRAM_SIM): rtl/vendor/sdram/sdram.sv tb/common/sdram_sim.patch
	@mkdir -p $(dir $@)
	patch -s -o $@.tmp $< tb/common/sdram_sim.patch
	mv $@.tmp $@

lint: $(SDRAM_SIM)
	$(VERILATOR) --lint-only -Wall --top-module vt_machines lint/core.vlt $(CORE_SRCS)
	$(VERILATOR) --lint-only -Wall --top-module mcs51 -GHAS_T2=1\'b1 -GIRAM_AW=8 lint/core.vlt rtl/mcs51/*.sv
	$(VERILATOR) --lint-only -Wall --top-module nvr_sd rtl/vt420/nvr_sd.sv
	$(VERILATOR) --lint-only -Wall --top-module vt340_core lint/core.vlt rtl/mcs51/mcs51_tmr.sv rtl/mcs51/mcs51_uart.sv rtl/mcs51/mcs51.sv rtl/vt420/scn2681_chan.sv rtl/vt420/scn2681.sv rtl/vt340/scn2641.sv rtl/vt340/x2804.sv rtl/vt340/vt340_walk.sv rtl/vt340/vt340_adder.sv rtl/vt340/vt340_video.sv rtl/vt340/vt340_core.sv
	$(VERILATOR) --lint-only -Wall --top-module vt340_bmem rtl/vt340/vt340_bmem.sv
	$(VERILATOR) --lint-only -Wall --top-module vsxxx_mouse rtl/vsxxx/vsxxx_ser.sv rtl/vsxxx/vsxxx_mouse.sv
	$(VERILATOR) --lint-only -Wall --top-module rom_sdram lint/vendor.vlt $(SDRAM_SRCS) tb/common/altddio_out.sv
	$(VERILATOR) --lint-only -Wall --top-module vt_ports $(PORT_SRCS)
	$(VERILATOR) --lint-only -Wall --top-module vt_ports -GNP=2 $(PORT_SRCS)
	$(VERILATOR) --lint-only -Wall --top-module mstr_serial_ring -GN=24 -GSZ=0 rtl/shell/serial/mstr_serial_ring.sv
	$(VERILATOR) --lint-only -Wall --top-module mstr_serial_ring -GN=1 -GSZ=1 rtl/shell/serial/mstr_serial_ring.sv
	$(VERILATOR) --lint-only -Wall --top-module mstr_pin_uart rtl/shell/serial/mstr_pin_uart.sv
	$(VERILATOR) --lint-only -Wall --top-module crt_fx $(CRT_SRCS)
	$(VERILATOR) --lint-only -Wall --top-module ddr3_arb rtl/shell/ddr3_arb.sv
	$(VERILATOR) --lint-only -Wall --top-module crt_vhold rtl/shell/crt/crt_vhold.sv
	$(VERILATOR) --lint-only -Wall --top-module crt_window rtl/shell/crt/crt_window.sv
	$(VERILATOR) --lint-only -Wall --top-module crt_aspect rtl/shell/crt/crt_aspect.sv
	$(VERILATOR) --lint-only -Wall --top-module crt_whine rtl/shell/crt/crt_whine.sv
	$(VERILATOR) --lint-only -Wall --top-module lk_led_ovl rtl/lk201/lk_led_ovl.sv
	$(VERILATOR) --lint-only -Wall --top-module ps2_lk201 -Irtl/vt420 rtl/vt420/ps2_lk201.sv
	@echo "lint: clean"

obj_dir/lint/build_id.v:
	@mkdir -p $(dir $@)
	@echo '`define BUILD_DATE "000000"' > $@

lint-emu: obj_dir/lint/build_id.v $(SDRAM_SIM)
	$(VERILATOR) --lint-only --timescale 1ns/1ps lint/emu.vlt -Irtl/vt420 +incdir+obj_dir/lint --top-module emu \
	  $(CORE_SRCS) $(SHELL_SRCS) $(EMU_SYS) lint/emu_stubs.sv DEC_VT.sv
	@echo "lint-emu: clean"

tb:
	$(MAKE) -C tb/mcs51
	$(MAKE) -C tb/sig
	$(MAKE) -C tb/geom
	$(MAKE) -C tb/duart
	$(MAKE) -C tb/vuart
	$(MAKE) -C tb/serial
	$(MAKE) -C tb/nvr
	$(MAKE) -C tb/vsxxx
	$(MAKE) -C tb/lk201
	$(MAKE) -C tb/lk201 fn
	$(MAKE) -C tb/vt340_adder
	$(MAKE) -C tb/vt340_bmem
	$(MAKE) -C tb/crt
	$(MAKE) -C tb/whine
	$(MAKE) -C tb/ledovl

tb-core:
	$(MAKE) -C tb/core

tb-smooth:
	$(MAKE) -C tb/core smoothscroll

tb-emu:
	$(MAKE) -C tb/emu
	$(MAKE) -C tb/emu mgl
	$(MAKE) -C tb/emu mgl-p1

build:
	scripts/build.sh

regress:
	scripts/regress.sh
