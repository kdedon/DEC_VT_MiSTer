VERILATOR ?= verilator
SRCS := ../../rtl/vt420/scn2681_chan.sv ../../rtl/vt420/scn2681.sv ../../rtl/vt340/scn2641.sv ../../rtl/shell/vuart.sv tb_vuart.sv
all: obj_dir/Vtb_vuart
	nice -n 15 ./obj_dir/Vtb_vuart | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_vuart: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 -j 2 --top-module tb_vuart -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
