# Keyboard light overlay bench: lk_led_ovl on 800x240, 1280x1024, 1024x768
# and 1224x304 rasters, sizes changed mid-frame, ce_pix every clock and every
# 4th, hblank/vblank or DE only, LK and PC lights.  Checks the delay,
# pass-through and the panel; ledovl.py compares the panels across runs and
# writes PNGs to $(OUT).
VERILATOR ?= verilator
OUT ?= out
SRCS := ../../rtl/lk201/lk_led_ovl.sv tb_ledovl.sv
VF := --binary --timing --timescale 1ns/1ps -O2 --top-module tb_ledovl -Wno-fatal -Wno-lint -Wno-style
SIM = nice -n 15 obj_dir/Vtb_ledovl
.PHONY: all
all: obj_dir/Vtb_ledovl
	@mkdir -p $(OUT)
	{ $(SIM) +cediv=1 +out=$(OUT) && $(SIM) +cediv=4 +out=$(OUT) && $(SIM) +cediv=1 +deonly +out=$(OUT) \
	  && $(SIM) +cediv=1 +pc +out=$(OUT) && $(SIM) +cediv=4 +deonly +pc +out=$(OUT); } | tee $(OUT)/run.log
	python3 -I ledovl.py $(OUT) | tee $(OUT)/ledovl.log
	@! grep -q FAIL $(OUT)/run.log $(OUT)/ledovl.log && [ `grep -c PASS $(OUT)/run.log` = 5 ] && echo PASS
obj_dir/Vtb_ledovl: $(SRCS)
	$(VERILATOR) $(VF) --Mdir obj_dir $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
