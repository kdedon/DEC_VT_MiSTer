VERILATOR ?= verilator
SRCS := ../../rtl/vsxxx/vsxxx_ser.sv ../../rtl/vsxxx/vsxxx_mouse.sv tb_vsxxx.sv
all: obj_dir/Vtb_vsxxx
	nice -n 15 ./obj_dir/Vtb_vsxxx | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_vsxxx: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --top-module tb_vsxxx -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
