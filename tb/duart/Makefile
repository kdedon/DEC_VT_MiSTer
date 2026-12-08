VERILATOR ?= verilator
SRCS := ../../rtl/vt420/scn2681_chan.sv ../../rtl/vt420/scn2681.sv tb_duart.sv
all: obj_dir/Vtb_duart
	nice -n 15 ./obj_dir/Vtb_duart | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_duart: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --top-module tb_duart -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
