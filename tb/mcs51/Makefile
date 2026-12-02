# CPU differential bench: RTL (tb_mcs51) against iss51.py on random programs.
#   make            alu and irq suites
#   make N=200      more seeds
#   make xch        XCH A,P1 with and without XCH_PORT_LATCH
VERILATOR ?= verilator
ROOT := ../..
N ?= 40
SRCS := $(ROOT)/rtl/mcs51/mcs51_tmr.sv $(ROOT)/rtl/mcs51/mcs51_uart.sv $(ROOT)/rtl/mcs51/mcs51.sv tb_mcs51.sv
VFLAGS := --binary --timing --timescale 1ns/1ps -O3 -j 2 --top-module tb_mcs51 -Wno-fatal -Wno-lint -Wno-style

.PHONY: all run xch clean
all: run xch

obj_dir/Vtb_mcs51: $(SRCS)
	$(VERILATOR) $(VFLAGS) --Mdir obj_dir $(SRCS) > obj_dir.log 2>&1 || (tail -30 obj_dir.log; false)

run: obj_dir/Vtb_mcs51
	nice -n 15 python3 -I run_diff.py obj_dir/Vtb_mcs51 out 1 $(N) alu
	nice -n 15 python3 -I run_diff.py obj_dir/Vtb_mcs51 out 1001 $(N) irq

obj_xch/Vtb_xch: $(ROOT)/rtl/mcs51/mcs51_tmr.sv $(ROOT)/rtl/mcs51/mcs51_uart.sv $(ROOT)/rtl/mcs51/mcs51.sv tb_xch.sv
	mkdir -p obj_xch && $(VERILATOR) --binary --timing --timescale 1ns/1ps --top-module tb_xch -Wno-fatal -Wno-lint -Wno-style --Mdir obj_xch $^ > obj_xch/build.log 2>&1 || (tail -30 obj_xch/build.log; false)

xch: obj_xch/Vtb_xch
	obj_xch/Vtb_xch

clean:
	rm -rf obj_dir out obj_dir.log obj_xch
