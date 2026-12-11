# Flyback whine bench: crt_whine at VT320 timing through sys/audio_out.
#   make        each level 3 s (real time base), ticks with a 256x faster
#               time base (2 min warm-up in 0.47 s); whine.py checks
#               frequency, THD, levels, wobble, ticks, Off = 0; WAVs to $(OUT)
VERILATOR ?= verilator
OUT ?= out
# Verilator rejects the initialisers of audio_out's block-local regs
# (blocking and non-blocking on one variable): a copy without them
SRCS := ../../rtl/shell/crt/crt_whine.sv obj_sys/audio_out.sv ../../sys/iir_filter.v ../../sys/i2s.v ../../sys/spdif.v ../../sys/sigma_delta_dac.v tb_whine.sv
VF := --binary --timing --timescale 1ps/1ps -O2 --top-module tb_whine -Wno-fatal -Wno-lint -Wno-style
SIM = nice -n 15 $(1)/Vtb_whine
.PHONY: all
all: obj_dir/Vtb_whine obj_fast/Vtb_whine
	@mkdir -p $(OUT)
	for l in 0 1 2 3; do $(call SIM,obj_dir) +level=$$l +ms=3000 +raw=$(OUT)/raw$$l.bin +pcm=$(OUT)/pcm$$l.bin || exit 1; done | tee $(OUT)/run.log
	$(call SIM,obj_fast) +level=3 +ms=1500 +rstms=1000 +raw=$(OUT)/rawt.bin +pcm=$(OUT)/pcmt.bin +tk=$(OUT)/tk.bin | tee $(OUT)/ticks.log
	python3 -I whine.py $(OUT) | tee $(OUT)/whine.log
	@! grep -q FAIL $(OUT)/run.log $(OUT)/ticks.log $(OUT)/whine.log && echo PASS
obj_sys/audio_out.sv: ../../sys/audio_out.sv
	@mkdir -p obj_sys
	sed -e 's/^\(\t\+reg .*\) = 0;$$/\1;/' $< > $@
obj_dir/Vtb_whine: $(SRCS)
	$(VERILATOR) $(VF) -DSLOW_W=16 --Mdir obj_dir $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
obj_fast/Vtb_whine: $(SRCS)
	$(VERILATOR) $(VF) -DSLOW_W=8 --Mdir obj_fast $(SRCS) > build_fast.log 2>&1 || (tail -30 build_fast.log; false)
