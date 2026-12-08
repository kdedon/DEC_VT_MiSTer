VERILATOR ?= verilator
SRCS := ../../rtl/vt420/er5911.sv ../../rtl/vt420/nvr_sd.sv tb_nvr.sv
all: obj_dir/Vtb_nvr i2c x2804 guard
	./obj_dir/Vtb_nvr | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_nvr: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ns/1ps -O2 --top-module tb_nvr -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
i2c: obj_dir_i2c/Vtb_i2c
	./obj_dir_i2c/Vtb_i2c | tee i2c.log
	@grep -q '^PASS' i2c.log
obj_dir_i2c/Vtb_i2c: ../../rtl/vt520/i2c_24c16.sv tb_i2c.sv
	$(VERILATOR) --binary --timing --timescale 1ns/1ps -O2 --Mdir obj_dir_i2c --top-module tb_i2c -Wno-fatal -Wno-lint -Wno-style $^ > i2c_build.log 2>&1 || (tail -30 i2c_build.log; false)
x2804: obj_dir_x2804/Vtb_x2804
	./obj_dir_x2804/Vtb_x2804 | tee x2804.log
	@grep -q '^PASS' x2804.log
obj_dir_x2804/Vtb_x2804: ../../rtl/vt340/x2804.sv ../../rtl/vt420/nvr_sd.sv tb_x2804.sv
	$(VERILATOR) --binary --timing --timescale 1ns/1ps -O2 --Mdir obj_dir_x2804 --top-module tb_x2804 -Wno-fatal -Wno-lint -Wno-style $^ > x2804_build.log 2>&1 || (tail -30 x2804_build.log; false)
guard: obj_dir_guard/Vtb_guard
	./obj_dir_guard/Vtb_guard | tee guard.log
	@grep -q '^PASS' guard.log
obj_dir_guard/Vtb_guard: ../../rtl/vt420/nvr_sd.sv tb_guard.sv
	$(VERILATOR) --binary --timing --timescale 1ns/1ps -O2 --Mdir obj_dir_guard --top-module tb_guard -Wno-fatal -Wno-lint -Wno-style $^ > guard_build.log 2>&1 || (tail -30 guard_build.log; false)
