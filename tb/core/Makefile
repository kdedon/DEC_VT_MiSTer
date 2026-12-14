# Whole-machine bench: VT420 firmware from reset; frames, VRAM, trace in $(OUT).
#   make                 V1.4 firmware, 14 s machine time, a frame every 60
#   make ROM=<bin> MS=<ms> OUT=<dir> RUNARGS='+regtrace +key0=5,4,9000,9100'
#   make NVR=<512-byte image>   start from that image instead of the reference default
#   make factory-nvr     erased NVR -> Set-Up saves of both sessions -> restart;
#                        writes $(FOUT)/VT420.nvr (from the firmware's own defaults)
# ROMs (user supplied) are read from BLAZE (default ../../../blaze).
VERILATOR ?= verilator
ROOT  := ../..
BLAZE ?= $(ROOT)/../blaze
ROM   ?= $(BLAZE)/roms/vt420/23-208E9-00.bin
KROM  ?= $(BLAZE)/crates/lk201/src/hardware/23-004M2-00.BIN
MS    ?= 14000
OUT   ?= out
EVERY ?= 60
OBJ   ?= obj_dir
NVR   ?=
FOUT  ?= out_factory
NVRHEX := $(if $(NVR),$(OUT)/nvr_in.hex,$(OBJ)/nvr.hex)
SRCS := $(ROOT)/rtl/mcs51/mcs51_tmr.sv $(ROOT)/rtl/mcs51/mcs51_uart.sv $(ROOT)/rtl/mcs51/mcs51.sv \
        $(ROOT)/rtl/vt420/scn2681_chan.sv $(ROOT)/rtl/vt420/scn2681.sv $(ROOT)/rtl/vt420/er5911.sv $(ROOT)/rtl/vt420/nvr_sd.sv \
        $(ROOT)/rtl/vt420/dc7166_regs.sv $(ROOT)/rtl/vt420/dc7166_sig.sv $(ROOT)/rtl/vt420/dc7166_video.sv $(ROOT)/rtl/vt420/dc7166_geom.sv \
        $(ROOT)/rtl/shell/bram_pool.sv $(ROOT)/rtl/shell/rom_cache.sv $(ROOT)/rtl/shell/sdram_bm.sv $(ROOT)/rtl/shell/cdc_bit_sync.sv $(ROOT)/rtl/shell/vt_sdram.sv $(ROOT)/rtl/shell/sdram_check.sv $(ROOT)/rtl/shell/rom_sdram.sv \
        $(ROOT)/rtl/lk201/lk201.sv $(ROOT)/rtl/vt420/vt420_core.sv \
        $(ROOT)/rtl/vt320/dc7081_video.sv $(ROOT)/rtl/vt320/vt320_core.sv \
        $(ROOT)/rtl/vt520/i2c_24c16.sv $(ROOT)/rtl/vt520/vt520_kbd.sv $(ROOT)/rtl/vt520/vt520_comm.sv $(ROOT)/rtl/vt520/ps2_set3.sv $(ROOT)/rtl/vt520/vt520_video.sv $(ROOT)/rtl/vt520/vt5xx_tone.sv $(ROOT)/rtl/vt520/vt5xx_geom.sv $(ROOT)/rtl/vt520/vt520_core.sv \
        $(ROOT)/rtl/vt340/scn2641.sv $(ROOT)/rtl/vt340/x2804.sv $(ROOT)/rtl/vt340/vt340_walk.sv $(ROOT)/rtl/vt340/vt340_adder.sv $(ROOT)/rtl/vt340/vt340_video.sv $(ROOT)/rtl/vt340/vt340_core.sv $(ROOT)/rtl/vt340/vt340_bmem.sv $(ROOT)/rtl/vsxxx/vsxxx_ser.sv $(ROOT)/rtl/vsxxx/vsxxx_mouse.sv $(ROOT)/rtl/shell/vt_machines.sv \
        $(ROOT)/rtl/shell/port_router.sv $(ROOT)/rtl/shell/vuart.sv $(ROOT)/rtl/shell/serial/mstr_serial_ring.sv $(ROOT)/rtl/shell/vt_ports.sv $(ROOT)/rtl/shell/ddr3_arb.sv \
        ../common/altddio_out.sv sdram_model.sv tb_core.sv
VFLAGS := --binary --timing --timescale 1ps/1ps -O3 -j 2 --top-module tb_core -Wno-fatal -Wno-lint -Wno-style \
          --x-initial unique --x-assign unique -CFLAGS -O2
# PROF=gen: a profiling build; PROF=use: built with the profile its run left in OBJ
VFLAGS += $(if $(filter gen,$(PROF)),-CFLAGS -fprofile-generate -LDFLAGS -fprofile-generate)
VFLAGS += $(if $(filter use,$(PROF)),-CFLAGS -fprofile-use -CFLAGS -fprofile-correction -CFLAGS -Wno-missing-profile)

.PHONY: run clean factory-nvr smoothscroll
run: $(OBJ)/Vtb_core $(OBJ)/rom.hex $(OBJ)/krom.hex $(NVRHEX)
	@mkdir -p $(OUT)
	rm -f $(OUT)/*.ppm
	nice -n 15 $(OBJ)/Vtb_core +verilator+rand+reset+0 +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(NVRHEX) \
	  +ms=$(MS) +out=$(OUT) +frame=$(EVERY) $(RUNARGS) | tee $(OUT)/run.log

$(ROOT)/obj_dir/sdram/sdram.sv: $(ROOT)/rtl/vendor/sdram/sdram.sv ../common/sdram_sim.patch
	$(MAKE) -C $(ROOT) obj_dir/sdram/sdram.sv

# NETD=1: vt-netd's library linked in for +netd (vtpeer.cpp)
ifeq ($(NETD),1)
NDSRC = $(abspath $(ROOT)/tools/vt-netd/vt_net.cpp $(ROOT)/tools/vt-netd/vt_ssu.cpp ../common/netd_host.cpp)
VFLAGS += -CFLAGS -DNETD -CFLAGS -I$(abspath $(ROOT)/tools/vt-netd) -CFLAGS -I$(abspath ../common) -LDFLAGS -ldl
endif
$(OBJ)/Vtb_core: $(SRCS) vtpeer.cpp ../common/snapfork.cpp $(NDSRC)
	@mkdir -p $(OBJ)
	$(VERILATOR) $(VFLAGS) --Mdir $(OBJ) $(SRCS) $(CURDIR)/vtpeer.cpp $(abspath ../common/snapfork.cpp) $(NDSRC) > $(OBJ)/build.log 2>&1 || (tail -40 $(OBJ)/build.log; false)
$(OBJ)/rom.hex: $(ROM)
	@mkdir -p $(OBJ)
	python3 -I mkhex.py $< $@
$(OBJ)/krom.hex: $(KROM)
	@mkdir -p $(OBJ)
	python3 -I mkhex.py $< $@
$(OBJ)/nvr.hex:
	@mkdir -p $(OBJ)
	python3 -I mkhex.py --nvr $(BLAZE)/src/machine/vt420/mod.rs $@
$(OUT)/nvr_in.hex: $(NVR)
	@mkdir -p $(OUT)
	python3 -I mkhex.py $< $@

# Keys (row,col,ms): Set-Up 5,4  Return 12,2  Left 12,1  Right 15,2  Up 14,4  Down 16,3  F4 0,7.
# Keys start at 14.5 s, once the NVR error message has gone (an earlier key is swallowed).
# Global Set-Up: Local -> On Line, S1=Comm1 -> (Sessions on Comm1) -> S1=Comm1,S2=Comm2;
# leave Set-Up so it applies. Directory: Enable Sessions (answers "Sessions not enabled -
# Sessions not selected", harmless), Save (block 0 + session 1); leave Set-Up, F4 to
# session 2, Set-Up, Save (session 2). The image is then written back, mounted again,
# and the terminal restarts with no NVR error.
FKEYS := 5,4,14500 12,2,15300 16,3,15700 12,2,16100 15,2,16500 12,2,16900 12,2,17300 5,4,17900 \
         5,4,19100 16,3,19900 16,3,20300 16,3,20700 12,2,21100 \
         14,4,21900 14,4,22300 15,2,22700 15,2,23100 15,2,23500 15,2,23900 12,2,24300 \
         5,4,25900 0,7,26700 5,4,27700 16,3,28500 15,2,28900 15,2,29300 15,2,29700 15,2,30100 12,2,30500
FKEYARGS := $(shell python3 -c "import sys; print(' '.join('+key%d=%s,%d' % (i, k, int(k.split(',')[2]) + 100) for i, k in enumerate(sys.argv[1:])))" $(FKEYS))
factory-nvr: $(OBJ)/Vtb_core $(OBJ)/rom.hex $(OBJ)/krom.hex
	@mkdir -p $(FOUT)
	python3 -c "print('FF\n' * 128, end='')" > $(FOUT)/erased.hex
	nice -n 15 $(OBJ)/Vtb_core +verilator+rand+reset+0 +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(FOUT)/erased.hex \
	  +sdmount=100 +remount=33000 +ms=46500 +out=$(FOUT) +frame=$(EVERY) +nvrtrace $(FKEYARGS) | tee $(FOUT)/run.log
	python3 -I mkhex.py --img $(FOUT)/nvr.hex $(FOUT)/VT420.nvr
	python3 -I screen.py $(FOUT)/vram.hex | grep -v '||'

# Smooth scroll: once the terminal is up (XON at 12.2 s), DECSCLM on, cursor
# to the last line, 40 lines from the host.  Every frame's row walk goes to
# $(SOUT)/scroll.log; the check fails if the picture moves down or jumps by
# more than one step between frames.  About 2.5 h under load.
SOUT ?= out_smooth
SMS  ?= 14500
SMOOTH_TXT = $$(printf '\033[?4h\033[24;1H'; for i in $$(seq 1 40); do printf 'line %d abcdefghijklmnopqrstuvwxyz\r\n' $$i; done)
smoothscroll: $(OBJ)/Vtb_core $(OBJ)/rom.hex $(OBJ)/krom.hex
	@mkdir -p $(SOUT)
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt420 $(SOUT)/VT420.nvr > /dev/null
	python3 -I mkhex.py $(SOUT)/VT420.nvr $(SOUT)/nvr_in.hex
	nice -n 15 $(OBJ)/Vtb_core +verilator+rand+reset+0 +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(SOUT)/nvr_in.hex \
	  +ms=$(SMS) +out=$(SOUT) +frame=0 +hostat=12500 +hostrx="$(SMOOTH_TXT)" +scrolllog=$(SOUT)/scroll.log \
	  $(RUNARGS) > $(SOUT)/run.log
	python3 -I scrollcheck.py $(SOUT)/scroll.log --from 12500000 --maxstep 4 --min-steps 80

clean:
	rm -rf obj_dir out
