# Host-port bit rates: every SCN2681 rate (both ACR sets, C/T 38400) and
# every VT5xx comm rate; prints PASS when all are within 0.5 % and every
# round trip is clean.
VERILATOR ?= verilator
SRCS := ../../rtl/shell/vuart.sv ../../rtl/vt420/scn2681_chan.sv ../../rtl/vt420/scn2681.sv ../../rtl/vt520/vt520_comm.sv tb_baud.sv
all: obj_dir/Vtb_baud
	nice -n 15 ./obj_dir/Vtb_baud | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_baud: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --top-module tb_baud -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
