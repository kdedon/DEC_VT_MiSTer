# emu-level bench: DEC_VT.sv with the scripted HPS, SDRAM and DDR3 models.
#   make         ring and burn image, early S1 mount (S1 at 30 ms)
#   make ring    ring header and magic refresh only
#   make mgl     S0 and S1 mounted the way Main runs an MGL (DC_420/DB_420):
#                the OSD entry is looked up both ways Main has done it
#                (top page only; all pages while an MGL runs)
#   make mgl-p1  the same with 21046e1's CONF_STR (S1 on page P1): the S1
#                item must miss and download the burn image as F1
#   make term    sys/f2sdram_safe_terminator in front of the port, RESET in
#                the middle of a persistence write burst (Main's reset_req at
#                a core load); the port must leave the burst and the ring
#                header and magic must be rewritten after the reset
#   make pack PACK=boot0.rom [KPACK=boot1.rom]   the images from
#                tools/mkbootrom.py as boot0.rom and boot1.rom: every part
#                where its model reads it, the LK201 ROM in the keyboard,
#                then the VT520 out of reset.  PSTATUS=<hex>: another status
#                (bit 60 with a VT420: the LK401 ROM in the keyboard).
#                RUNARGS="+modelsw=<ms> +modelto=<v>": OSD Model, then OSD Reset
VERILATOR ?= verilator
ROOT  := ../..
BLAZE ?= $(ROOT)/../blaze
ROM   ?= $(BLAZE)/roms/vt420/23-208E9-00.bin
KROM  ?= $(BLAZE)/crates/lk201/src/hardware/23-004M2-00.BIN
OBJ   ?= obj_dir
OUT   ?= out
# status: Comm1 network (bits 15:13 = 2), model VT420 (21:19 = 3), persistence Short (29:28 = 1), burn High (50:49 = 3)
STATUS ?= 00000000000000000006000010184000
include $(ROOT)/tb/emu/srcs.mk
VFLAGS := --binary --timing --timescale 1ps/1ps -O3 -j 2 --top-module tb_emu -Wno-fatal -Wno-lint -Wno-style \
  -I$(ROOT)/rtl/vt420 -I$(ROOT) +incdir+$(ROOT)/obj_dir/lint

.PHONY: all ring mgl mgl-p1 term pack clean
all: $(OBJ)/Vtb_emu $(OBJ)/rom.hex $(OBJ)/krom.hex $(OBJ)/nvr.hex
	@mkdir -p $(OUT)
	nice -n 15 $(OBJ)/Vtb_emu +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(OBJ)/nvr.hex +s0=1 +s1=30 \
	  +status=$(STATUS) +ms=$(or $(MS),400) +boot=60 +ring +burn $(RUNARGS) | tee $(OUT)/emu.log
	@grep -q "^PASS" $(OUT)/emu.log

ring: $(OBJ)/Vtb_emu $(OBJ)/rom.hex $(OBJ)/krom.hex $(OBJ)/nvr.hex
	@mkdir -p $(OUT)
	nice -n 15 $(OBJ)/Vtb_emu +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(OBJ)/nvr.hex +s0=1 \
	  +status=00000000000000000000000000184000 +ms=$(or $(MS),250) +ring | tee $(OUT)/ring.log
	@grep -q "^PASS" $(OUT)/ring.log

mgl: $(OBJ)/Vtb_emu $(OBJ)/rom.hex $(OBJ)/krom.hex $(OBJ)/nvr.hex
	@mkdir -p $(OUT)
	nice -n 15 $(OBJ)/Vtb_emu +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(OBJ)/nvr.hex +s0=1 +s1=1 +mgl +pgm \
	  +status=$(STATUS) +ms=$(or $(MS),400) +boot=60 +ring +burn $(RUNARGS) | tee $(OUT)/mgl.log
	@grep -q "^PASS" $(OUT)/mgl.log

# CONF_STR text of a revision of DEC_VT.sv
$(OBJ)/cs_%.txt:
	@mkdir -p $(OBJ)
	git -C $(ROOT) show $*:DEC_VT.sv | python3 -I -c 'import re,sys; t=sys.stdin.read(); b=t[t.index("localparam CONF_STR"):]; b=b[:b.index("};")]; print("".join(re.findall(r"\"([^\"]*)\"", b)))' > $@

mgl-p1: $(OBJ)/Vtb_emu $(OBJ)/rom.hex $(OBJ)/krom.hex $(OBJ)/nvr.hex $(OBJ)/cs_21046e1.txt
	@mkdir -p $(OUT)
	-nice -n 15 $(OBJ)/Vtb_emu +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(OBJ)/nvr.hex +s0=1 +s1=1 +mgl +pgm \
	  +mgltop +cs=$(OBJ)/cs_21046e1.txt +status=$(STATUS) +ms=$(or $(MS),80) $(RUNARGS) > $(OUT)/mgl-p1.log 2>&1
	@cat $(OUT)/mgl-p1.log | grep "hps: MGL\|FAIL\|PASS"
	@grep -q "MGL S1 -> OSD entry F1 (.*top page only): MISS" $(OUT)/mgl-p1.log
	@grep -q "FAIL: 1 MGL mounts" $(OUT)/mgl-p1.log
	@echo "mgl-p1: S1 on page P1 misses as on the board"

term: $(OBJ)/term/Vtb_emu $(OBJ)/rom.hex $(OBJ)/krom.hex $(OBJ)/nvr.hex
	@mkdir -p $(OUT)
	nice -n 15 $(OBJ)/term/Vtb_emu +rom=$(OBJ)/rom.hex +krom=$(OBJ)/krom.hex +nvr=$(OBJ)/nvr.hex +s0=1 \
	  +status=00000000000000000000000010184000 +ms=$(or $(MS),320) +ring +rstburst=$(or $(RSTMS),40) $(RUNARGS) | tee $(OUT)/term.log
	@grep -q "^PASS" $(OUT)/term.log

# status: Comm1 network, model VT520 (bits 21:19 = 5); erased NVR on S0 (no
# 3 s wait for a mount); the download takes 0.37 s
pack: $(OBJ)/Vtb_emu $(OBJ)/pack.hex $(if $(KPACK),$(OBJ)/kpack.hex)
	@mkdir -p $(OUT)
	nice -n 15 $(OBJ)/Vtb_emu +rom=$(OBJ)/pack.hex +romsz=$$(stat -c %s $(PACK)) +pack +s0=1 $(if $(KPACK),+kpack=$(OBJ)/kpack.hex) \
	  +status=$(or $(PSTATUS),00000000000000000000000000284000) +ms=$(or $(MS),450) +boot=$(or $(BOOT),420) $(RUNARGS) | tee $(OUT)/pack.log
	@grep -q "^PASS" $(OUT)/pack.log
$(OBJ)/pack.hex: $(PACK)
	@mkdir -p $(OBJ)
	python3 -I $(ROOT)/tb/core/mkhex.py $< $@
$(OBJ)/kpack.hex: $(KPACK)
	@mkdir -p $(OBJ)
	python3 -I $(ROOT)/tb/core/mkhex.py $< $@

$(ROOT)/obj_dir/sdram/sdram.sv $(ROOT)/obj_dir/lint/build_id.v:
	$(MAKE) -C $(ROOT) obj_dir/sdram/sdram.sv obj_dir/lint/build_id.v

$(OBJ)/Vtb_emu: $(EMU_SRCS) $(ROOT)/obj_dir/sdram/sdram.sv $(ROOT)/obj_dir/lint/build_id.v
	@mkdir -p $(OBJ)
	$(VERILATOR) $(VFLAGS) --Mdir $(OBJ) $(EMU_SRCS) > $(OBJ)/build.log 2>&1 || (tail -40 $(OBJ)/build.log; false)
$(OBJ)/term/Vtb_emu: $(EMU_SRCS) $(ROOT)/sys/f2sdram_safe_terminator.sv $(ROOT)/obj_dir/sdram/sdram.sv $(ROOT)/obj_dir/lint/build_id.v
	@mkdir -p $(OBJ)/term
	$(VERILATOR) $(VFLAGS) -Wno-PROCASSWIRE -DTERM --Mdir $(OBJ)/term $(ROOT)/sys/f2sdram_safe_terminator.sv $(EMU_SRCS) > $(OBJ)/term/build.log 2>&1 || (tail -40 $(OBJ)/term/build.log; false)
$(OBJ)/rom.hex: $(ROM)
	@mkdir -p $(OBJ)
	python3 -I $(ROOT)/tb/core/mkhex.py $< $@
$(OBJ)/krom.hex: $(KROM)
	@mkdir -p $(OBJ)
	python3 -I $(ROOT)/tb/core/mkhex.py $< $@
$(OBJ)/nvr.hex:
	@mkdir -p $(OBJ)
	python3 -I $(ROOT)/tb/core/mkhex.py --nvr $(BLAZE)/src/machine/vt420/mod.rs $@
clean:
	rm -rf $(OBJ) $(OUT)
