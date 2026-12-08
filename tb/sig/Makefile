# 7FF6 signature sequencer against the reference self-test vectors.
VERILATOR ?= verilator
SRCS := ../../rtl/vt420/dc7166_sig.sv tb_sig.sv
all: obj_dir/Vtb_sig
	./obj_dir/Vtb_sig | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_sig: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ns/1ps -O2 -j 2 --top-module tb_sig -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
clean:
	rm -rf obj_dir run.log build.log
