include $(ROOT)/srcs.mk
EMU_SRCS := $(addprefix $(ROOT)/,$(CORE_SRCS) $(SHELL_SRCS) tb/common/altddio_out.sv tb/core/sdram_model.sv sys/video_freak.sv sys/math.sv DEC_VT.sv) \
  $(ROOT)/tb/emu/emu_sim.sv $(ROOT)/tb/emu/tb_emu.sv
