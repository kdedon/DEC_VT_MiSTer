# vt340_bmem + vt_sdram bitmap port on the SDRAM model: random Adder group
# writes/reads and scan-out rows against a reference, a code-fill client on
# port 0.  make [ARGS=+ops=N]
VERILATOR ?= verilator
R := ../..
SRCS := $(R)/rtl/shell/sdram_bm.sv $(R)/rtl/shell/cdc_bit_sync.sv $(R)/rtl/shell/vt_sdram.sv \
        $(R)/rtl/vt340/vt340_bmem.sv ../common/altddio_out.sv ../core/sdram_model.sv tb_vt340_bmem.sv
ARGS ?=
all: obj_dir/Vtb_vt340_bmem
	nice -n 15 ./obj_dir/Vtb_vt340_bmem $(ARGS) | tee run.log
	@grep -q '^PASS' run.log
obj_dir/Vtb_vt340_bmem: $(SRCS)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --top-module tb_vt340_bmem -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
clean:
	rm -rf obj_dir run.log build.log
