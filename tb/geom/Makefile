# Screen size words: from DC7166 register writes (tb_geom) and from the
# VT520 firmware's session blocks (tb_vt5xx_geom), as the firmware makes them.
VERILATOR ?= verilator
VFLAGS := --binary --timing --timescale 1ns/1ps -O2 -j 2 -Wno-fatal -Wno-lint -Wno-style
SRCS := ../../rtl/vt420/dc7166_regs.sv ../../rtl/vt420/dc7166_geom.sv tb_geom.sv
SRCS5 := ../../rtl/vt520/vt5xx_geom.sv tb_vt5xx_geom.sv
all: obj_dir/Vtb_geom obj_5xx/Vtb_vt5xx_geom
	./obj_dir/Vtb_geom | tee run.log
	./obj_5xx/Vtb_vt5xx_geom | tee run5xx.log
	@grep -q '^PASS' run.log && grep -q '^PASS' run5xx.log
obj_dir/Vtb_geom: $(SRCS)
	$(VERILATOR) $(VFLAGS) --top-module tb_geom $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
obj_5xx/Vtb_vt5xx_geom: $(SRCS5)
	$(VERILATOR) $(VFLAGS) --Mdir obj_5xx --top-module tb_vt5xx_geom $(SRCS5) > build5xx.log 2>&1 || (tail -30 build5xx.log; false)
clean:
	rm -rf obj_dir obj_5xx run.log run5xx.log build.log build5xx.log
