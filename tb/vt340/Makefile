# VT340 CPU-pair bench.  make ROM=<VT340.rom> MS=<ms> OUT=<dir> OBJ=<dir>
#   make cmp REF=<model boot.bus.gz>   per-CPU event order against the C model
#   make ... NVR=<512-byte image>   NVR contents (default erased)
#   make ... SYS=1   the whole machine (vt_machines, rom_sdram, SDRAM model); own OBJ
# VT340.rom (tools/mkbootrom.py --vt340-out), NVR images and the LK201 ROM are user
# supplied, never committed.
VERILATOR ?= verilator
ROOT  := ../..
ROM   ?= VT340.rom
MS    ?= 3000
OUT   ?= out
OBJ   ?= obj_dir
REF   ?= boot.bus.gz
NVR   ?=
BLAZE ?= $(abspath $(shell git rev-parse --path-format=absolute --git-common-dir)/../../blaze)
KROM  ?= $(BLAZE)/crates/lk201/src/hardware/23-004M2-00.BIN
HEX   := python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\\n'%b for b in open(sys.argv[1],'rb').read()))"
NVRARG := $(if $(NVR),+nvr=$(OUT)/nvr.hex)
SRCS := $(ROOT)/rtl/mcs51/mcs51_tmr.sv $(ROOT)/rtl/mcs51/mcs51_uart.sv $(ROOT)/rtl/mcs51/mcs51.sv \
        $(ROOT)/rtl/vt420/scn2681_chan.sv $(ROOT)/rtl/vt420/scn2681.sv $(ROOT)/rtl/vt340/scn2641.sv \
        $(ROOT)/rtl/vt340/x2804.sv $(ROOT)/rtl/vt340/vt340_walk.sv $(ROOT)/rtl/vt340/vt340_adder.sv $(ROOT)/rtl/vt340/vt340_video.sv $(ROOT)/rtl/lk201/lk201.sv $(ROOT)/rtl/vsxxx/vsxxx_ser.sv $(ROOT)/rtl/vsxxx/vsxxx_mouse.sv $(ROOT)/rtl/vt340/vt340_core.sv $(ROOT)/rtl/shell/bram_pool.sv $(ROOT)/rtl/shell/vuart.sv tb_vt340.sv
SYS   ?=
SYS_SRCS := $(ROOT)/rtl/vt420/er5911.sv $(ROOT)/rtl/vt420/dc7166_regs.sv $(ROOT)/rtl/vt420/dc7166_sig.sv \
        $(ROOT)/rtl/vt420/dc7166_video.sv $(ROOT)/rtl/vt420/dc7166_geom.sv $(ROOT)/rtl/vt420/vt420_core.sv \
        $(ROOT)/rtl/vt320/dc7081_video.sv $(ROOT)/rtl/vt320/vt320_core.sv \
        $(ROOT)/rtl/vt520/i2c_24c16.sv $(ROOT)/rtl/vt520/vt520_kbd.sv $(ROOT)/rtl/vt520/vt520_comm.sv \
        $(ROOT)/rtl/vt520/ps2_set3.sv $(ROOT)/rtl/vt520/vt520_video.sv $(ROOT)/rtl/vt520/vt5xx_tone.sv $(ROOT)/rtl/vt520/vt5xx_geom.sv $(ROOT)/rtl/vt520/vt520_core.sv \
        $(ROOT)/rtl/vt340/vt340_bmem.sv $(ROOT)/rtl/shell/rom_cache.sv $(ROOT)/rtl/shell/vt_machines.sv \
        $(ROOT)/rtl/shell/sdram_bm.sv $(ROOT)/rtl/shell/cdc_bit_sync.sv $(ROOT)/rtl/shell/vt_sdram.sv \
        $(ROOT)/rtl/shell/sdram_check.sv $(ROOT)/rtl/shell/rom_sdram.sv ../common/altddio_out.sv ../core/sdram_model.sv
ALL_SRCS := $(if $(SYS),$(SYS_SRCS)) $(SRCS)
VFLAGS := $(if $(SYS),-DSYS) --binary --timing --timescale 1ps/1ps -O3 -j 2 --top-module tb_vt340 -Wno-fatal -Wno-lint -Wno-style \
          --x-initial unique --x-assign unique -CFLAGS -O2
# PROF=gen: a profiling build; PROF=use: built with the profile its run left in OBJ
VFLAGS += $(if $(filter gen,$(PROF)),-CFLAGS -fprofile-generate -LDFLAGS -fprofile-generate)
VFLAGS += $(if $(filter use,$(PROF)),-CFLAGS -fprofile-use -CFLAGS -fprofile-correction -CFLAGS -Wno-missing-profile)

.PHONY: run cmp clean
run: $(OBJ)/Vtb_vt340 $(OBJ)/rom.hex $(OBJ)/krom.hex
	@mkdir -p $(OUT)
	$(if $(NVR),$(HEX) $(NVR) $(OUT)/nvr.hex)
	nice -n 15 $(OBJ)/Vtb_vt340 +verilator+rand+reset+0 +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex \
	  +ms=$(MS) +trace=$(OUT)/bus.log $(NVRARG) $(RUNARGS) | tee $(OUT)/run.log
cmp:
	python3 -I cmpbus.py $(REF) $(OUT)/bus.log
$(OBJ)/Vtb_vt340: $(ALL_SRCS) ../common/snapfork.cpp
	@mkdir -p $(OBJ)
	$(VERILATOR) $(VFLAGS) --Mdir $(OBJ) $(ALL_SRCS) $(abspath ../common/snapfork.cpp) > $(OBJ)/build.log 2>&1 || (tail -40 $(OBJ)/build.log; false)
$(OBJ)/rom.hex: $(ROM)
	@mkdir -p $(OBJ)
	$(HEX) $< $@
$(OBJ)/krom.hex: $(KROM)
	@mkdir -p $(OBJ)
	$(HEX) $< $@
clean:
	rm -rf $(OBJ) $(OUT)
