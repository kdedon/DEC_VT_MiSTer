# Serial bridge benches: the ring engine (several N x S layouts), the
# pin UART, and vt_ports as the emu wires it (Comm1/Comm2 on the network).  Each run prints PASS; the target checks every run passed.
VERILATOR ?= verilator
RTL := ../../rtl/shell/serial
VFLAGS := --binary --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style
RINGS := 4x2 24x0 30x0 15x1 7x2 1x0 2x1

.PHONY: all ring uart ports
all: ring uart ports

ring: $(foreach v,$(RINGS),obj_ring_$(v)/Vtb_ring)
	: > ring.log
	for v in $(RINGS); do nice -n 15 ./obj_ring_$$v/Vtb_ring | tee -a ring.log; done
	@test $$(grep -c '^PASS' ring.log) -eq $(words $(RINGS)) && echo "ring: PASS"

obj_ring_%/Vtb_ring: $(RTL)/mstr_serial_ring.sv tb_ring.sv
	@mkdir -p $(dir $@)
	$(VERILATOR) $(VFLAGS) --Mdir $(dir $@) --top-module tb_ring -GN=$(word 1,$(subst x, ,$*)) -GSZ=$(word 2,$(subst x, ,$*)) $^ > $(dir $@)build.log 2>&1 || (tail -30 $(dir $@)build.log; false)

uart: obj_uart/Vtb_pin_uart
	nice -n 15 ./obj_uart/Vtb_pin_uart | tee uart.log
	@grep -q '^PASS' uart.log && echo "uart: PASS"

obj_uart/Vtb_pin_uart: $(RTL)/mstr_pin_uart.sv tb_pin_uart.sv
	@mkdir -p $(dir $@)
	$(VERILATOR) $(VFLAGS) --Mdir $(dir $@) --top-module tb_pin_uart $^ > $(dir $@)build.log 2>&1 || (tail -30 $(dir $@)build.log; false)

SHELL_RTL := ../../rtl/shell
ports: obj_ports/Vtb_ports
	nice -n 15 ./obj_ports/Vtb_ports | tee ports.log
	@grep -q '^PASS' ports.log && echo "ports: PASS"

obj_ports/Vtb_ports: $(SHELL_RTL)/port_router.sv $(SHELL_RTL)/vuart.sv $(RTL)/mstr_serial_ring.sv $(SHELL_RTL)/vt_ports.sv tb_ports.sv ../core/vtpeer.cpp
	@mkdir -p $(dir $@)
	$(VERILATOR) $(VFLAGS) --Mdir $(dir $@) --top-module tb_ports $(filter %.sv,$^) $(abspath ../core/vtpeer.cpp) > $(dir $@)build.log 2>&1 || (tail -30 $(dir $@)build.log; false)
