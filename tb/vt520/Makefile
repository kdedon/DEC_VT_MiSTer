# VT520 machine bench.  make MS=<ms> OUT=<dir> OBJ=<dir>
# ROM and factory NVR (user supplied) from BLAZE (default ../../../blaze).
VERILATOR ?= verilator
ROOT  := ../..
BLAZE ?= $(ROOT)/../blaze
ROM   ?= $(BLAZE)/roms/vt520/23-010ED-00.bin
NVR   ?= $(BLAZE)/roms/vt520/nvr-factory.bin
MS    ?= 2000
REFS  ?= 12
OUT   ?= out
OBJ   ?= obj_dir
SRCS := $(ROOT)/rtl/mcs51/mcs51_tmr.sv $(ROOT)/rtl/mcs51/mcs51_uart.sv $(ROOT)/rtl/mcs51/mcs51.sv \
        $(ROOT)/rtl/vt520/i2c_24c16.sv $(ROOT)/rtl/vt520/vt520_kbd.sv $(ROOT)/rtl/vt520/vt520_comm.sv $(ROOT)/rtl/vt520/ps2_set3.sv $(ROOT)/rtl/vt520/vt520_video.sv $(ROOT)/rtl/vt420/dc7166_geom.sv $(ROOT)/rtl/vt520/vt5xx_tone.sv $(ROOT)/rtl/vt520/vt5xx_geom.sv $(ROOT)/rtl/vt520/vt520_core.sv $(ROOT)/rtl/shell/bram_pool.sv tb_vt520.sv
# SDRAM=1: DRAM through rom_sdram and the SDRAM model (tb/core) instead of an array
ifeq ($(SDRAM),1)
SRCS += $(ROOT)/rtl/shell/sdram_bm.sv $(ROOT)/rtl/shell/cdc_bit_sync.sv $(ROOT)/rtl/shell/vt_sdram.sv \
        $(ROOT)/rtl/shell/sdram_check.sv $(ROOT)/rtl/shell/rom_sdram.sv ../common/altddio_out.sv ../core/sdram_model.sv
DEFS := -DSDRAM
endif
VFLAGS := $(DEFS) --binary --timing --timescale 1ps/1ps -O3 -j 2 --top-module tb_vt520 -Wno-fatal -Wno-lint -Wno-style \
          --x-initial unique --x-assign unique -CFLAGS -O2
# PROF=gen: a profiling build; PROF=use: built with the profile its run left in OBJ
VFLAGS += $(if $(filter gen,$(PROF)),-CFLAGS -fprofile-generate -LDFLAGS -fprofile-generate)
VFLAGS += $(if $(filter use,$(PROF)),-CFLAGS -fprofile-use -CFLAGS -fprofile-correction -CFLAGS -Wno-missing-profile)

.PHONY: run clean
run: $(OBJ)/Vtb_vt520 $(OBJ)/rom.hex $(OBJ)/nvr.hex
	@mkdir -p $(OUT)
	nice -n 15 $(OBJ)/Vtb_vt520 +verilator+rand+reset+0 +rom=$(OBJ)/rom.hex +nvr=$(OBJ)/nvr.hex \
	  +ms=$(MS) +trace=$(OUT)/regs.log $(RUNARGS) | tee $(OUT)/run.log
# NETD=1: Comm1's +ssu host is vt-netd (netd_core.cpp) instead of ssu_host.c
ifeq ($(NETD),1)
HOSTSRC = $(abspath $(ROOT)/tools/vt-netd/vt_net.cpp $(ROOT)/tools/vt-netd/vt_ssu.cpp ../common/netd_host.cpp netd_core.cpp)
VFLAGS += -CFLAGS -I$(abspath $(ROOT)/tools/vt-netd) -CFLAGS -I$(abspath ../common) -LDFLAGS -ldl
else
HOSTSRC = $(abspath ssu_host.c)
endif
$(OBJ)/Vtb_vt520: $(SRCS) ../common/snapfork.cpp $(HOSTSRC)
	@mkdir -p $(OBJ)
	$(VERILATOR) $(VFLAGS) --Mdir $(OBJ) $(SRCS) $(abspath ../common/snapfork.cpp) $(HOSTSRC) > $(OBJ)/build.log 2>&1 || (tail -40 $(OBJ)/build.log; false)
$(OBJ)/rom.hex: $(ROM)
	@mkdir -p $(OBJ)
	python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\n'%b for b in open(sys.argv[1],'rb').read()))" $< $@
$(OBJ)/nvr.hex: $(NVR)
	@mkdir -p $(OBJ)
	python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\n'%b for b in open(sys.argv[1],'rb').read()))" $< $@
$(ROOT)/obj_dir/sdram/sdram.sv:
	$(MAKE) -C $(ROOT) obj_dir/sdram/sdram.sv
clean:
	rm -rf $(OBJ) $(OUT)

# Reference trace: vt520-port's run520 patched (run520t.patch: RTRACE register
# trace, RSYNC=1 bench timing, PCF/PCT PC window, IW IRAM watch) in REFDIR;
# ref.ppm / ref.txt are the screen at REFS seconds.
PORT   ?= $(HOME)/git/vterm/vt520-port
REFDIR ?= ref
# run520's sources in vt520-port (its Makefile RUN520SRC): the VT520 model
# and the video model (vmodel.c) live in tools/i51.
I51     = $(PORT)/tools/i51
RSRC    = $(I51)/tasklog.c $(I51)/kbd.c $(I51)/i2c.c $(I51)/p1.c $(I51)/p3.c $(I51)/raster.c \
          $(PORT)/src/platform/scrdump.c $(PORT)/src/xmem.c
RINC    = -I$(I51) -I$(PORT)/src/include -I$(PORT)/src/hal -I$(PORT)/src/platform
# 132 columns: the font builder draws 6-dot glyphs in pixels 0-5 (pixel 6 is
# the 7th, blank dot); double width doubles 3-dot halves.  run520 takes 1-7.
NARROW  = sed -i -e 's/v = vdbl5\[(fl \& RC_DWHI) ? v >> 5 : v \& 31\];/v = (mode \& RZ_NARROW) ? vdbl5[(fl \& RC_DWHI) ? (v >> 3) \& 7 : v \& 7] : vdbl5[(fl \& RC_DWHI) ? v >> 5 : v \& 31];/' \
          -e 's/v = (u16)((v >> 2) \& 0x7F);/v = (u16)((v >> 3) \& 0x7E);/'
# Soft cells (BC): line L at {C1[7:4], L, C0} of page 6, pixels 8-9 at
# 50h + C0/2 (the DECDLD writer 0:C675, cell writer 0:06D3)
SOFT    = sed -i -e 's/^\t\tpg = (u8)(((c->fl \& CF_SOFT) ? 2 : 0) + ((ch >> 4) \& 1));/\t\tpg = (u8)((ch >> 4) \& 1);\n\t\tif (c->fl \& CF_SOFT) { pg = 2; slot = ch; }/' \
          -e 's/if (slot >= 0x50 || (f = fontram\[pg\]) == 0)/if ((slot >= 0x50 \&\& pg != 2) || (f = fontram[pg]) == 0)/' \
          -e 's/r->gm = f + (u16)((ch \& 15) \* 0x800 + slot);/r->gm = f + (u16)((pg == 2 ? c->sel >> 4 : ch \& 15) * 0x800 + slot);/'
# CPU writes to the font pages mark their blocks (as the C900 port's xdata.c)
FMARK   = sed -i 's/^\txpage\[mem_page\]\[a - 0x8000\] = v;/&\n\tif (xfont_slot[mem_page]) XFONT_MARK(xfont_slot[mem_page] - 1, a - 0x8000);/'
.PHONY: ref
ref:
	mkdir -p $(REFDIR)/inc
	patch -s -o $(REFDIR)/run520t.c $(I51)/run520.c run520t.patch
	$(FMARK) $(REFDIR)/run520t.c
	grep -q 'XFONT_MARK(xfont_slot' $(REFDIR)/run520t.c
	cp $(I51)/vmodel.c $(REFDIR)/inc/ && $(NARROW) $(REFDIR)/inc/vmodel.c && $(SOFT) $(REFDIR)/inc/vmodel.c
	grep -q 'v >> 3) & 0x7E' $(REFDIR)/inc/vmodel.c
	grep -q 'c->sel >> 4' $(REFDIR)/inc/vmodel.c
	gcc -O2 -w $(RINC) -o $(REFDIR)/run520t $(I51)/i51.c $(REFDIR)/run520t.c $(REFDIR)/inc/vmodel.c \
	  $(I51)/asic.c $(RSRC) $(PORT)/src/hal/host/xmem_pages.c
	cd $(REFDIR) && RSYNC=1 RTRACE=regs.log ./run520t -r $(abspath $(BLAZE))/roms/vt520/23-010ED-00.bin \
	  -n $(abspath $(BLAZE))/roms/vt520/nvr-factory.bin -s $(REFS) -p ref.ppm -t ref.txt

# VT525 reference (run525.patch on copies of xmem.h, xmem_pages.c, vmodel.c):
# DRAM pages 0-15 and 20-23, VT_CF=1 adds each cell's attribute and
# colour (7FCF) to the text dump; T0 every 1238 dots (35.00 kHz, the VT525
# time of day).  Inputs: REF525ARGS (run520 options).
R525 ?= ref525
.PHONY: ref525
ref525:
	mkdir -p $(R525)/inc
	patch -s -o $(R525)/run520t.c $(I51)/run520.c run520t.patch
	$(FMARK) $(R525)/run520t.c
	sed -i -e 's/s_t0 = 2266/s_t0 = 2476/' -e 's/s_t0 += 2266/s_t0 += 2476/' $(R525)/run520t.c
	test "$$(grep -c 2476 $(R525)/run520t.c)" = 2
	cp $(PORT)/src/include/xmem.h $(PORT)/src/hal/host/xmem_pages.c $(I51)/vmodel.c $(R525)/inc/
	cd $(R525)/inc && patch -s -p0 < $(CURDIR)/run525.patch
	$(SOFT) $(R525)/inc/vmodel.c
	grep -q 'c->sel >> 4' $(R525)/inc/vmodel.c
	gcc -O2 -w -I$(R525)/inc $(RINC) '-DPRESENT(i)=((i) < 16 || ((i) >= 32 && (i) < 36))' -o $(R525)/run525 \
	  $(I51)/i51.c $(R525)/run520t.c $(R525)/inc/vmodel.c $(I51)/asic.c $(RSRC) $(R525)/inc/xmem_pages.c
	cd $(R525) && RSYNC=1 RTRACE=regs.log VT_CF=1 ./run525 -r $(abspath $(BLAZE))/roms/vt525/23-011ED-00.bin \
	  -n $(abspath $(BLAZE))/roms/vt525/nvr-factory.bin -s $(REFS) -p ref.ppm -t ref.txt $(REF525ARGS)
# VT510 reference: run510.patch on run520t.c (VT510 register decode at
# 7FC0-7FFF, P3.4 hsync / P3.2 INT0 / P3.3 INT1 pins, P1.0 busy pulse,
# transmitter status, 65 clocks per machine cycle) and run510inc.patch on
# copies of i51.c (bank = P1.5-7 reversed, 16-bit T0 counter), vmodel.c
# (line table at X:0000) and asic.c.  R510NVR: 2 KB image (erased: NVR Error).
R510    ?= ref510
# VT510 DRAM page 2 (window and linear blits) is the low 32 KB of XDATA
LOW510  = sed -i 's/^\txmem_pages_init();/&\n\txpage[2] = xram;/'
R510NVR ?= $(R510)/ff.nvr
.PHONY: ref510
ref510:
	mkdir -p $(R510)/inc
	patch -s -o $(R510)/run520t.c $(I51)/run520.c run520t.patch
	$(FMARK) $(R510)/run520t.c
	patch -s -o $(R510)/run510.c $(R510)/run520t.c run510.patch
	$(LOW510) $(R510)/run510.c
	grep -q 'xpage\[2\] = xram' $(R510)/run510.c
	cp $(I51)/i51.c $(I51)/vmodel.c $(I51)/asic.c $(R510)/inc/
	cd $(R510)/inc && patch -s -p0 < $(CURDIR)/run510inc.patch
	$(NARROW) $(R510)/inc/vmodel.c
	grep -q 'v >> 3) & 0x7E' $(R510)/inc/vmodel.c
	gcc -O2 -w -I$(R510)/inc $(RINC) -o $(R510)/run510 $(R510)/inc/i51.c $(R510)/run510.c \
	  $(R510)/inc/vmodel.c $(R510)/inc/asic.c $(RSRC) $(PORT)/src/hal/host/xmem_pages.c
	test -f $(R510NVR) || python3 -I -c "open('$(R510NVR)','wb').write(b'\xff'*2048)"
	cd $(R510) && RSYNC=1 RTRACE=regs.log ./run510 -r $(abspath $(BLAZE))/roms/vt510/23-032ED-00.bin \
	  -n $(abspath $(R510NVR)) -s $(REFS) -p ref.ppm -t ref.txt $(REF510ARGS)

# VT510 erase after DECALN (tab510.in on Comm1 from 13 s): the firmware
# erases its page memory (low XDATA) with linear blits on page 2.  Rows 0-23
# must equal tab510.txt (ref510): no 'E' left in the cursor cell or after
# tabs (the cursor redraws the cell from page memory).
T510T ?= t510tab
.PHONY: test510tab
test510tab:
	mkdir -p $(T510T)
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt510 $(T510T)/vt510.nvr > /dev/null
	$(MAKE) run OBJ=$(T510T)/obj OUT=$(T510T)/b MS=13600 ROM=$(BLAZE)/roms/vt510/23-032ED-00.bin NVR=$(T510T)/vt510.nvr \
	  RUNARGS='+vt510 +ppm=$(abspath $(T510T))/b/f +every=100000 +txt=$(T510T)/b/end.txt +comm=13000,$(CURDIR)/tab510.in'
	python3 -I -c "import sys; \
	  got = [l[3:].rstrip().rstrip('|').rstrip() for l in open(sys.argv[1])]; \
	  exp = open(sys.argv[2]).read().splitlines(); exp += [''] * (24 - len(exp)); \
	  bad = [i for i, e in enumerate(exp) if got[i] != e]; \
	  print('test510tab:', 'FAIL rows %s: %s' % (bad, [got[i] for i in bad]) if bad else 'ok'); sys.exit(1 if bad else 0)" \
	  $(T510T)/b/end.txt tab510.txt

# Erased NVR (all 0xFF, a new 24C16): power-up with the defaults and
# "Selftest OK" (frame at 12.5 s), then Set-Up > Session > Save settings for
# all (nvrall.keys).  The saved array must equal NVRREF byte for byte.
# VT525: ROM=<23-011ED-00> NVRREF=<vt525 factory image> NVRARGS=+vt525.
TNVR   ?= tnvr
NVRREF ?= $(BLAZE)/roms/vt520/nvr-factory.bin
NVRMS  ?= 20000
.PHONY: testnvr
testnvr:
	mkdir -p $(TNVR)/b
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt520 $(TNVR)/erased.nvr > /dev/null
	$(MAKE) run OBJ=$(TNVR)/obj OUT=$(TNVR)/b MS=$(NVRMS) NVR=$(TNVR)/erased.nvr \
	  RUNARGS='$(NVRARGS) +ppm=$(abspath $(TNVR))/b/f +snap=12500 +keys=$(CURDIR)/nvrall.keys +nvrout=$(abspath $(TNVR))/b/nvr.hex'
	python3 -I nvrchk.py $(TNVR)/b/f_12500.txt $(TNVR)/b/nvr.hex $(NVRREF) $(TNVR)/b/saved.nvr

# Network geometry per comm port: Port Select S1-S3 on comm1-3 (S4 off);
# at 13 s Comm2 gets DECCOLM + DECSNLS 36 and Comm3 DECSNLS 48.  The bench
# logs vt5xx_geom's port words: 80x24 on all three after the self-test,
# then comm2 132x36 and comm3 80x48 (sessions 2 and 3, not the active one).
TNAWS ?= tnaws
NAWS_BOOT = 'geometry comm1 80x24 comm2 80x24 comm3 80x24'
NAWS_END  = 'geometry comm1 80x24 comm2 132x36 comm3 80x48'
.PHONY: testnaws
testnaws:
	mkdir -p $(TNAWS)
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt520 --base $(NVR) --ports comm1 comm2 comm3 off $(TNAWS)/naws.nvr > /dev/null
	printf '\033[?3h\033[36*|' > $(TNAWS)/c2.in
	printf '\033[48*|' > $(TNAWS)/c3.in
	$(MAKE) run OBJ=$(TNAWS)/obj OUT=$(TNAWS)/b MS=14600 NVR=$(abspath $(TNAWS))/naws.nvr \
	  RUNARGS='+comm2=13000,$(abspath $(TNAWS))/c2.in +comm3=13000,$(abspath $(TNAWS))/c3.in' > /dev/null
	@grep 'geometry' $(TNAWS)/b/run.log
	@grep -q $(NAWS_BOOT) $(TNAWS)/b/run.log && test "$$(grep 'geometry' $(TNAWS)/b/run.log | tail -1 | cut -d: -f2-)" = " "$(NAWS_END) \
	  && echo 'testnaws: ok' || { echo 'testnaws: FAIL'; exit 1; }

# 132 columns: box, ESC#6, ESC#3/#4 (c132.in on Comm1 from 12 s) against run520
# at 14 s; cmpframe -132 must report 0 pixels.
T132 ?= t132
.PHONY: test132
test132:
	$(MAKE) ref REFDIR=$(T132)/ref REFS=1
	cd $(T132)/ref && RSYNC=1 ./run520t -s 14 -p ref.ppm -t ref.txt -c $(CURDIR)/c132.in -cd 12000 -cg 2
	$(MAKE) run OUT=$(T132)/b MS=14000 RUNARGS='+ppm=$(abspath $(T132))/b/f +every=100000 +comm=12000,$(CURDIR)/c132.in'
	python3 cmpframe.py -132 $(T132)/b/f_end.pgm $(T132)/ref/ref.ppm 16

# DECDLD (mkdld.py on Comm1 from 12 s): 8 soft glyphs through G0, G1 and
# in reverse, frame at 14 s.  dldchk.py reads the glyphs back; cmpframe
# against run520 must report 0 pixels.
TDLD ?= tdld
RRUN  = RSYNC=1 ./run520t -r $(abspath $(BLAZE))/roms/vt520/23-010ED-00.bin -n $(abspath $(BLAZE))/roms/vt520/nvr-factory.bin
.PHONY: testdld
testdld:
	mkdir -p $(TDLD)
	python3 -I mkdld.py $(TDLD)/dld.in
	$(MAKE) ref REFDIR=$(TDLD)/ref REFS=1
	cd $(TDLD)/ref && $(RRUN) -s 14 -p ref.ppm -t ref.txt -c $(abspath $(TDLD))/dld.in -cd 12000 -cg 2
	$(MAKE) run OUT=$(TDLD)/b MS=14000 RUNARGS='+ppm=$(abspath $(TDLD))/b/f +every=100000 +comm=12000,$(abspath $(TDLD))/dld.in'
	python3 -I dldchk.py $(TDLD)/b/f_end.pgm
	python3 -I cmpframe.py $(TDLD)/b/f_end.pgm $(TDLD)/ref/ref.ppm 16

# ASCII emulation (mkascii.py on Comm1 from 12 s): DECTME 5 (WYSE 60/160)
# and WYSE cursor addressing, attributes, delete line; frame at 16 s.  Then
# Set-Up (ascii.keys): "ASCII emulation" not dimmed at 17 s, its menu open
# at 19.5 s.  Both frames against run520 (0 pixels) without the dim rows
# (status line, "TVI page-flip"), which run520 draws bold.
TASC ?= tascii
.PHONY: testascii
testascii:
	mkdir -p $(TASC)
	python3 -I mkascii.py $(TASC)/ascii.in
	$(MAKE) ref REFDIR=$(TASC)/ref REFS=1
	cd $(TASC)/ref && $(RRUN) -s 16 -p ref16.ppm -t ref16.txt -c $(abspath $(TASC))/ascii.in -cd 12000 -cg 2
	cd $(TASC)/ref && $(RRUN) -s 19.5 -p ref.ppm -t ref.txt -c $(abspath $(TASC))/ascii.in -cd 12000 -cg 2 \
	  -k $$(python3 -I $(CURDIR)/keys3.py $(CURDIR)/ascii.keys)
	$(MAKE) run OUT=$(TASC)/b MS=19500 RUNARGS='+ppm=$(abspath $(TASC))/b/f +every=100000 +snap=16000,17000 \
	  +txt=$(abspath $(TASC))/b/end.txt +comm=12000,$(abspath $(TASC))/ascii.in +keys=$(CURDIR)/ascii.keys'
	python3 -I cmpframe.py -skip=0 $(TASC)/b/f_16000.pgm $(TASC)/ref/ref16.ppm 16
	python3 -I cmpdim.py $(TASC)/b/f_16000.pgm $(TASC)/b/f_16000.txt 'FDX=85' 'WYSE 60=170'
	python3 -I cmpdim.py $(TASC)/b/f_17000.pgm $(TASC)/b/f_17000.txt 'ASCII emulation=170' 'Terminal type=170'
	python3 -I cmpframe.py -skip=18 $(TASC)/b/f_end.pgm $(TASC)/ref/ref.ppm 16
	python3 -I cmpdim.py $(TASC)/b/f_end.pgm $(TASC)/b/end.txt 'TVI page-flip=85' 'Font load=170'
	grep -q 'Data lines' $(TASC)/b/end.txt && grep -q 'WYSE 160/60' $(TASC)/b/end.txt

# 42 and 53 lines (DECSNLS, 10- and 8-line rows; lines42/53.in on Comm1 from
# 12 s) against run520 at 14 s; cmpframe must report 0 pixels.
T520M ?= t520modes
.PHONY: test520modes
test520modes:
	$(MAKE) ref REFDIR=$(T520M)/ref REFS=1
	fail=0; for n in 42 53; do \
	  (cd $(T520M)/ref && RSYNC=1 ./run520t -s 14 -p r$$n.ppm -t r$$n.txt -c $(CURDIR)/lines$$n.in -cd 12000 -cg 2 > /dev/null 2>&1); \
	  $(MAKE) run OBJ=$(T520M)/obj OUT=$(T520M)/b$$n MS=14000 RUNARGS="+ppm=$(abspath $(T520M))/b$$n/f +comm=12000,$(CURDIR)/lines$$n.in" > /dev/null; \
	  echo "$$n lines:"; python3 -I cmpframe.py $(T520M)/b$$n/f_end.pgm $(T520M)/ref/r$$n.ppm $$([ $$n = 42 ] && echo 10 || echo 8) || fail=1; done; \
	echo "test520modes: $$( [ $$fail = 0 ] && echo ok || echo FAIL)"; exit $$fail

# Intensity: SGR 1 bold (sgr.in on Comm1 from 12 s, frame at 13.4 s) at 255;
# Set-Up (F3 at 13.5 s, frame at 14.8 s) unavailable items dim (85), others 170.
TDIM ?= tdim
.PHONY: testdim
testdim:
	$(MAKE) run OUT=$(TDIM) MS=14800 RUNARGS='+ppm=$(abspath $(TDIM))/f +txt=$(abspath $(TDIM))/end.txt +snap=13400 +comm=12000,$(CURDIR)/sgr.in +key=13500,04'
	python3 -I cmpdim.py $(TDIM)/f_13400.pgm $(TDIM)/f_13400.txt 'bold=255' 'under=170' 'SGR:=170'
	python3 -I cmpdim.py $(TDIM)/f_end.pgm $(TDIM)/end.txt 'ASCII emulation=85' 'Keyboard=170' 'Exit Set-Up=170'

# VT510 display modes (modes510.keys, Set-Up > Display): 36, 48 and 24
# lines, Overscan (13-line rows at 72 Hz), Refresh rate 60 Hz.  Each
# snapshot (ms:row lines) against ref510 at the same time, cmpframe -510.
T510M ?= t510modes
M510   = 14900:10 16500:8 18400:16 23700:13 26400:16
.PHONY: test510modes
test510modes:
	mkdir -p $(T510M)
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt510 $(T510M)/vt510.nvr > /dev/null
	$(MAKE) run OBJ=$(T510M)/obj OUT=$(T510M)/b MS=26700 ROM=$(BLAZE)/roms/vt510/23-032ED-00.bin NVR=$(T510M)/vt510.nvr \
	  RUNARGS='+vt510 +ppm=$(abspath $(T510M))/b/f +keys=$(CURDIR)/modes510.keys +snap=$(subst $(eval) ,$(comma),$(foreach m,$(M510),$(firstword $(subst :, ,$(m)))))'
	$(MAKE) ref510 R510=$(T510M)/r R510NVR=$(abspath $(T510M))/vt510.nvr REFS=1 > /dev/null
	K=$$(python3 -I keys3.py modes510.keys); fail=0; for m in $(M510); do t=$${m%:*}; \
	  (cd $(T510M)/r && RSYNC=1 ./run510 -r $(abspath $(BLAZE))/roms/vt510/23-032ED-00.bin -n $(abspath $(T510M))/vt510.nvr \
	    -s $$(python3 -c "print($$t / 1000)") -p s$$t.ppm -t s$$t.txt -k $$K > /dev/null 2>&1); \
	  echo "$$t ms, $${m#*:}-line rows:"; python3 -I cmpframe.py -510 $(T510M)/b/f_$$t.pgm $(T510M)/r/s$$t.ppm $${m#*:} || fail=1; done; \
	  echo "test510modes: $$( [ $$fail = 0 ] && echo ok || echo FAIL)"; exit $$fail

# VT525 colour: col525.in on Comm1 from 12 s (DECRSTS: session 1 colours 0
# and 1; blink, then DECBBSM set and blink), two windows at 12.5 s; frame
# at 13.3 s (blink shade phase).  Lower window rows 15-27 use the factory
# map at 40h; the upper window's blinking backgrounds are shaded.  cmpframe
# is informational: the reference blanks blinking cells (536 px in row 2).
T525C ?= t525col
R525D ?= $(BLAZE)/roms/vt525
.PHONY: test525col
test525col:
	$(MAKE) ref525 R525=$(T525C)/ref REFS=13.3 REF525ARGS="-c $(CURDIR)/col525.in -cd 12000 -cg 2 \
	  -k 12500:11,12550:14,12600:70,12700:~70,12750:~14,12800:~11"
	$(MAKE) run ROM=$(R525D)/23-011ED-00.bin NVR=$(R525D)/nvr-factory.bin OUT=$(T525C)/b MS=13300 \
	  RUNARGS='+vt525 +ppm=$(abspath $(T525C))/b/f +every=100000 +comm=12000,$(CURDIR)/col525.in +keys=$(CURDIR)/col525.keys'
	-python3 -I cmpframe.py $(T525C)/b/f_end.pgm $(T525C)/ref/ref.ppm 16
	python3 -I cmpcolour.py $(T525C)/b/f_end.ppm $(T525C)/ref/ref.txt $(T525C)/ref/regs.log low=15-27 bbs=1,0 ph=1

# VT525 Set-Up (F3 at 12 s, frame at 13.4 s): unavailable items (attribute
# b7, row format b5) take the dim group (index + 20h).  cmpframe is
# informational: the reference draws attribute b7 bold (331 px in row 7).
T525D ?= t525dim
.PHONY: test525dim
test525dim:
	$(MAKE) ref525 R525=$(T525D)/ref REFS=13.4 REF525ARGS="-k 12000:17,12100:~17"
	$(MAKE) run ROM=$(R525D)/23-011ED-00.bin NVR=$(R525D)/nvr-factory.bin OUT=$(T525D)/b MS=13400 \
	  RUNARGS='+vt525 +ppm=$(abspath $(T525D))/b/f +every=100000 +key=12000,04'
	-python3 -I cmpframe.py $(T525D)/b/f_end.pgm $(T525D)/ref/ref.ppm 16
	python3 -I cmpcolour.py $(T525D)/b/f_end.ppm $(T525D)/ref/ref.txt $(T525D)/ref/regs.log dim=1

# VT510 shell output on Comm1 and a second shell on Comm2 (sh1.in, sh2.in,
# from 13 s, back to back; Comm2 at the 4800 baud the firmware sets).
# Comm2 must not reach the line table: rows 0-9 must match sh510.txt
# (ref510 on sh1.in) and row 25 must be the status line.
T510 ?= t510sh
.PHONY: test510sh
test510sh:
	mkdir -p $(T510)
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt510 $(T510)/vt510.nvr > /dev/null
	$(MAKE) run OBJ=$(T510)/obj OUT=$(T510)/b MS=14800 ROM=$(BLAZE)/roms/vt510/23-032ED-00.bin NVR=$(T510)/vt510.nvr \
	  RUNARGS='+vt510 +ppm=$(abspath $(T510))/b/f +every=100000 +txt=$(T510)/b/end.txt +comm=13000,$(CURDIR)/sh1.in +comm2=13000,$(CURDIR)/sh2.in +commbit2=18056 +commgap=1'
	python3 -I -c "import sys; \
	  got = [l[3:].rstrip().rstrip('|').rstrip() for l in open(sys.argv[1])]; \
	  exp = open(sys.argv[2]).read().splitlines(); \
	  bad = [i for i, e in enumerate(exp) if got[i] != e]; \
	  ok = not bad and 'Printer' in got[25]; \
	  print('test510sh:', 'ok' if ok else 'FAIL rows %s, status %r' % (bad, got[25])); sys.exit(0 if ok else 1)" \
	  $(T510)/b/end.txt sh510.txt

# TD/SMP capture: S1-S4 all on Comm1 (mknvr.py), Comm1 driven by the
# scripted host ssu_host.c (ssucap.ssu) and Caps Lock + keypad keys
# (ssucap.keys).  $(TSSU)/ssu.log is the decoded exchange, ssu.log.bytes
# every byte with its time.  docs/vt-net-protocol.md (TD/SMP) describes the result.
TSSU ?= tssu
SSU_EXPECT = 'T> DC4 !AAD FS' 'T> DC4 "A<US><US> FS' 'T> DC4 "C<US>telnet:host1<US> FS' \
             'T> DC4 -D FS' 'T> DC4 =?Ea FS' 'T> data s4 8 "<1B>[?81;4n"' 'T> DC4 =.A@ FS' 'T> DC4 =/a@ FS'
.PHONY: ssucap
ssucap:
	mkdir -p $(TSSU)
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt520 --base $(NVR) $(TSSU)/ssu.nvr
	$(MAKE) run OBJ=$(TSSU)/obj OUT=$(TSSU)/b MS=25400 NVR=$(abspath $(TSSU))/ssu.nvr \
	  RUNARGS='+ppm=$(abspath $(TSSU))/b/f +every=100000 +txt=$(abspath $(TSSU))/b/end.txt +keys=$(CURDIR)/ssucap.keys +ssu=$(CURDIR)/ssucap.ssu +ssulog=$(abspath $(TSSU))/ssu.log'
	@ok=1; for e in $(SSU_EXPECT); do grep -qF -- "$$e" $(TSSU)/ssu.log || { echo "ssucap: missing $$e"; ok=0; }; done; \
	  test $$ok = 1 && echo 'ssucap: ok'

# The same capture on run520 (seconds instead of an hour): run520ssu.patch
# adds the ssu_host.c hooks to run520t; ssucap.keys converted to set 3.
R520S ?= ref520s
.PHONY: ssuref
ssuref:
	$(MAKE) ref REFDIR=$(R520S) REFS=1
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt520 --base $(abspath $(BLAZE))/roms/vt520/nvr-factory.bin $(R520S)/ssu.nvr
	patch -s -o $(R520S)/run520s.c $(R520S)/run520t.c run520ssu.patch
	gcc -O2 -w $(RINC) -o $(R520S)/run520s $(I51)/i51.c $(R520S)/run520s.c $(R520S)/inc/vmodel.c \
	  $(I51)/asic.c $(RSRC) $(PORT)/src/hal/host/xmem_pages.c ssu_host.c
	cd $(R520S) && SSU=$(CURDIR)/ssucap.ssu SSULOG=ssu.log ./run520s -r $(abspath $(BLAZE))/roms/vt520/23-010ED-00.bin \
	  -n ssu.nvr -s 26 -t end.txt -k "$$(python3 -I $(CURDIR)/ssukeys3.py $(CURDIR)/ssucap.keys)" > /dev/null
	@ok=1; for e in $(SSU_EXPECT); do grep -qF -- "$$e" $(R520S)/ssu.log || { echo "ssuref: missing $$e"; ok=0; }; done; \
	  test $$ok = 1 && echo 'ssuref: ok'

# ZERO and SEND_BREAK experiments on run520 (docs/vt-net-protocol.md TD/SMP,
# "ZERO and the grants around it"): $(R520S)/<name>.log for each.
SSUEXP = ssuzero ssuover ssubrk
.PHONY: ssuexp
ssuexp: ssuref
	for e in $(SSUEXP); do (cd $(R520S) && SSU=$(CURDIR)/$$e.ssu SSULOG=$$e.log ./run520s \
	  -r $(abspath $(BLAZE))/roms/vt520/23-010ED-00.bin -n ssu.nvr -s 33 -t $$e.txt \
	  -k "$$(python3 -I $(CURDIR)/ssukeys3.py $(CURDIR)/$$e.keys)" > /dev/null) || exit 1; done
	grep -q 'T> DC4 =0A@ FS' $(R520S)/ssuzero.log && grep -q 'T> DC4 :A FS' $(R520S)/ssubrk.log && echo 'ssuexp: ok'

# TD/SMP with the real vt-netd: S1-S4 on Comm1, the window served by
# vt-netd's library on simulated time (netd_core.cpp, ../common/netd_host.cpp),
# a scripted peer on the session ptys (netssu.peer) and Caps Lock + keypad
# keys (netssu.keys).  netssuchk.py checks the log and screens.
#   netref: run520 (seconds); netssu: the RTL bench (+ssu, about 100 min).
NETDIR  = $(ROOT)/tools/vt-netd
NDSRC   = $(abspath $(NETDIR)/vt_net.cpp $(NETDIR)/vt_ssu.cpp ../common/netd_host.cpp netd_core.cpp)
NDFLAGS = -I$(abspath $(NETDIR)) -I$(abspath ../common)
RNET   ?= ref520n
NETMS  ?= 40500
NETSNAP = 18300 19200 20100 21000 25900 26800
.PHONY: netref
netref:
	$(MAKE) ref REFDIR=$(RNET) REFS=1
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt520 --base $(abspath $(BLAZE))/roms/vt520/nvr-factory.bin $(RNET)/ssu.nvr
	patch -s -o $(RNET)/run520s.c $(RNET)/run520t.c run520ssu.patch
	cd $(RNET) && for f in $(NDSRC); do g++ -O2 -std=gnu++14 $(NDFLAGS) -c $$f || exit 1; done
	gcc -O2 -w $(RINC) -o $(RNET)/run520n $(I51)/i51.c $(RNET)/run520s.c $(RNET)/inc/vmodel.c \
	  $(I51)/asic.c $(RSRC) $(PORT)/src/hal/host/xmem_pages.c $(RNET)/*.o -lstdc++ -ldl
	rm -rf $(RNET)/netd.log.pty
	cd $(RNET) && for s in $(NETSNAP) $(NETMS); do \
	  SSU=$(CURDIR)/netssu.peer SSULOG=netd.log ./run520n -r $(abspath $(BLAZE))/roms/vt520/23-010ED-00.bin \
	  -n ssu.nvr -s $$(echo "$$s / 1000" | bc -l) -t end_$$s.txt -k "$$(python3 -I $(CURDIR)/ssukeys3.py $(CURDIR)/netssu.keys)" > /dev/null || exit 1; \
	  done
	python3 -I netssuchk.py $(RNET)/netd.log $(RNET)/end
TNET ?= tnet
SIMRUN ?= nice -n 15
space := $(subst ,, )
comma := ,
.PHONY: netssu
netssu:
	mkdir -p $(TNET)/b
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt520 --base $(NVR) $(TNET)/ssu.nvr
	$(MAKE) NETD=1 OBJ=$(TNET)/obj NVR=$(abspath $(TNET))/ssu.nvr $(TNET)/obj/Vtb_vt520 $(TNET)/obj/rom.hex $(TNET)/obj/nvr.hex
	rm -rf $(TNET)/netd.log.pty
	$(SIMRUN) $(TNET)/obj/Vtb_vt520 +verilator+rand+reset+0 +rom=$(TNET)/obj/rom.hex +nvr=$(TNET)/obj/nvr.hex \
	  +ms=$(NETMS) +ppm=$(TNET)/b/f +snap=$(subst $(space),$(comma),$(NETSNAP)) +txt=$(TNET)/b/f_end.txt \
	  +keys=$(CURDIR)/netssu.keys +ssu=$(CURDIR)/netssu.peer +ssulog=$(TNET)/netd.log $(RUNARGS) > $(TNET)/run.log
	python3 -I netssuchk.py $(TNET)/netd.log $(TNET)/b/f
# Tone generator unit bench: register values from the firmware's sequences
# (VT520 0:3A79, VT525 0:32F8, VT510 0:D0DE) through vt5xx_tone.
TTONE ?= out_tone
B = 1986.2
.PHONY: testtone
testtone:
	@mkdir -p $(TTONE)
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O3 --top-module tb_tone -Wno-fatal --Mdir $(TTONE)/obj \
	  $(ROOT)/rtl/vt520/vt5xx_tone.sv tb_tone.sv > $(TTONE)/build.log 2>&1 || (tail -20 $(TTONE)/build.log; false)
	nice -n 15 $(TTONE)/obj/Vtb_tone +snd=$(TTONE)/snd.txt > /dev/null
	python3 -I cmpsnd.py $(TTONE)/snd.txt bell,9,11,120,0.1,$(B),15360 bell-lo,139,141,120,0.1,$(B),7680 \
	  click,269,271,2,0.1,$(B),15360 click-lo,299,301,2,0.1,$(B),7680 c5,329,331,100,0.1,523.6,15360 \
	  c7,439,441,100,0.1,2133.3,15360 525,549,551,50,0.1,$(B),30720 525bell-lo,609,611,50,0.1,$(B),3840 \
	  525alm-lo,669,671,50,0.1,$(B),1920 525clk-lo,729,731,2,0.1,$(B),15360 510bell,759,761,120,0.1,$(B),30720 \
	  510bell-lo,889,891,120,0.1,$(B),3840 510click,1019,1021,2,0.1,$(B),7680 510clk-lo,1049,1051,2,0.1,$(B),3840 \
	  510pwr,1079,1081,100,0.1,$(B),7680

# Bell, keyclick and DECPS on the machine: tone output against the
# firmware's sequences.  VT520: power-up tone (7:2E1D: F0h for a delay loop
# of 166 000 machine cycles: 100 ms at 20 MHz), beep at the end of self-test
# and BEL on Comm1 (E0h for 6 ticks of 50 Hz), DECPS C5 at volume 4 (E0h) and
# C6 at volume 2 (E2h, 6 dB down), keyclick (A0h: 2 ms).  The firmware plays
# the first note of a DECPS only; its 1/32 s is a delay loop of 31 x 1662
# machine cycles, so 8/32 s lasts 254 ms with the interrupts (250 ms nominal).
# VT510: power-up beep (7:1820: E4h for a 256 x 256 DJNZ loop, 98.7 ms at
# 16 MHz), beep at the
# end of self-test and BEL (C4h for 6 ticks), keyclick (64h: 2 ms).
TSND ?= out_snd
.PHONY: testsnd
testsnd:
	@mkdir -p $(TSND)
	$(MAKE) run OUT=$(TSND)/520 MS=11300 RUNARGS='+snd=$(abspath $(TSND))/520/snd.txt +comm=10000,$(CURDIR)/snd520.in +key=11200,1c' > $(TSND)/520.log
	python3 -I cmpsnd.py $(TSND)/520/snd.txt pwr,0,5,100,3,$(B),30720 ready,6800,7000,120,1,$(B),15360 \
	  bel,10000,10300,120,1,$(B),15360 c5,10300,10500,254,5,523.6,15360 c6,10500,11000,127,4,1047.3,7680 \
	  click,11190,11300,2,0.1,$(B),15360
	python3 -I $(ROOT)/tools/mknvr.py --raw --model vt510 $(TSND)/vt510.nvr > /dev/null
	$(MAKE) run OBJ=$(TSND)/obj510 OUT=$(TSND)/510 MS=13400 ROM=$(BLAZE)/roms/vt510/23-032ED-00.bin NVR=$(TSND)/vt510.nvr \
	  RUNARGS='+vt510 +snd=$(abspath $(TSND))/510/snd.txt +comm=13000,$(CURDIR)/snd510.in +key=13300,1c' > $(TSND)/510.log
	python3 -I cmpsnd.py $(TSND)/510/snd.txt pwr,0,20,99,1,$(B),7680 ready,9600,9900,120,1,$(B),30720 \
	  bel,13000,13200,120,1,$(B),30720 click,13290,13400,2,0.1,$(B),7680

# Keyboard port unit bench (tb_kbd.sv)
TKBD ?= out_kbd
.PHONY: testkbd
testkbd:
	@mkdir -p $(TKBD)
	$(VERILATOR) --binary --timing -Wno-fatal -Wno-lint -Wno-style --top-module tb_kbd --Mdir $(TKBD)/obj \
	  $(ROOT)/rtl/vt520/vt520_kbd.sv tb_kbd.sv > $(TKBD)/build.log 2>&1 || (tail -20 $(TKBD)/build.log; false)
	$(TKBD)/obj/Vtb_kbd | tee $(TKBD)/run.log
	@grep -q "^PASS" $(TKBD)/run.log

# VT510 DRAM clear through rom_sdram, the machine reset in the clock a clear
# write starts: the clear must run again and finish
TRC ?= out_rstclr
.PHONY: testrstclr
testrstclr:
	$(MAKE) run SDRAM=1 OBJ=$(TRC)/obj OUT=$(TRC) MS=40 ROM=$(BLAZE)/roms/vt510/23-032ED-00.bin \
	  RUNARGS='+vt510 +rstclr=1000' > $(TRC).log
	@grep "rstclr" $(TRC)/run.log
	@grep -q "rstclr: PASS" $(TRC)/run.log
