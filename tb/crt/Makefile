# CRT stage bench.
#   make       synthetic picture: crt_fx with glow off equals the old palette
#              stage delayed by a constant: mono (4 phosphors), VT330 (4),
#              colour, VT320 raster with the wide kernel; the same with the
#              halo style for mono and colour; halo at High keeps a flat
#              block exact and lights the dark neighbours of a lone pixel
#              with glow on and the stage-2 effects off, equal to the
#              stage-1 chain (lum, glow, tint) delayed by a constant;
#              ripple Off equals the stage-2 chain (all other effects on)
#              delayed by a constant, edge ripple on keeps de/hs/vs;
#              persistence with every fetch late equals off; colour ignores
#              persistence (no DDR3 access); a moving and a blinking block
#              against the level model (Short, Medium, Long; a 1200-pixel
#              line with short blanking); invert on mono, colour, VT330; warp Off
#              equals the stage-2 chain with ripple and a 12-line + 29-pixel
#              delay before the glass, warp on keeps de/hs/vs; a burn image
#              streamed through crt_burnld (S slot model): stored nibbles
#              equal the file, lit pixels x (1 - k b / 15), unmount, kept
#              under persistence; a remount during a sector loads a raw
#              image from sector 0; burn High with glass keeps de/hs/vs;
#              HDR (HLG) alone equals the palette at 3/4; the flash of a
#              freshly lit pixel (+fchk)
#   make burnpng  burn-in Mid, glass Off/Mid: VT420=... BURN=...
#   make warppng  curvature, edge fade, wobble, breathing: VT420=... VT340=...
#   make ripplepng  edge ripple spikes: VT420=... VT340=... FILL420=...
#   make hdrpng  HDR highlights SDR/HLG with code maps: VT420=... VT340=...
#   make png   real pictures, glow Off, Mid/High halo and bloom, PNG to $(OUT):
#              VT420=<hex from mkimg.py pix> VT340=<hex from mkimg.py rgb>
VERILATOR ?= verilator
SRCS := ../../rtl/shell/crt/crt_lum.sv ../../rtl/shell/crt/crt_persist.sv ../../rtl/shell/crt/crt_glow.sv ../../rtl/shell/crt/crt_tint.sv ../../rtl/shell/crt/crt_noise.sv ../../rtl/shell/crt/crt_glass.sv ../../rtl/shell/crt/crt_lines.sv ../../rtl/shell/crt/crt_rcp.sv ../../rtl/shell/crt/crt_wram.sv ../../rtl/shell/crt/crt_warp.sv ../../rtl/shell/crt/crt_mask.sv ../../rtl/shell/crt/crt_dither.sv ../../rtl/shell/crt/crt_burnld.sv ../../rtl/shell/crt/crt_fx.sv tb_crt.sv
SIM  := nice -n 15 ./obj_dir/Vtb_crt
OUT  ?= ../../out
VT420 ?=
VT340 ?=
R340 := +mode=1 +h=500 +vtot=530 +htot=1040
# VT420 CRT window: 800 x 417 text in 924 x 499 (burn image at the text size)
BORDER := +w=924 +h=499 +brx=62 +bry=41 +vtot=540 +htot=1160
S2FX := +noise=2 +gnoise=3 +glass=2 +band=1 +frames=4 +stf=2
WARP := +curve=3 +efade=1 +wobble=3 +breath=3 +ripple=3
VH := nice -n 15 ./obj_dir_vh/Vtb_vhold
ARB := nice -n 15 ./obj_dir_arb/Vtb_arb
VH340 := +w=800 +h=500 +vtot=530 +htot=1040
.PHONY: window windowpng all hdrpng png fxpng ripplepng persistpng warppng reordpng arb vhold vholdpng vholdtrace slfilt
all: obj_dir/Vtb_crt obj_dir/synth.hex obj_dir/burn.pgm obj_dir/burn.raw
	: > run.log
	for p in 0 1 2 3; do $(SIM) +img=obj_dir/synth.hex +mode=0 +phos=$$p +cmp | tee -a run.log; done
	for p in 0 1 2 3; do $(SIM) +img=obj_dir/synth.hex +mode=2 +phos=$$p +cmp | tee -a run.log; done
	$(SIM) +img=obj_dir/synth.hex $(R340) +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +htot=1395 +w=1200 +h=300 +vtot=330 +wide=1 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +halo=1 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +halo=1 +cmp | tee -a run.log
	$(SIM) +halochk +mode=1 +glow=3 +halo=1 +frames=2 | tee -a run.log
	$(SIM) +halochk +mode=0 +glow=3 +halo=1 +frames=2 | tee -a run.log
	for g in 1 2 3; do $(SIM) +img=obj_dir/synth.hex +mode=0 +glow=$$g +s1 +cmp | tee -a run.log; done
	$(SIM) +img=obj_dir/synth.hex +mode=0 +glow=3 +halo=1 +s1 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=2 +phos=1 +glow=2 +s1 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +glow=3 +s1 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +htot=1395 +w=1200 +h=300 +vtot=330 +wide=1 +glow=2 +s1 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +glow=2 +halo=1 $(S2FX) +s2 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=2 +phos=1 +glow=3 $(S2FX) +s2 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +glow=2 +halo=1 $(S2FX) +s2 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +htot=1395 +w=1200 +h=300 +vtot=330 +wide=1 +glow=1 $(S2FX) +s2 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +glow=2 +ripple=3 +s2 +tonly +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +ripple=2 +s2 +tonly +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +persist=2 +ddrlat=100000 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +persist=3 +cmp | tee -a run.log
	for p in 1 2 3; do $(SIM) +move +mode=0 +persist=$$p +pchk +frames=8 | tee -a run.log; done
	$(SIM) +move +mode=0 +persist=2 +pchk +frames=5 +w=1200 +h=300 +htot=1250 +vtot=330 +ddrlat=100 | tee -a run.log
	for m in 0 1 2; do $(SIM) +img=obj_dir/synth.hex +mode=$$m +invert=1 +frames=2 | tee -a run.log; done
	$(SIM) +img=obj_dir/synth.hex +mode=0 +glow=2 +halo=1 $(S2FX) +s3 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=2 +phos=1 +glow=3 $(S2FX) +s3 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +glow=2 +halo=1 $(S2FX) +s3 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +htot=1395 +w=1200 +h=300 +vtot=330 +wide=1 +glow=1 $(S2FX) +s3 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +glow=2 $(WARP) +s2 +tonly +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) $(WARP) +s2 +tonly +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +htot=1395 +w=1200 +h=300 +vtot=330 +wide=1 $(WARP) +s2 +tonly +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +burn=2 +burnimg=obj_dir/burn.pgm +bchk +frames=5 | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=2 +burn=3 +burnimg=obj_dir/burn.pgm +bchk +frames=5 +ddrlat=300 | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +burn=1 +burnimg=obj_dir/burn.pgm +bchk +frames=6 +bunmount=4 | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +burn=2 +burnimg=obj_dir/burn.raw +bchk +frames=6 +bremount | tee -a run.log
	$(SIM) +move +mode=0 +persist=2 +pchk +frames=8 +burnimg=obj_dir/burn.pgm +bchk | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 $(BORDER) +burn=2 +burnimg=obj_dir/burn.pgm +bchk +frames=5 | tee -a run.log
	$(SIM) +move +mode=0 $(BORDER) +persist=2 +pchk +frames=8 +burnimg=obj_dir/burn.pgm +bchk | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +glow=2 +halo=1 $(S2FX) +burn=3 +s3 +cmp | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex +mode=0 +curve=3 +glass=3 +band=1 +frames=20 +edgechk | tee -a run.log
	$(SIM) +img=obj_dir/synth.hex $(R340) +curve=2 +glass=2 +band=1 +efade=1 +frames=4 +edgechk | tee -a run.log
	for m in "+mode=0 +phos=0" "+mode=0 +phos=3" "+mode=2 +phos=1" "$(R340)"; do $(SIM) +img=obj_dir/synth.hex $$m +hdr=1 +cmp | tee -a run.log; done
	$(SIM) +img=obj_dir/synth.hex +mode=0 +persist=2 +hdr=1 +fchk +flash=4 +frames=7 | tee -a run.log
	@test $$(grep -c '^PASS' run.log) -eq 60 && echo PASS
	$(MAKE) arb
	$(MAKE) vhold
	$(MAKE) window

# DDRAM arbiter: both masters busy, master B idle (port = master A), and
# with the vertical hold as a third master behind B
arb: obj_dir_arb/Vtb_arb
	: > arb.log
	$(ARB) | tee -a arb.log
	$(ARB) +bidle | tee -a arb.log
	$(ARB) +vh | tee -a arb.log
	$(ARB) +apass | tee -a arb.log
	$(ARB) +vh +apass | tee -a arb.log
	@test $$(grep -c '^PASS' arb.log) -eq 5 && echo PASS
obj_dir_arb/Vtb_arb: ../../rtl/shell/ddr3_arb.sv tb_arb.sv
	@mkdir -p obj_dir_arb
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --Mdir obj_dir_arb --top-module tb_arb -Wno-fatal -Wno-lint -Wno-style $^ > build_arb.log 2>&1 || (tail -30 build_arb.log; false)
obj_dir/burn.pgm: ../../tools/mkburn.py ../../tools/burn-examples/vaxvms.txt
	@mkdir -p obj_dir
	python3 -I ../../tools/mkburn.py text ../../tools/burn-examples/vaxvms.txt $@ --model vt420
# the same without the PGM header
obj_dir/burn.raw: obj_dir/burn.pgm
	tail -c +513 $< > $@
obj_dir/synth.hex: mkimg.py
	@mkdir -p obj_dir
	python3 -I mkimg.py synth 1200x500 $@
obj_dir/Vtb_crt: $(SRCS)
	@mkdir -p obj_dir
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 -j 2 --top-module tb_crt -Wno-fatal -Wno-lint -Wno-style $(SRCS) > build.log 2>&1 || (tail -30 build.log; false)
png: obj_dir/Vtb_crt
	@mkdir -p $(OUT)
	$(SIM) +img=$(VT420) +mode=0 +phos=0 +ppm=obj_dir/a0.ppm && python3 -I mkimg.py png obj_dir/a0.ppm $(OUT)/vt420_amber_glow0.png
	$(SIM) +img=$(VT340) $(R340) +ppm=obj_dir/c0.ppm && python3 -I mkimg.py png obj_dir/c0.ppm $(OUT)/vt340_glow0.png
	for h in 0 1; do s=bloom; [ $$h = 1 ] && s=halo; for g in 2 3; do \
	  $(SIM) +img=$(VT420) +mode=0 +phos=0 +glow=$$g +halo=$$h +ppm=obj_dir/a$$h$$g.ppm && python3 -I mkimg.py png obj_dir/a$$h$$g.ppm $(OUT)/vt420_amber_$$s$$g.png || exit 1; \
	  $(SIM) +img=$(VT340) $(R340) +glow=$$g +halo=$$h +ppm=obj_dir/c$$h$$g.ppm && python3 -I mkimg.py png obj_dir/c$$h$$g.ppm $(OUT)/vt340_$$s$$g.png || exit 1; done; done

# HDR highlights: SDR and HLG with glow Mid Bloom, glass Mid (VT420
# amber, VT340) and HLG with persistence Medium on the typed line (flash);
# code maps (_map: grey below 192, yellow 192-223, red 224-255) and
# histograms; HLG runs 8 frames so the limiter settles; FILL420/FILL340
# (optional) add HLG frames of a lit screen: make hdrpng VT420=... VT340=...
HP_A := +img=$(VT420) +mode=0 +phos=0 +glow=2 +glass=2 +frames=8
HP_C := +img=$(VT340) $(R340) +glow=2 +glass=2 +frames=8
hdrpng: obj_dir/Vtb_crt
	@mkdir -p $(OUT)/hdr
	for h in 0 1; do \
	  $(SIM) $(HP_A) +hdr=$$h +ppm=obj_dir/ha$$h.ppm && python3 -I mkimg.py png obj_dir/ha$$h.ppm $(OUT)/hdr/vt420_amber_hdr$$h.png && python3 -I hdrmap.py obj_dir/ha$$h.ppm $(OUT)/hdr/vt420_amber_hdr$${h}_map.png || exit 1; \
	  $(SIM) $(HP_C) +hdr=$$h +ppm=obj_dir/hc$$h.ppm && python3 -I mkimg.py png obj_dir/hc$$h.ppm $(OUT)/hdr/vt340_hdr$$h.png && python3 -I hdrmap.py obj_dir/hc$$h.ppm $(OUT)/hdr/vt340_hdr$${h}_map.png || exit 1; done
	$(SIM) +img=$(VT420) +mode=0 +phos=0 +persist=2 +hdr=1 +ty0=371 +ty1=383 +tstep=32 +tper=24 +frames=8 +ppm=obj_dir/hf.ppm && python3 -I mkimg.py png obj_dir/hf.ppm $(OUT)/hdr/vt420_amber_hdr1_flash.png && python3 -I hdrmap.py obj_dir/hf.ppm $(OUT)/hdr/vt420_amber_hdr1_flash_map.png
	if [ -n "$(FILL420)" ]; then $(SIM) $(subst $(VT420),$(FILL420),$(HP_A)) +hdr=1 +ppm=obj_dir/hl.ppm && python3 -I mkimg.py png obj_dir/hl.ppm $(OUT)/hdr/fill420_amber_hdr1.png && python3 -I hdrmap.py obj_dir/hl.ppm $(OUT)/hdr/fill420_amber_hdr1_map.png; fi
	if [ -n "$(FILL340)" ]; then $(SIM) $(subst $(VT340),$(FILL340),$(HP_C)) +hdr=1 +ppm=obj_dir/hm.ppm && python3 -I mkimg.py png obj_dir/hm.ppm $(OUT)/hdr/fill340_hdr1.png && python3 -I hdrmap.py obj_dir/hm.ppm $(OUT)/hdr/fill340_hdr1_map.png; fi
	rm -f obj_dir/ha0.ppm obj_dir/ha1.ppm obj_dir/hc0.ppm obj_dir/hc1.ppm obj_dir/hf.ppm obj_dir/hl.ppm obj_dir/hm.ppm

# stage-2 effects at Mid over glow Mid: make fxpng VT420=... VT340=...
FX_base   :=
FX_noise  := +noise=2
FX_gnoise := +gnoise=2
FX_glass  := +glass=2
FX_band   := +band=1 +frames=100
FX_all    := +noise=2 +gnoise=2 +glass=2 +band=1 +frames=100
FXS := base noise gnoise glass band all
fxpng: $(addprefix fx-,$(FXS))
fx-%: obj_dir/Vtb_crt
	@mkdir -p $(OUT)
	$(SIM) +img=$(VT420) +mode=0 +phos=0 +glow=2 $(FX_$*) +ppm=obj_dir/fa_$*.ppm
	python3 -I mkimg.py png obj_dir/fa_$*.ppm $(OUT)/vt420_amber_$*.png
	$(SIM) +img=$(VT340) $(R340) +glow=2 $(FX_$*) +ppm=obj_dir/fc_$*.ppm
	python3 -I mkimg.py png obj_dir/fc_$*.ppm $(OUT)/vt340_$*.png

# edge ripple High over glow Mid Halo: a spike forced at the end of output
# line 246 (VT420) / 300 (VT340), also with curvature High, glass Mid and
# edge fade; on a lit fill (PPM); frames 2-41 of a free run (spikes at
# random lines) to $(OUT)/ripple: make ripplepng VT420=... VT340=... FILL420=...
ripplepng: obj_dir/Vtb_crt
	@mkdir -p $(OUT)/ripple obj_dir/rp
	$(SIM) +img=$(VT420) $(WP_A) +ripple=3 +rspk=246 +frames=3 +ppm=obj_dir/rs.ppm && python3 -I mkimg.py png obj_dir/rs.ppm $(OUT)/vt420_amber_ripple3_spike.png
	$(SIM) +img=$(VT420) $(WP_A) +ripple=3 +rspk=246 +curve=3 +glass=2 +efade=1 +frames=3 +ppm=obj_dir/rs.ppm && python3 -I mkimg.py png obj_dir/rs.ppm $(OUT)/vt420_amber_ripple3_spike_curve3.png
	$(SIM) +img=$(VT340) $(WP_C) +ripple=3 +rspk=300 +frames=3 +ppm=obj_dir/rs.ppm && python3 -I mkimg.py png obj_dir/rs.ppm $(OUT)/vt340_ripple3_spike.png
	$(SIM) +img=$(FILL420) +mode=0 +phos=0 +ripple=3 +rspk=200 +frames=3 +ppm=obj_dir/rf.ppm && python3 -I mkimg.py png obj_dir/rf.ppm $(OUT)/ripple/fill420_spike.png
	$(SIM) +img=$(VT420) $(WP_A) +ripple=3 +frames=42 +ppmall=obj_dir/rp/f
	for f in obj_dir/rp/f*.ppm; do python3 -I mkimg.py png $$f $(OUT)/ripple/vt420_amber_ripple3_$$(basename $$f .ppm).png || exit 1; done

# persistence Medium, VT420 amber: a line of text typed 32 pixels per frame
# behind a cursor, cleared every 24 frames; frames 2 to 33 as PNG to
# $(OUT)/persist: make persistpng VT420=...
persistpng: obj_dir/Vtb_crt
	@mkdir -p $(OUT)/persist obj_dir/pp
	$(SIM) +img=$(VT420) +mode=0 +phos=0 +persist=2 +ty0=371 +ty1=383 +tstep=32 +tper=24 +frames=34 +pchk +ppmall=obj_dir/pp/f
	for f in obj_dir/pp/f*.ppm; do python3 -I mkimg.py png $$f $(OUT)/persist/vt420_amber_persist2_$$(basename $$f .ppm).png || exit 1; done

# tube geometry over glow Mid Halo: curvature Mid/High without and with
# edge fade (_f1); wobble High at frames 4 and 7; breathing High (curvature
# Mid, fade) before and after a lit block appears at frame 3
WP_A := +mode=0 +phos=0 +glow=2 +halo=1
WP_C := $(R340) +glow=2 +halo=1
warppng: obj_dir/Vtb_crt
	@mkdir -p $(OUT)
	for c in 2 3; do for f in 0 1 2 3; do \
	  $(SIM) +img=$(VT420) $(WP_A) +curve=$$c +efade=$$f +ppm=obj_dir/wa.ppm && python3 -I mkimg.py png obj_dir/wa.ppm $(OUT)/vt420_amber_curve$${c}_f$$f.png || exit 1; \
	  $(SIM) +img=$(VT340) $(WP_C) +curve=$$c +efade=$$f +ppm=obj_dir/wc.ppm && python3 -I mkimg.py png obj_dir/wc.ppm $(OUT)/vt340_curve$${c}_f$$f.png || exit 1; done; done
	for n in 4 7; do \
	  $(SIM) +img=$(VT420) $(WP_A) +wobble=3 +frames=$$n +ppm=obj_dir/wa.ppm && python3 -I mkimg.py png obj_dir/wa.ppm $(OUT)/vt420_amber_wobble3_f$$n.png || exit 1; done
	for n in 3 12; do \
	  $(SIM) +img=$(VT420) $(WP_A) +curve=2 +efade=1 +breath=3 +flash=3 +frames=$$n +ppm=obj_dir/wa.ppm && python3 -I mkimg.py png obj_dir/wa.ppm $(OUT)/vt420_amber_breath3_f$$n.png || exit 1; \
	  $(SIM) +img=$(VT340) $(WP_C) +curve=2 +efade=1 +breath=3 +flash=3 +frames=$$n +ppm=obj_dir/wc.ppm && python3 -I mkimg.py png obj_dir/wc.ppm $(OUT)/vt340_breath3_f$$n.png || exit 1; done

# burn-in Mid, VT420 amber, glow Mid Halo, without and with glass Mid:
# make burnpng VT420=<hex> BURN=<file from tools/mkburn.py>
burnpng: obj_dir/Vtb_crt
	@mkdir -p $(OUT)
	for g in 0 2; do \
	  $(SIM) +img=$(VT420) +mode=0 +phos=0 +glow=2 +halo=1 +glass=$$g +burn=2 +burnimg=$(BURN) +frames=5 +ppm=obj_dir/bu.ppm && \
	  python3 -I mkimg.py png obj_dir/bu.ppm $(OUT)/vt420_amber_burn2_glass$$g.png || exit 1; done

reordpng: obj_dir/Vtb_crt
	@mkdir -p $(OUT)
	for c in 2 3; do \
	  $(SIM) +img=$(VT420) $(WP_A) +curve=$$c +efade=1 +glass=2 +band=1 +frames=20 +ppm=obj_dir/ra.ppm && python3 -I mkimg.py png obj_dir/ra.ppm $(OUT)/vt420_amber_curve$${c}_glass2_band.png || exit 1; \
	  $(SIM) +img=$(VT340) $(WP_C) +curve=$$c +efade=1 +glass=2 +band=1 +frames=20 +ppm=obj_dir/rc.ppm && python3 -I mkimg.py png obj_dir/rc.ppm $(OUT)/vt340_curve$${c}_glass2_band.png || exit 1; done
	for g in 0 1 2 3; do \
	  $(SIM) +img=$(VT420) +mode=0 +phos=0 +glass=$$g +frames=4 +ppm=obj_dir/rg.ppm && python3 -I mkimg.py png obj_dir/rg.ppm $(OUT)/vt420_amber_glass$$g.png || exit 1; done
	$(SIM) +img=$(FILL420) +mode=0 +phos=0 +curve=2 +efade=1 +ppm=$(OUT)/fill420_fade.ppm
	$(SIM) +img=$(FILL340) $(R340) +curve=2 +efade=1 +ppm=$(OUT)/fill340_fade.ppm

vhold: obj_dir_vh/Vtb_vhold
	: > vhold.log
	$(VH) +mode=0 +hold=0 +frames=3 | tee -a vhold.log
	$(VH) +mode=1 +hold=3 +frames=3 $(VH340) | tee -a vhold.log
	$(VH) +mode=0 +force=2 +events=10 +frames=6000 +w=200 +htot=260 +cover=1 +hz60=0 +rstdly=1 | tee -a vhold.log
	$(VH) +mode=2 +force=2 +frames=1500 $(VH340) +hz60=1 | tee -a vhold.log
	$(VH) +mode=1 +force=2 +events=2 +frames=2000 $(VH340) +hz60=1 | tee -a vhold.log
	$(VH) +mode=0 +force=2 +frames=1500 +w=1200 +h=300 +htot=1395 +vtot=330 +rstdly=55 +hz60=0 | tee -a vhold.log
	$(VH) +mode=1 +force=2 +frames=1500 +ddrlat=300 $(VH340) +rstdly=2 | tee -a vhold.log
	@test $$(grep '^PASS' vhold.log | sort -u | wc -l) -eq 7 && echo PASS
obj_dir_vh/Vtb_vhold: ../../rtl/shell/crt/crt_vhold.sv tb_vhold.sv
	@mkdir -p obj_dir_vh
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 --Mdir obj_dir_vh --top-module tb_vhold -Wno-fatal -Wno-lint -Wno-style $^ > build_vh.log 2>&1 || (tail -30 build_vh.log; false)

# an event on real frames, every frame of it as PNG to $(OUT)/vhold:
# make vholdpng VT420=<hex from mkimg.py pix> VT340=<hex from mkimg.py rgb>
vholdpng: obj_dir_vh/Vtb_vhold
	@mkdir -p $(OUT)/vhold obj_dir_vh/a obj_dir_vh/c
	$(VH) +img=$(VT420) +mode=0 +force=2 +frames=1500 +rstdly=2 +halfs=1 +ppmall=obj_dir_vh/a/f
	for f in obj_dir_vh/a/f*.ppm; do python3 -I mkimg.py png $$f $(OUT)/vhold/vt420_$$(basename $$f .ppm).png && rm -f $$f || exit 1; done
	$(VH) +img=$(VT340) +mode=1 +force=2 +frames=1500 $(VH340) +rstdly=2 +halfs=1 +ppmall=obj_dir_vh/c/f
	for f in obj_dir_vh/c/f*.ppm; do python3 -I mkimg.py png $$f $(OUT)/vhold/vt340_$$(basename $$f .ppm).png && rm -f $$f || exit 1; done

# Border window: every raster and mode (geometry, black border, text kept,
# aspect), the old chain against window Off (invert moved), pictures
WIN := nice -n 15 ./obj_dir_win/Vtb_window
WIN_RUNS := "+rast=0" "+rast=0 +r70" "+rast=1" "+rast=1 +c132" "+rast=2 +colour" "+rast=2 +grey" "+rast=3" "+rast=3 +colour" "+rast=4" "+rast=4 +r72" "+rast=5"
WIN_FX := "+rast=0 +invert" "+rast=1 +invert" "+rast=2 +colour +invert" "+rast=2 +grey +invert" "+rast=3" "+rast=0 +invert +curve=3 +efade=1 +glass=2 +glow=2"
WIN_SRCS := ../../rtl/shell/crt/crt_window.sv ../../rtl/shell/crt/crt_aspect.sv $(filter-out tb_crt.sv,$(SRCS)) tb_window.sv
window: obj_dir_win/Vtb_window
	: > win.log
	for r in $(WIN_RUNS); do for m in 0 1 2; do $(WIN) $$r +mode=$$m +frames=4 | tee -a win.log; done; done
	for r in "+rast=0 +invert" "+rast=2 +colour +invert" "+rast=2 +grey +invert"; do $(WIN) $$r +mode=1 +frames=4 | tee -a win.log; done
	for r in $(WIN_FX); do $(WIN) $$r +mode=0 +fx +frames=4 | tee -a win.log; done
	@test $$(grep -c '^PASS' win.log) -eq 42 && echo PASS
# make windowpng: curvature, edge fade, glass and glow over the border (synthetic text)
windowpng: obj_dir_win/Vtb_window
	@mkdir -p $(OUT)/window
	for r in 0 1 2 3; do for m in 0 1; do $(WIN) +rast=$$r +mode=$$m +curve=3 +efade=1 +glass=2 +glow=2 +frames=4 +ppm=obj_dir_win/w$$r$$m.ppm && \
	  python3 -I mkimg.py png obj_dir_win/w$$r$$m.ppm $(OUT)/window/rast$${r}_mode$$m.png || exit 1; done; done
obj_dir_win/Vtb_window: $(WIN_SRCS)
	@mkdir -p obj_dir_win
	$(VERILATOR) --binary --timing --timescale 1ps/1ps -O2 -j 2 --Mdir obj_dir_win --top-module tb_window -Wno-fatal -Wno-lint -Wno-style $(WIN_SRCS) > build_win.log 2>&1 || (tail -30 build_win.log; false)
# per-frame phase of three mono events (the third vhold run): $(OUT)/vhold_trace.csv and .png
vholdtrace: obj_dir_vh/Vtb_vhold
	@mkdir -p $(OUT)
	$(VH) +mode=0 +force=2 +events=3 +frames=3000 +trace=$(OUT)/vhold_trace.csv
	python3 -I vholdplot.py $(OUT)/vhold_trace.csv $(OUT)/vhold_trace.png 450

# MiSTer scanline filters at Normal scale: sys/ascal.vhd under GHDL (with two
# start-up range fixes) scales a VT420 crop (Border CRT, flat full and half
# bars at the right) to 1080 rows with SharpBilinear_030 across and SCAN down;
# prints per-line figures of the bars, writes obj_dir_sl/sl.png.  About 20 min.
#   make slfilt FILTERS=<Filters folder> FRAME=<VT420 800 x 417 frame> SCAN=<file in FILTERS> [SL=1-3]
SL ?= 0
SCAN ?= Scanlines - Adaptive/SLA_Dk_050_Br_080.txt
obj_dir_sl/ascal_sim.vhd: ../../sys/ascal.vhd
	@mkdir -p obj_dir_sl
	sed -e 's/^\(\s*\)o_pshift<=o_off(0) -1;/\1IF o_off(0)>0 THEN o_pshift<=o_off(0) -1; END IF;/' \
	    -e 's/^\(\s*\)o_ihsizem<=o_ihsize + o_off(0) - 2;/\1IF o_ihsize + o_off(0) >= 2 THEN o_ihsizem<=o_ihsize + o_off(0) - 2; END IF;/' \
	    $< > $@
slfilt: obj_dir_sl/ascal_sim.vhd
	cd obj_dir_sl && ghdl -a --std=08 -frelaxed -Wno-hide ascal_sim.vhd ../tb_ascal_sl.vhd && ghdl -e --std=08 -frelaxed tb_ascal_sl
	python3 -I slfilt.py pic "$(FRAME)" vt420 obj_dir_sl/pic.hex $(SL)
	python3 -I slfilt.py coef "$(FILTERS)/Upscaling - SharpBilinear/SharpBilinear_030.txt" "$(FILTERS)/$(SCAN)" obj_dir_sl/coef.txt
	cd obj_dir_sl && nice -n 15 ghdl -r --std=08 -frelaxed tb_ascal_sl -gIW=154 -gOW=240 -gHD=280 -gHT=340 \
	  -gPIC=pic.hex -gCOEF=coef.txt -gDUMP=sl.hex --ieee-asserts=disable > /dev/null
	python3 -I slfilt.py meas obj_dir_sl/sl.hex vt420 "$(SCAN)"
