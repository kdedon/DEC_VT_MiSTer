# vt340_adder unit bench.  make            the committed snippet (snip.ev)
#   make run EV=<file> [ROM=<VT340.rom>] [ARGS=+iddok]   a full model stream:
#   awk '$2=="B" && $4~/^A[RW]$/ {print $1, substr($4,2,1), $5, $6}
#        $2=="B" && $4=="CW" {print $1, "C", 72, $6}' model.bus > EV
VERILATOR ?= verilator
SRCS := ../../rtl/vt340/vt340_walk.sv ../../rtl/vt340/vt340_adder.sv ../../rtl/vt340/vt340_video.sv tb_vt340_adder.sv
EV   ?= snip.ev
ARGS ?= +mask=DFFC
HEX  := python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\\n'%b for b in open(sys.argv[1],'rb').read()))"
SD_SRCS := ../../rtl/shell/sdram_bm.sv ../../rtl/shell/cdc_bit_sync.sv ../../rtl/shell/vt_sdram.sv \
           ../../rtl/vt340/vt340_bmem.sv ../common/altddio_out.sv ../core/sdram_model.sv
all: obj_dir/Vtb_vt340_adder obj_sd/Vtb_vt340_adder
	./obj_dir/Vtb_vt340_adder +ev=snip.ev +mask=DFFC | tee run.log
	@grep -q '^PASS' run.log
	./obj_sd/Vtb_vt340_adder +ev=snip.ev +mask=DFFC | tee run_sd.log
	@grep -q '^PASS' run_sd.log
# scroll region edges (plain and SDRAM): make scroll
SCR := out
scroll: obj_dir/Vtb_vt340_adder obj_sd/Vtb_vt340_adder
	mkdir -p $(SCR) && python3 -I scrcol.py gen $(SCR)
	for o in obj_dir obj_sd; do nice -n 15 ./$$o/Vtb_vt340_adder +ev=$(SCR)/scr.ev +mask=0000 \
	  +bmin=$(SCR)/in.pgm +bmout=$(SCR)/out.pgm > $(SCR)/$$o.log && python3 -I scrcol.py check $(SCR) || exit 1; done
# the same through vt340_bmem and the SDRAM model: make run-sd EV=...
run-sd: obj_sd/Vtb_vt340_adder
	$(if $(ROM),$(HEX) $(ROM) obj_sd/rom.hex)
	nice -n 15 ./obj_sd/Vtb_vt340_adder +ev=$(EV) $(if $(ROM),+rom=obj_sd/rom.hex) $(ARGS)
obj_sd/Vtb_vt340_adder: $(SRCS) $(SD_SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --top-module tb_vt340_adder -DSDRAM -Wno-fatal -Wno-lint -Wno-style --Mdir obj_sd $(SD_SRCS) $(SRCS) > build_sd.log 2>&1 || (tail -30 build_sd.log; false)
run: obj_dir/Vtb_vt340_adder
	$(if $(ROM),$(HEX) $(ROM) obj_dir/rom.hex)
	nice -n 15 ./obj_dir/Vtb_vt340_adder +ev=$(EV) $(if $(ROM),+rom=obj_dir/rom.hex) $(ARGS)
obj_dir/Vtb_vt340_adder: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --top-module tb_vt340_adder -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
