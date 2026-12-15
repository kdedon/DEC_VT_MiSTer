#!/bin/bash
# Regression suite in chunks; no process runs longer than CAP seconds.
#   scripts/regress.sh [-l] [chunk ...]     (no chunk: all, in order; -l lists them)
#   JOBS=n scripts/regress.sh ...           n chunks at once, longest first
# Long boots run as windows (+snapevery, tb/common/snapfork.cpp): each window
# is one process; a forked copy waits for the next.  Outputs in W, one line
# per chunk in W/summary.txt.  Baselines: tb/regress/*.md5 (RECORD=1 rewrites
# them from this run).  docs/regress.md has the details.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=${W:-$ROOT/regress-out}
BLAZE=${BLAZE:-$HOME/git/vterm/blaze}
PORT=${PORT:-$HOME/git/vterm/vt520-port}
M340=${M340:-$HOME/git/vterm/vt340-model}
FW340=${FW340:-$HOME/git/vterm/research/vt340-refs/fw}
NVR340=${NVR340:-}                       # hb9 NVR (512 B), user supplied
ROM420=${ROM420:-$BLAZE/roms/vt420/23-208E9-00.bin}   # V1.4; 23-068E9-00.bin for V1.3
ROM320=${ROM320:-$HOME/git/vterm/research/vt320-refs/23-054e7.e9}
CAP=${CAP:-1800}
MINMEM=${MINMEM:-6}
RECORD=${RECORD:-0}
NETFILE=${NETFILE:-}                     # core-net: window shared with vt-netd -m <file>
CRTMIN=${CRTMIN:-51}                     # tb-crt: PASS lines expected at least
JOBS=${JOBS:-1}
PGO=${PGO:-1}                            # 1: simulators built with a profile from a short run
VERILATOR=${VERILATOR:-verilator}        # with VERILATOR_ROOT, if set: the Verilator to build with
export VERILATOR
BASE=$ROOT/tb/regress
SUM=$W/summary.txt
NICE="nice -n 15"
mkdir -p "$W"

CHUNKS="lint lint-emu tb-units tb-lk201 tb-lk401 tb-adder tb-bmem tb-crt tb-arb tb-vhold tb-whine tb-ledovl
vt420 vt420-lk401 vt420-kbsw vt420-dld vt420-dld2 vt320 vt320-dld vt320-setup vt520 vt525 vt510 vt510-rstclr vt520-kbdbat vt520-nvr vt520-dld vt525-dld vt520-ascii vt340 vt330 vt340-hsync vt340-prn core-net core-crtload core-netflow core-netclose
core-naws vt520-naws vt520-netref vt520-netssu core-netssu emu-pack tb-baud vt520-baud vt420-baud vt320-baud vt340-baud"
# TIER=quick: lint, unit and keyboard benches, the packed ROMs, one boot per CPU
QUICK="lint lint-emu tb-units tb-lk201 tb-lk401 tb-crt tb-arb tb-vhold tb-whine tb-ledovl emu-pack vt520-kbdbat
vt420 vt320 vt520 vt340 core-net"
TIER=${TIER:-full}
case $TIER in quick) CHUNKS=$QUICK ;; full) ;; *) echo "TIER is quick or full"; exit 2 ;; esac

log() { echo "$(date +%T) $*"; }
result() {	# name PASS|FAIL seconds detail
	printf '%-12s %-4s %5ds  %s\n' "$1" "$2" "$3" "$4" | tee -a "$SUM"
}
memwait() {
	local a
	while a=$(awk '/MemAvailable/ {print int($2 / 1048576)}' /proc/meminfo); [ "$a" -lt "$MINMEM" ]; do
		log "available ${a} GB < ${MINMEM} GB, waiting"; sleep 60
	done
}
# lk FILE cmd...: cmd holding FILE.lock (builds shared by parallel chunks)
lk() { local f=$1; shift; { flock 9; "$@"; } 9> "$f.lock"; }
# vbuild DIR OBJ "BIN FILE..." TRAIN make-args...: make the bench (tb/DIR) in OBJ.
# PGO=1: a profiling build runs TRAIN (arguments, in OBJ) first.
vbuild() {
	local d=$ROOT/tb/$1 o=$2 t=$3 tr=$4 b p=; shift 4
	b=${t%% *}
	# objects from another Verilator are rebuilt
	local v; v=$($VERILATOR --version) || return 1
	[ "$(cat "$o/verilator.txt" 2>/dev/null)" = "$v" ] || { rm -rf "$o"; mkdir -p "$o"; echo "$v" > "$o/verilator.txt"; }
	if [ "$PGO" = 1 ]; then
		p=use
		if ! make -q -C "$d" OBJ="$o" PROF=use "$@" "$o/$b" 2>/dev/null; then
			find "$o" -mindepth 1 ! -name verilator.txt -delete
			make -C "$d" OBJ="$o" PROF=gen "$@" $(printf "$o/%s " $t) || return 1
			(cd "$o" && timeout -k 30 "$CAP" $NICE ./$b +verilator+rand+reset+0 $tr > pgo.log 2>&1) \
			  || { echo "training run failed"; return 1; }
			rm -f "$o/$b" "$o"/*.o "$o"/*.a
		fi
	fi
	make -C "$d" OBJ="$o" PROF=$p "$@" $(printf "$o/%s " $t)
}
TRCORE="+rom=rom.hex +krom=krom.hex +nvr=nvr.hex +ms=30 +out=."
TR520="+rom=rom.hex +nvr=nvr.hex +ms=200 +trace=pgo.regs"
TR340="+rom=rom.hex +krom=krom.hex +ms=50 +instant +trace=pgo.bus"
# run LOG cmd...: one process, CAP seconds
run() {
	local lf=$1; shift
	memwait
	timeout -k 30 "$CAP" $NICE "$@" > "$lf" 2>&1
}
# wait for PID (not a child) up to CAP seconds; kill it after
waitpid() {
	local p=$1 t=0
	while kill -0 "$p" 2>/dev/null && [ "$(awk '{print $3}' /proc/$p/stat 2>/dev/null)" != Z ]; do
		[ $t -ge "$CAP" ] && { kill "$p"; sleep 5; kill -9 "$p" 2>/dev/null; return 1; }
		sleep 2; t=$((t + 2))
	done
}
# windows DIR STEP LAST cmd...: run cmd (with +snapevery=STEP +snapdir=DIR)
# as windows of STEP ms up to LAST ms; check_window DIR is called after each.
windows() {
	local d=$1 step=$2 last=$3 at p rc=0; shift 3
	rm -f "$d"/go_* "$d"/snap_*.pid "$d"/run_*.log
	memwait
	"$@" +snapevery=$step +snapdir="$d" > "$d/run_0.log" 2>&1 &
	p=$!
	at=0
	while :; do
		local t0=$SECONDS
		waitpid $p || { log "window $at: over ${CAP} s"; rc=1; break; }
		wait $p 2>/dev/null
		log "window $at-$((at + step < last ? at + step : last)) ms: $((SECONDS - t0)) s"
		echo "$((at)) $((SECONDS - t0))" >> "$d/windows.txt"
		at=$((at + step))
		[ $at -ge "$last" ] && break
		for _ in $(seq 60); do [ -s "$d/snap_$at.pid" ] && break; sleep 1; done
		[ -s "$d/snap_$at.pid" ] || { log "no snapshot at $at ms"; rc=1; break; }
		p=$(cat "$d/snap_$at.pid")
		memwait
		touch "$d/go_$at"
	done
	cat "$d"/run_0.log $(ls "$d"/run_[1-9]*.log 2>/dev/null | sort -t_ -k2 -n) > "$d/run.log"
	return $rc
}
# md5check SET DIR PATTERN...: compare against tb/regress/SET.md5 (or record);
# patterns (quoted by the caller) expand in DIR
md5check() {
	local set=$1 d=$2; shift 2
	set -- $(cd "$d" && for g in "$@"; do ls $g; done)
	if [ "$RECORD" = 1 ]; then
		(cd "$d" && md5sum "$@") > "$BASE/$set.md5"; echo "recorded $# files"; return 0
	fi
	[ -f "$BASE/$set.md5" ] || { echo "no baseline $set.md5"; return 1; }
	local bad
	bad=$(cd "$d" && md5sum -c --quiet "$BASE/$set.md5" 2>&1 | grep -c 'FAILED')
	[ "$bad" = 0 ] && echo "$(wc -l < "$BASE/$set.md5") files match" || { echo "$bad files differ"; return 1; }
}

c_lint()     { run "$W/lint.log" make -C "$ROOT" lint && echo clean; }
c_lint-emu() { run "$W/lint-emu.log" make -C "$ROOT" lint-emu && echo clean; }
c_tb-units() {
	local t
	for t in mcs51 sig geom duart vuart nvr vsxxx; do
		run "$W/tb-$t.log" make -C "$ROOT/tb/$t" || { echo "tb/$t failed"; return 1; }
	done
	run "$W/tb-vt520kbd.log" make -C "$ROOT/tb/vt520" testkbd TKBD="$W/tkbd" || { echo "tb/vt520 testkbd failed"; return 1; }
	echo "mcs51 sig geom duart vuart nvr vsxxx vt520kbd"
}
c_tb-baud() { local CAP=3000; run "$W/tb-baud.log" make -C "$ROOT/tb/baud" && grep 'worst' "$W/tb-baud.log"; }
c_tb-lk201() {
	run "$W/tb-lk201.log" make -C "$ROOT/tb/lk201" BLAZE="$BLAZE" || return 1
	run "$W/tb-lk201fn.log" make -C "$ROOT/tb/lk201" fn BLAZE="$BLAZE" || return 1
	run "$W/tb-lk201common.log" make -C "$ROOT/tb/lk201" common BLAZE="$BLAZE" && echo "lk201, fn, common"
}
c_tb-lk401() {
	run "$W/tb-lk401.log" make -C "$ROOT/tb/lk201" lk401 BLAZE="$BLAZE" || return 1
	run "$W/tb-lk401cells.log" make -C "$ROOT/tb/lk201" cells401 BLAZE="$BLAZE" && grep -m1 "^PASS" "$W/tb-lk401cells.log"
}
c_tb-whine()  { run "$W/tb-whine.log" make -C "$ROOT/tb/whine" OUT="$W/whine" && echo "$(grep -c ok "$W/whine/whine.log") checks ok"; }
c_tb-ledovl() { run "$W/tb-ledovl.log" make -C "$ROOT/tb/ledovl" OUT="$W/ledovl" && echo "$(grep -c ok "$W/ledovl/ledovl.log") panels ok"; }
c_tb-adder() { run "$W/tb-adder.log" make -C "$ROOT/tb/vt340_adder" all scroll && grep -m1 -i 'busy' "$W/tb-adder.log"; }
c_tb-bmem()  { run "$W/tb-bmem.log" make -C "$ROOT/tb/vt340_bmem" && echo ok; }
# tb/crt runs many short simulations from one make: each one is capped
# (SIM/VH override); make itself only waits.
TO="timeout -k 30 $CAP"
crtmake() {	# log target...
	local lf=$1; shift
	memwait
	make -C "$ROOT/tb/crt" SIM="$TO $NICE ./obj_dir/Vtb_crt" VH="$TO $NICE ./obj_dir_vh/Vtb_vhold" \
	  ARB="$TO $NICE ./obj_dir_arb/Vtb_arb" "$@" > "$lf" 2>&1
}
crtbad() { grep -q '^FAIL\|%Error\|%Fatal\|Error [0-9]' "$1"; }
c_tb-crt() {
	local n
	crtmake "$W/tb-crt.log" all || return 1
	crtbad "$W/tb-crt.log" && { echo "FAIL in log"; return 1; }
	n=$(grep -c '^PASS' "$W/tb-crt.log")
	echo "$n PASS lines"; [ "$n" -ge "$CRTMIN" ]
}
c_tb-arb() {
	crtmake "$W/tb-arb.log" arb || return 1
	crtbad "$W/tb-arb.log" && { echo "FAIL in log"; return 1; }
	echo "$(grep -c '^PASS' "$W/tb-arb.log") PASS lines"; grep -q '^PASS' "$W/tb-arb.log"
}
c_tb-vhold() {
	local n
	crtmake "$W/tb-vhold.log" vhold || return 1
	crtbad "$W/tb-vhold.log" && { echo "FAIL in log"; return 1; }
	n=$(grep '^PASS ' "$W/tb-vhold.log" | sort -u | wc -l)
	echo "$n distinct PASS lines"; [ "$n" -ge 7 ]
}

# boot0.rom and boot1.rom from the local dumps through DEC_VT.sv (tb/emu pack)
c_emu-pack() {
	local d=$W/emu-pack r=$BLAZE/roms CAP=$((CAP * 2))
	mkdir -p "$d"
	python3 -I "$ROOT/tools/mkbootrom.py" -o "$d/boot0.rom" --vt420 "$ROM420" --vt320 "$ROM320" \
	  --vt510 "$r/vt510/23-032ED-00.bin" --vt520 "$r/vt520/23-010ED-00.bin" --vt525 "$r/vt525/23-011ED-00.bin" \
	  --vt340 "$FW340" --kbd-out "$d/boot1.rom" --lk201 "$BLAZE/crates/lk201/src/hardware/23-004M2-00.BIN" \
	  --lk401 "$BLAZE/crates/lk201/src/hardware/23-LK401.BIN" > "$d/mkbootrom.log" 2>&1 \
	  || { echo "mkbootrom failed"; return 1; }
	run "$d/make.log" make -C "$ROOT/tb/emu" OBJ="$d/obj" OUT="$d" PACK="$d/boot0.rom" KPACK="$d/boot1.rom" \
	  MS=490 RUNARGS="+modelsw=440 +modelto=3 +kbsw=470" pack || return 1
	grep -h '^pack:' "$d/pack.log" | head -1
	grep -c '^modelsw:' "$d/pack.log" | grep -q 2 || { echo "no model switch"; return 1; }
	grep -q '^kbsw:' "$d/pack.log" || { echo "no keyboard swap"; return 1; }
}

# tb/core machine (VT420 or VT320): build, then windows
core_build() {	# OBJ ROM
	lk "$1" vbuild core "$1" "Vtb_core rom.hex krom.hex nvr.hex" "$TRCORE$([ "$2" = "$ROM320" ] && echo " +vt320")" \
	  ROM="$2" BLAZE="$BLAZE" > "$1.build.log" 2>&1
}
c_vt420() {
	local o=$W/o420 d=$W/vt420
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	windows "$d" 1500 16000 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=16000 +out="$d" +frame=60 \
	  +hostloop +key0=3,1,14600,14700 || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	md5check vt420 "$d" 'frame_*.ppm' vram.hex nvr.hex regs.txt trace.txt
}
# VT420 with an LK401: keyboard start (E9 -> BA), then a, Shift+a, Alt
# Function, Compose a e (left, then right Compose); lk401chk.py reads the trace
c_vt420-lk401() {
	local o=$W/o420 d=$W/vt420-lk401
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/core/mkhex.py" "$BLAZE/crates/lk201/src/hardware/23-LK401.BIN" "$d/krom401.hex"
	windows "$d" 1500 17400 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$d/krom401.hex" +lk401 +nvr="$d/nvr_in.hex" +ms=17400 +out="$d" +frame=0 +hostloop \
	  +key0=2,4,14600,14700 +key1=8,2,14900,15400 +key2=2,4,15100,15200 +key3=5,5,15600,15700 \
	  +key4=4,2,15900,16000 +key5=2,4,16100,16200 +key6=2,0,16300,16400 \
	  +key7=8,3,16600,16700 +key8=2,4,16800,16900 +key9=2,0,17000,17100 \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	python3 -I "$ROOT/tb/core/lk401chk.py" "$d/trace.txt"
}
# VT420 booted with an LK201, swapped for an LK401 at 13 s (OSD Keyboard):
# the terminal takes the new keyboard; vt420-lk401's keys
c_vt420-kbsw() {
	local o=$W/o420 d=$W/vt420-kbsw
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/core/mkhex.py" "$BLAZE/crates/lk201/src/hardware/23-LK401.BIN" "$d/krom401.hex"
	windows "$d" 1500 17400 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +kbsw=13000 +krom2="$d/krom401.hex" +nvr="$d/nvr_in.hex" +ms=17400 +out="$d" +frame=0 +hostloop \
	  +key0=2,4,14600,14700 +key1=8,2,14900,15400 +key2=2,4,15100,15200 +key3=5,5,15600,15700 \
	  +key4=4,2,15900,16000 +key5=2,4,16100,16200 +key6=2,0,16300,16400 \
	  +key7=8,3,16600,16700 +key8=2,4,16800,16900 +key9=2,0,17000,17100 \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	python3 -I "$ROOT/tb/core/lk401chk.py" "$d/trace.txt"
}
# VT420 DECDLD (mkdld.py from 12.5 s at 9600 baud, XON/XOFF): dldchk reads
# the 8 soft glyphs back from the last frame; +pcmark: V1.4 font rebuild (docs/hardware.md)
DLDMS=${DLDMS:-23000}
c_vt420-dld() {
	local o=$W/o420 d=$W/vt420-dld f
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$d/dld.in"
	windows "$d" 1500 "$DLDMS" $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms="$DLDMS" +out="$d" +frame=60 +framefrom=12000 \
	  +hostfile="$d/dld.in" +hostat=12500 +pcmark=0811A,08030,08259,15494,00B1C \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	f=$(ls "$d"/frame_*.ppm | tail -1)
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$f"
}
# VT420 DECDLD in both sessions: session 1 (Comm1) loads 80-column glyphs as
# vt420-dld, F4 shows session 2, then Comm2 gets 132 columns and a 132-column
# load of the same name.  dldchk reads session 1 before F4, session 2 at the end.
DLD2MS=${DLD2MS:-32500}
c_vt420-dld2() {
	local o=$W/o420 d=$W/vt420-dld2 f
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$d/dld.in"
	windows "$d" 1500 "$DLD2MS" $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms="$DLD2MS" +out="$d" +frame=60 +framefrom=21000 \
	  +hostfile="$d/dld.in" +hostat=12500 +key0=0,7,22600,22700 +port1=net \
	  +netrx1="$(python3 -I "$ROOT/tb/core/mkdld132.py")" +netat1=23000 +pcmark=0811A,08030,08259 \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	f=$(awk '/us: frame [0-9]+ dumped/ && $1 < 22600000 { n = $4 } END { printf "frame_%04d.ppm", n }' "$d/run.log")
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$d/$f" || return 1
	f=$(ls "$d"/frame_*.ppm | tail -1)
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$f" 6 1 3 6
}
c_vt320() {
	local o=$W/o320 d=$W/vt320
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM320" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt320 "$d/VT320.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT320.nvr" "$d/nvr_in.hex"
	windows "$d" 1000 7500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=7500 +out="$d" +frame=60 +vt320 \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	python3 -I "$ROOT/tb/core/screen320.py" "$d/vram.hex" > "$d/screen.txt" 2>&1
	grep -q 'VT320.OK' "$d/screen.txt" || { echo "no VT320 OK on screen"; return 1; }
	md5check vt320 "$d" 'frame_*.ppm' vram.hex nvr.hex regs.txt trace.txt
}
# VT320 DECDLD: 12-line glyphs (mkdld.py rows 2) from 12 s: the power-up
# hang-up keeps the receiver off until about 11.2 s
DLD320MS=${DLD320MS:-13500}
c_vt320-dld() {
	local o=$W/o320 d=$W/vt320-dld f
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM320" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt320 "$d/VT320.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT320.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$d/dld.in" 0 0 0 2
	windows "$d" 1000 "$DLD320MS" $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms="$DLD320MS" +out="$d" +frame=60 +framefrom=11500 +vt320 \
	  +hostfile="$d/dld.in" +hostat=12000 +pcmark=04FA1,0509A,050A1,0542D,077E0 \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	python3 -I "$ROOT/tb/core/screen320.py" "$d/vram.hex" > "$d/screen.txt" 2>&1
	f=$(ls "$d"/frame_*.ppm | tail -1)
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$f" 15
}
# VT320 Set-Up keys at a typist's pace (80 ms down, 0.46 s apart): F3, Up,
# Right x6 (Tab wraps to On Line), KP Enter (Local), Return (hint only)
c_vt320-setup() {
	local o=$W/o320 d=$W/vt320-setup t k=0 a=()
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM320" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt320 "$d/VT320.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT320.nvr" "$d/nvr_in.hex"
	for t in 5,4,8200 14,4,9200 15,2,9660 15,2,10120 15,2,10580 15,2,11040 15,2,11500 15,2,11960 \
	  17,0,12420 12,2,12880; do
		a+=("+key$k=$t,$((${t##*,} + 80))"); k=$((k + 1))
	done
	windows "$d" 1000 13500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=13500 +out="$d" +frame=0 +vt320 "${a[@]}" \
	  || { echo "window over cap ($(tr '\n' ' ' < "$d/windows.txt"))"; return 1; }
	python3 -I "$ROOT/tb/core/setup320chk.py" "$d/trace.txt" "$d/vram.hex" 58,aa,a8,a8,a8,a8,a8,a8,95,bd \
	  Local "Press ENTER to change this field"
}
# core-net: Main peer echo on the vt-net ring through ddr3_arb; core-crtload:
# the same with a persistence-like second client: equal frames, VRAM, NVR.
NETARGS="+port0=net +netrx=regress +netat=1500${NETFILE:+ +netfile=$NETFILE}"
netpeer() {	# run.log: vtpeer's end line: no errors, header seen, host text delivered
	local l
	l=$(grep '^NETPEER epochs' "$1") || { echo "no NETPEER summary"; return 1; }
	echo "$l" | grep -q 'header seen; errors 0$' || { echo "$l"; return 1; }
	echo "$l" | grep -q 'port 0: [0-9]* echoed, [1-9][0-9]* to the terminal' || { echo "host text not delivered"; return 1; }
}
c_core-net() {
	local o=$W/o420 d=$W/net
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	windows "$d" 1250 2500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +nvr="$d/nvr_in.hex" +ms=2500 +out="$d" +frame=60 $NETARGS || { echo "window over cap"; return 1; }
	netpeer "$d/run.log" || return 1
	md5check core-net "$d" 'frame_*.ppm' vram.hex nvr.hex regs.txt trace.txt
}
# core-naws: VT420 with S1=Comm1,S2=Comm2, both on the ring; DECCOLM and
# DECSNLS 36 sent to Comm2 must give port 1 (session 2) 132 x 36.
c_core-naws() {
	local o=$W/o420 d=$W/naws420 l
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	windows "$d" 1400 14000 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +nvr="$d/nvr_in.hex" +ms=14000 +out="$d" +frame=0 +port0=net +port1=net \
	  '+netrx1=\e[?3h\e[36*|' +netat1=12400 '+netgeom=;132x36' || { echo "window over cap"; return 1; }
	grep -q '^end at' "$d/run.log" || { echo "run stopped before 14 s"; return 1; }
	l=$(grep '^NETPEER epochs' "$d/run.log") || { echo "no NETPEER summary"; return 1; }
	echo "$l" | grep -q 'errors 0$' || { grep '^NETPEER geometry' "$d/run.log"; return 1; }
	grep '^NETPEER geometry' "$d/run.log"
}
# vt520-naws: Comm2 and Comm3 sizes after DECCOLM / DECSNLS (tb/vt520 testnaws)
c_vt520-naws() {
	run "$W/naws520.log" make -C "$ROOT/tb/vt520" testnaws BLAZE="$BLAZE" TNAWS="$W/naws520" \
	  || { tail -3 "$W/naws520.log"; return 1; }
	grep '^testnaws' "$W/naws520.log"
}
c_core-crtload() {
	local o=$W/o420 d=$W/crtload n=$W/net f
	[ "$NETOK" = 1 ] || { echo "core-net did not pass in this run"; return 1; }
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	windows "$d" 1250 2500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +nvr="$n/nvr_in.hex" +ms=2500 +out="$d" +frame=60 $NETARGS +crtload || { echo "window over cap"; return 1; }
	netpeer "$d/run.log" || return 1
	grep -q 'CRT client: [1-9]' "$d/run.log" || { echo "no CRT client bursts"; return 1; }
	(cd "$n" && for f in frame_*.ppm vram.hex nvr.hex; do cmp -s "$f" "$d/$f" || { echo "$f differs from core-net"; exit 1; }; done) || return 1
	echo "frames, VRAM, NVR = core-net; $(grep -o 'CRT client: [0-9]* bursts' "$d/run.log")"
}
# core-netflow: a real vt-netd (host build) serves the ring in raw mode; a
# flood into its pty (smooth scroll, short lines) must reach the VT420 with
# terminal XON/XOFF and leave no error character (tb/core/netflowchk.py).
# The flood starts at frame 1019 (14.6 s), after the VT420's power-up self-test.
FLOODMS=${FLOODMS:-18000}
c_core-netflow() {
	local o=$W/o420 d=$W/netflow nd fl rc
	mkdir -p "$d"; rm -rf "$d"/*.ppm "$d"/windows.txt "$d"/pty "$d"/run_*.log "$d"/flood.bin
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	run "$d.netd.log" make -C "$ROOT/tools/vt-netd" host || { echo vt-netd build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	# vt-netd maps the window only after the bench has created it
	rm -f "$d/ring.bin"
	( until [ "$(stat -c %s "$d/ring.bin" 2>/dev/null)" = 65536 ]; do sleep 1; done; sleep 2
	  exec $NICE "$ROOT/tools/vt-netd/build/vt-netd-host" -f -p "$d/netd.pid" -m "$d/ring.bin" --pty-dir "$d/pty" ) \
	  > "$d/netd.log" 2>&1 &
	nd=$!
	$NICE python3 -I "$ROOT/tb/core/netflood.py" "$d/pty/comm1" "$d/frame_1019.ppm" 6000 "$d/flood.bin" > "$d/flood.log" 2>&1 &
	fl=$!
	windows "$d" 1250 "$FLOODMS" $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +nvr="$d/nvr_in.hex" +ms="$FLOODMS" +out="$d" +frame=60 +port0=net +netraw +netfile="$d/ring.bin"
	rc=$?
	kill $fl 2>/dev/null; pkill -TERM -f "vt-netd-host -f -p $d/netd.pid" 2>/dev/null; kill $nd 2>/dev/null
	wait $fl $nd 2>/dev/null
	[ $rc = 0 ] || { echo "window over cap"; return 1; }
	grep '^NETPEER epochs' "$d/run.log" | grep -q 'errors 0$' || { grep '^NETPEER epochs' "$d/run.log"; return 1; }
	python3 -I "$ROOT/tb/core/netflowchk.py" "$d" "$d/flood.bin" 200 > "$d/check.txt" 2>&1; rc=$?
	cat "$d/check.txt" | head -4 | tr '\n' ';'; echo
	return $rc
}

# core-netssu: TD/SMP on the VT420 with vt-netd's library inside the bench
# (NETD=1, +netd): Set-Up keys put Sessions on Comm1 and Enable Sessions;
# the terminal's PROBE is caught in the plain stream; S1 and S2 open
# (Service Name, Return), each gets its own text and typed key
# (tb/core/netssuchk420.py).  25.5 s in 1 s windows, about 3.5 h.
c_core-netssu() {
	local o=$W/o420n d=$W/netssu420
	mkdir -p "$d"; rm -rf "$d"/windows.txt "$d"/netd.log.pty "$d"/vram_*.hex "$d"/nvr_*.hex
	lk "$o" vbuild core "$o" "Vtb_core rom.hex krom.hex nvr.hex" "$TRCORE" NETD=1 ROM="$ROM420" BLAZE="$BLAZE" \
	  > "$o.build.log" 2>&1 || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	windows "$d" 1000 25500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=25500 +out="$d" +frame=0 +port0=net +netraw \
	  +netd="$ROOT/tb/core/netssu420.peer" +netdlog="$d/netd.log" +keyfile="$ROOT/tb/core/netssu420.keys" +snapvram \
	  || { echo "window over cap"; return 1; }
	python3 -I "$ROOT/tb/core/netssuchk420.py" "$d" > "$d/check.txt" 2>&1
	local rc=$?
	grep -c '^ok' "$d/check.txt" | sed 's/$/ checks ok/'; grep '^FAIL' "$d/check.txt" | head -2
	return $rc
}

# core-netclose: vt420-dld's stream written to vt-netd's comm1 pty at 12.5 s
# (NETD=1, +netd); the writer closes the pty at 15.5 s while the terminal
# holds XOFF (font rebuild), F4 twice at 18.5 s and 20 s.  The rest must
# still wait for XON: session 1 ends with "G1" and "end", no error glyph.
c_core-netclose() {
	local o=$W/o420n d=$W/netclose
	mkdir -p "$d"; rm -rf "$d"/*.ppm "$d"/windows.txt "$d"/netd.log.pty
	lk "$o" vbuild core "$o" "Vtb_core rom.hex krom.hex nvr.hex" "$TRCORE" NETD=1 ROM="$ROM420" BLAZE="$BLAZE" \
	  > "$o.build.log" 2>&1 || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$d/dld.in"
	python3 -I -c 'import sys; b = open(sys.argv[1], "rb").read()
print("12500 comm1 text " + "".join(chr(c) if 0x20 < c < 0x7F and c != 0x5C else "\\x%02x" % c for c in b))
print("15500 comm1 close")' "$d/dld.in" > "$d/peer.txt"
	windows "$d" 1000 23000 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=23000 +out="$d" +frame=0 +port0=net +netraw \
	  +netd="$d/peer.txt" +netdlog="$d/netd.log" +key0=0,7,18500,18600 +key1=0,7,20000,20100 \
	  || { echo "window over cap"; return 1; }
	python3 -I "$ROOT/tb/core/screen.py" "$d/vram.hex" > "$d/screen.txt" 2>&1
	sed -n 2,3p "$d/screen.txt" | tr '\n' ' '; echo
	grep -q 'G1|$' "$d/screen.txt" && grep -q ' end|$' "$d/screen.txt"
}

# VT5xx against vt520-port's run520 / run525 / run510 (cmpframe: 0 px)
v5() {	# name ms extra-make-args... -- runargs
	local n=$1 ms=$2 d=$W/$1; shift 2
	local mk=() ra
	while [ "$1" != -- ]; do mk+=("$1"); shift; done; shift; ra="$*"
	mkdir -p "$d"; rm -f "$d"/windows.txt
	# the binary is shared, ROM and NVR images are the chunk's own
	rm -f "$d.hex/rom.hex" "$d.hex/nvr.hex"
	lk "$W/o520" vbuild vt520 "$W/o520" "Vtb_vt520 rom.hex nvr.hex" "$TR520" BLAZE="$BLAZE" > "$d.build.log" 2>&1 \
	  && run "$d.hex.log" make -C "$ROOT/tb/vt520" BLAZE="$BLAZE" OBJ="$d.hex" "${mk[@]}" "$d.hex/rom.hex" "$d.hex/nvr.hex" \
	  || { echo build failed; return 1; }
	windows "$d" 5000 "$ms" $NICE "$W/o520/Vtb_vt520" +verilator+rand+reset+0 +rom="$d.hex/rom.hex" \
	  +nvr="$d.hex/nvr.hex" +ms="$ms" +trace="$d/regs.log" +ppm="$d/f" +every=100000 +txt="$d/end.txt" $ra \
	  || { echo "window over cap"; return 1; }
}
cmpf() {	# bench.pgm ref.ppm [cmpframe options]
	local r
	r=$(python3 -I "$ROOT/tb/vt520/cmpframe.py" "${@:3}" "$1" "$2" 16 2>&1 | tail -1)
	echo "$r"; echo "$r" | grep -q '^0 of\| 0 of\|: 0 '
}
c_vt520() {
	mkdir -p "$W/o520"
	v5 vt520 12000 -- || return 1
	run "$W/r520.log" make -C "$ROOT/tb/vt520" ref BLAZE="$BLAZE" PORT="$PORT" REFDIR="$W/r520" REFS=12 || { echo "ref failed"; return 1; }
	cmpf "$W/vt520/f_end.pgm" "$W/r520/ref.ppm"
}
c_vt525() {
	local r=$BLAZE/roms/vt525
	mkdir -p "$W/o520"
	v5 vt525 11900 ROM="$r/23-011ED-00.bin" NVR="$r/nvr-factory.bin" -- +vt525 || return 1
	run "$W/r525.log" make -C "$ROOT/tb/vt520" ref525 BLAZE="$BLAZE" PORT="$PORT" R525="$W/r525" REFS=11.9 || { echo "ref failed"; return 1; }
	cmpf "$W/vt525/f_end.pgm" "$W/r525/ref.ppm" || return 1
	# the reference's trace: the bench's last window misses the palette load
	python3 -I "$ROOT/tb/vt520/cmpcolour.py" "$W/vt525/f_end.ppm" "$W/r525/ref.txt" "$W/r525/regs.log" > "$W/vt525/colour.txt" 2>&1
	echo "colour: $(tail -1 "$W/vt525/colour.txt")"
	tail -1 "$W/vt525/colour.txt" | grep -q '^0 of'
}
c_vt510() {
	mkdir -p "$W/o520" "$W/r510"
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt510 "$W/r510/f510.nvr" > /dev/null
	v5 vt510 13000 ROM="$BLAZE/roms/vt510/23-032ED-00.bin" NVR="$W/r510/f510.nvr" -- +vt510 || return 1
	run "$W/r510.log" make -C "$ROOT/tb/vt520" ref510 BLAZE="$BLAZE" PORT="$PORT" R510="$W/r510" \
	  R510NVR="$W/r510/f510.nvr" REFS=13 || { echo "ref failed"; return 1; }
	cmpf "$W/vt510/f_end.pgm" "$W/r510/ref.ppm" -510
}

# Host line at every rate (tb/common/mkbaud.py, baudchk.py): the bench host
# honours XOFF; each section ends in DA and its answer must come back
# intact; the final page must be on screen.
baudchk() {	# dir baud [screen]
	local d=$1 r
	r=$(python3 -I "$ROOT/tb/common/baudchk.py" "$d/s.bin" "$d/s.sec" "$d/host.log" "$2" \
	  ${3:+--screen "$3" --expect "$d/exp.txt"} > "$d/baud.txt" 2>&1; tail -1 "$d/baud.txt")
	grep '^host sent' "$d/baud.txt"; [ "$r" = PASS ]
}
# VT520: DECSCS to each of the 11 rates (300-115200) with text and DA, then
# redraws and scrolling at 115200
c_vt520-baud() {
	local d=$W/vt520-baud
	mkdir -p "$d" "$W/o520"
	python3 -I "$ROOT/tb/common/mkbaud.py" "$d/s.bin" --sweep 1,2,3,4,5,6,7,8,9,10,11 --at 11 --frames 2 \
	  --scroll --smooth 4 --final-text "$d/exp.txt" > "$d/s.sec"
	v5 vt520-baud 35000 -- +comm=13000,$d/s.bin +commgap=0 +commflow +commfollow +hostlog=$d/host.log || return 1
	baudchk "$d" 115200 "$d/end.txt"
}
# VT420 at 38400 (NVR), from 14.7 s
c_vt420-baud() {
	local o=$W/o420 d=$W/vt420-baud
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM420" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt420 --speed 38400 "$d/VT420.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT420.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/common/mkbaud.py" "$d/s.bin" --frames 2 --scroll --smooth 4 --final-text "$d/exp.txt" > "$d/s.sec"
	windows "$d" 1500 22500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=22500 +out="$d" +frame=0 \
	  +hostfile="$d/s.bin" +hostat=14700 +baud=38400 +host8n1 || { echo "window over cap"; return 1; }
	ln -sf trace.txt "$d/host.log"
	python3 -I "$ROOT/tb/core/screen.py" "$d/vram.hex" > "$d/screen.txt" 2>&1
	baudchk "$d" 38400 "$d/screen.txt"
}
# VT320 at 19200 (NVR), from 11.5 s: the firmware ignores the host while DTR is down (5.8-11.2 s)
c_vt320-baud() {
	local o=$W/o320 d=$W/vt320-baud
	mkdir -p "$d"; rm -f "$d"/*.ppm "$d"/windows.txt
	core_build "$o" "$ROM320" || { echo build failed; return 1; }
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt320 --speed 19200 "$d/VT320.nvr" > /dev/null
	python3 -I "$ROOT/tb/core/mkhex.py" "$d/VT320.nvr" "$d/nvr_in.hex"
	python3 -I "$ROOT/tb/common/mkbaud.py" "$d/s.bin" --frames 2 --scroll --smooth 4 --final-text "$d/exp.txt" > "$d/s.sec"
	windows "$d" 1000 19500 $NICE "$o/Vtb_core" +verilator+rand+reset+0 +rom="$o/rom.hex" \
	  +krom="$o/krom.hex" +nvr="$d/nvr_in.hex" +ms=19500 +out="$d" +frame=0 +vt320 \
	  +hostfile="$d/s.bin" +hostat=11500 +baud=19200 +host8n1 || { echo "window over cap"; return 1; }
	ln -sf trace.txt "$d/host.log"
	python3 -I "$ROOT/tb/core/screen320.py" "$d/vram.hex" > "$d/screen.txt" 2>&1
	baudchk "$d" 19200 "$d/screen.txt"
}
# VT340 at 19200 (the NVR340 image's Comm1 speed), from the terminal's
# power-up XON (17.52 s); DA answers only (the screen is a bitmap)
c_vt340-baud() {
	local n=vt340-baud d=$W/vt340-baud o=$W/o340
	[ -n "$NVR340" ] && [ -f "$NVR340" ] || { echo "NVR340 not set"; return 1; }
	mkdir -p "$d" "$o"; rm -f "$d"/windows.txt
	lk "$W/VT340.rom" rom340 || { echo "VT340.rom failed"; return 1; }
	lk "$o" vbuild vt340 "$o" "Vtb_vt340 rom.hex krom.hex" "$TR340" ROM="$W/VT340.rom" BLAZE="$BLAZE" \
	  > "$d.build.log" 2>&1 || { echo build failed; return 1; }
	python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\n'%b for b in open(sys.argv[1],'rb').read()))" "$NVR340" "$d/nvr.hex"
	python3 -I "$ROOT/tb/common/mkbaud.py" "$d/s.bin" --frames 2 --scroll > "$d/s.sec"
	windows "$d" 2000 46000 $NICE "$o/Vtb_vt340" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +ms=46000 +nvr="$d/nvr.hex" +instant +ppm="$d/f" +hostfile="$d/s.bin" +hostlog="$d/host.log" \
	  || { echo "window over cap"; return 1; }
	baudchk "$d" 19200
}
# VT510 DRAM clear through rom_sdram with a machine reset as a clear write
# starts (tb/vt520 testrstclr)
c_vt510-rstclr() {
	run "$W/vt510-rstclr.log" make -C "$ROOT/tb/vt520" testrstclr TRC="$W/vt510-rstclr" BLAZE="$BLAZE" || return 1
	grep "clear done" "$W/vt510-rstclr/run.log"
}

# Enter released 50 ms after reset (the OSD's Reset item): the key falls in
# the keyboard's BAT, so the keyboard detect passes (58h bit 7 = error 8)
c_vt520-kbdbat() {
	local d=$W/vt520-kbdbat
	mkdir -p "$d" "$W/o520" && rm -f "$W/o520/rom.hex" "$W/o520/nvr.hex"
	run "$d.build.log" make -C "$ROOT/tb/vt520" BLAZE="$BLAZE" OBJ="$W/o520" \
	  "$W/o520/Vtb_vt520" "$W/o520/rom.hex" "$W/o520/nvr.hex" || { echo build failed; return 1; }
	run "$d/run.log" "$W/o520/Vtb_vt520" +verilator+rand+reset+0 +rom="$W/o520/rom.hex" \
	  +nvr="$W/o520/nvr.hex" +ms=1000 +iwatch=58 +keys="$ROOT/tb/vt520/enterup.keys" || { echo run failed; return 1; }
	# from the detect on (the RAM test writes AA before it)
	awk '/IRAM 58 .* pc 7:2748/ { k = 1 } k && /IRAM 58 <= [89a-f]/ { print; e = 1 }
	  END { if (!k) print "no keyboard detect"; else if (!e) print "keyboard detect passed"; exit !k || e }' "$d/run.log"
}

# Erased NVR (VT520): "Selftest OK", then Set-Up > Session > Save settings
# for all; the saved array must equal the factory image (tb/vt520 nvrchk.py)
c_vt520-nvr() {
	local d=$W/vt520-nvr
	mkdir -p "$d" "$W/o520"
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt520 "$d.nvr" > /dev/null
	v5 vt520-nvr 20000 NVR="$d.nvr" -- +snap=12500 +keys="$ROOT/tb/vt520/nvrall.keys" +nvrout="$d/nvr.hex" || return 1
	python3 -I "$ROOT/tb/vt520/nvrchk.py" "$d/f_12500.txt" "$d/nvr.hex" "$BLAZE/roms/vt520/nvr-factory.bin"
}

# DECDLD (mkdld.py from 12 s): dldchk reads the 8 soft glyphs back; frame at
# 14 s against run520 / run525.  ASCII: DECTME 5 (WYSE 60) and WYSE
# sequences (mkascii.py), then Set-Up > ASCII emulation (ascii.keys).
rref() {	# dir log s ppm in [run520 args]: run520t in dir, Comm1 text from 12 s
	local d=$1 lf=$2 s=$3 p=$4 in=$5; shift 5
	(cd "$d" && RSYNC=1 run "$lf" ./run520t -r "$BLAZE/roms/vt520/23-010ED-00.bin" \
	  -n "$BLAZE/roms/vt520/nvr-factory.bin" -s "$s" -p "$p" -c "$in" -cd 12000 -cg 2 "$@")
}
c_vt520-dld() {
	local d=$W/vt520-dld r=$W/rdld
	mkdir -p "$d" "$W/o520"
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$d.in"
	v5 vt520-dld 14000 -- +comm=12000,"$d.in" || return 1
	run "$r.log" make -C "$ROOT/tb/vt520" ref BLAZE="$BLAZE" PORT="$PORT" REFDIR="$r" REFS=1 || { echo "ref failed"; return 1; }
	rref "$r" "$r/run.log" 14 ref.ppm "$d.in" || { echo "ref failed"; return 1; }
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$d/f_end.pgm" || return 1
	cmpf "$d/f_end.pgm" "$r/ref.ppm"
}
c_vt525-dld() {
	local d=$W/vt525-dld r=$W/r525dld b=$BLAZE/roms/vt525
	mkdir -p "$d" "$W/o520"
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$d.in"
	v5 vt525-dld 14000 ROM="$b/23-011ED-00.bin" NVR="$b/nvr-factory.bin" -- +vt525 +comm=12000,"$d.in" || return 1
	run "$r.log" make -C "$ROOT/tb/vt520" ref525 BLAZE="$BLAZE" PORT="$PORT" R525="$r" REFS=14 \
	  REF525ARGS="-c $d.in -cd 12000 -cg 2" || { echo "ref failed"; return 1; }
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$d/f_end.pgm" || return 1
	cmpf "$d/f_end.pgm" "$r/ref.ppm"
}
c_vt520-ascii() {
	local d=$W/vt520-ascii r=$W/rascii k=$ROOT/tb/vt520/ascii.keys
	mkdir -p "$d" "$W/o520"
	python3 -I "$ROOT/tb/vt520/mkascii.py" "$d.in"
	v5 vt520-ascii 19500 -- +snap=16000,17000 +comm=12000,"$d.in" +keys="$k" || return 1
	run "$r.log" make -C "$ROOT/tb/vt520" ref BLAZE="$BLAZE" PORT="$PORT" REFDIR="$r" REFS=1 || { echo "ref failed"; return 1; }
	rref "$r" "$r/r16.log" 16 ref16.ppm "$d.in" || { echo "ref failed"; return 1; }
	rref "$r" "$r/run.log" 19.5 ref.ppm "$d.in" -k "$(python3 -I "$ROOT/tb/vt520/keys3.py" "$k")" || { echo "ref failed"; return 1; }
	local c=$ROOT/tb/vt520/cmpdim.py
	# dim rows (status line, TVI page-flip): run520 draws them bold
	cmpf "$d/f_16000.pgm" "$r/ref16.ppm" -skip=0 || return 1
	python3 -I "$c" "$d/f_16000.pgm" "$d/f_16000.txt" 'FDX=85' 'WYSE 60=170' > /dev/null || { echo "16 s levels"; return 1; }
	python3 -I "$c" "$d/f_17000.pgm" "$d/f_17000.txt" 'ASCII emulation=170' > /dev/null || { echo "ASCII emulation dimmed"; return 1; }
	python3 -I "$c" "$d/f_end.pgm" "$d/end.txt" 'TVI page-flip=85' > /dev/null || { echo "end levels"; return 1; }
	grep -q 'Data lines' "$d/end.txt" || { echo "ASCII emulation menu not open"; return 1; }
	cmpf "$d/f_end.pgm" "$r/ref.ppm" -skip=18
}

# TD/SMP with vt-netd's library on Comm1 (tb/vt520 netd_core.cpp): four
# sessions opened with Caps Lock + keypad, text per session, a 4 KB burst,
# Set-Up in and out, RIS and the new probe (netssuchk.py).  netref runs it
# on run520, netssu on the RTL bench (40.5 s in 5 s windows).
c_vt520-netref() {
	run "$W/netref.log" make -C "$ROOT/tb/vt520" netref BLAZE="$BLAZE" PORT="$PORT" RNET="$W/netref" \
	  || { grep '^FAIL' "$W/netref.log" | head -3; return 1; }
	grep "^netssuchk" "$W/netref.log"
}
c_vt520-netssu() {
	local d=$W/netssu o=$W/o520n
	mkdir -p "$d/b" "$o"; rm -rf "$d"/windows.txt "$d"/netd.log.pty "$d"/b/*
	python3 -I "$ROOT/tools/mknvr.py" --raw --model vt520 --base "$BLAZE/roms/vt520/nvr-factory.bin" "$d/ssu.nvr" > /dev/null
	vbuild vt520 "$o" "Vtb_vt520 rom.hex nvr.hex" "$TR520" NETD=1 BLAZE="$BLAZE" NVR="$d/ssu.nvr" \
	  > "$d.build.log" 2>&1 || { echo build failed; return 1; }
	windows "$d" 5000 40500 $NICE "$o/Vtb_vt520" +verilator+rand+reset+0 +rom="$o/rom.hex" +nvr="$o/nvr.hex" \
	  +ms=40500 +ppm="$d/b/f" +snap=18300,19200,20100,21000,25900,26800 +txt="$d/b/f_end.txt" \
	  +keys="$ROOT/tb/vt520/netssu.keys" +ssu="$ROOT/tb/vt520/netssu.peer" +ssulog="$d/netd.log" \
	  || { echo "window over cap"; return 1; }
	python3 -I "$ROOT/tb/vt520/netssuchk.py" "$d/netd.log" "$d/b/f" > "$d/check.txt" 2>&1
	local rc=$?
	grep -c '^ok' "$d/check.txt" | sed 's/$/ checks ok/'; grep '^FAIL' "$d/check.txt" | head -2
	return $rc
}

rom340() {
	[ -f "$W/VT340.rom" ] || python3 -I "$ROOT/tools/mkbootrom.py" --vt340 "$FW340" --vt340-out "$W/VT340.rom" > "$W/mkrom.log" 2>&1
}
# VT340 / VT330 +instant against the C model's bus trace (cmpbus)
m340bin() {
	[ -x "$W/vt340m" ] || (cd "$M340" && gcc -O2 -w -Isimh -o "$W/vt340m" vt340.c i51.c board.c serial.c gfx.c snap.c simh/vax_gpx.c)
}
m340() {	# name seconds env...
	local n=$1 s=$2; shift 2
	lk "$W/vt340m" m340bin || return 1
	mkdir -p "$W/m340"
	(cd "$W/m340" && env HBSEL_MODE=2 BUSLOG="$n.bus" "$@" timeout "$CAP" $NICE "$W/vt340m" -r "$FW340" -s "$s" -n "$NVR340" > "$n.log" 2>&1) || return 1
	gzip -f "$W/m340/$n.bus"
}
v340() {	# name ms model-env -- runargs
	local n=$1 ms=$2 d=$W/$1 o=$W/o340; shift 2
	local env=() ra
	while [ "$1" != -- ]; do env+=("$1"); shift; done; shift; ra="$*"
	[ -n "$NVR340" ] && [ -f "$NVR340" ] || { echo "NVR340 not set"; return 1; }
	mkdir -p "$d" "$o"; rm -f "$d"/windows.txt
	lk "$W/VT340.rom" rom340 || { echo "VT340.rom failed"; return 1; }
	m340 "$n" $(( (ms + 1000) / 1000 )) "${env[@]}" || { echo "model failed"; return 1; }
	lk "$o" vbuild vt340 "$o" "Vtb_vt340 rom.hex krom.hex" "$TR340" ROM="$W/VT340.rom" BLAZE="$BLAZE" \
	  > "$d.build.log" 2>&1 || { echo build failed; return 1; }
	python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\n'%b for b in open(sys.argv[1],'rb').read()))" "$NVR340" "$d/nvr.hex"
	windows "$d" 2000 "$ms" $NICE "$o/Vtb_vt340" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +ms="$ms" +trace="$d/bus.log" +nvr="$d/nvr.hex" +instant $ra || { echo "window over cap"; return 1; }
	python3 -I "$ROOT/tb/vt340/cmpbus.py" "$W/m340/$n.bus.gz" "$d/bus.log" > "$d/cmp.txt" 2>&1
	tail -1 "$d/cmp.txt"; tail -1 "$d/cmp.txt" | grep -q ': MATCH$'

}
c_vt340() { v340 vt340 6000 -- ; }
c_vt330() { v340 vt330 6000 VT330=1 MONO=1 -- +vt330; }
# VT340 at full speed (no +instant) through B's HSYNC self-test at ~8.6 s:
# T0 must count exactly 61h HSYNC falls
c_vt340-hsync() {
	local d=$W/vt340-hsync o=$W/o340
	[ -n "$NVR340" ] && [ -f "$NVR340" ] || { echo "NVR340 not set"; return 1; }
	mkdir -p "$d" "$o"; rm -f "$d"/windows.txt
	lk "$W/VT340.rom" rom340 || { echo "VT340.rom failed"; return 1; }
	lk "$o" vbuild vt340 "$o" "Vtb_vt340 rom.hex krom.hex" "$TR340" ROM="$W/VT340.rom" BLAZE="$BLAZE" \
	  > "$d.build.log" 2>&1 || { echo build failed; return 1; }
	python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\n'%b for b in open(sys.argv[1],'rb').read()))" "$NVR340" "$d/nvr.hex"
	windows "$d" 3000 9000 $NICE "$o/Vtb_vt340" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +ms=9000 +nvr="$d/nvr.hex" || { echo "window over cap"; return 1; }
	grep -m1 'B HSYNC test' "$d/run.log" || { echo "B HSYNC test not reached"; return 1; }
	grep -q 'B HSYNC test: TL0 61 TH0 00' "$d/run.log"
}
# VT340 printer through vt_machines (SYS=1): DSR on, Media Copy from the host
# 200 ms after the printer is ready (~20.2 s); Comm3 must carry the screen
c_vt340-prn() {
	local d=$W/vt340-prn o=$W/o340s
	[ -n "$NVR340" ] && [ -f "$NVR340" ] || { echo "NVR340 not set"; return 1; }
	mkdir -p "$d" "$o"; rm -f "$d"/windows.txt
	lk "$W/VT340.rom" rom340 || { echo "VT340.rom failed"; return 1; }
	lk "$o" vbuild vt340 "$o" "Vtb_vt340 rom.hex krom.hex" "$TR340" SYS=1 ROM="$W/VT340.rom" BLAZE="$BLAZE" \
	  > "$d.build.log" 2>&1 || { echo build failed; return 1; }
	python3 -I -c "import sys; open(sys.argv[2],'w').write(''.join('%02X\n'%b for b in open(sys.argv[1],'rb').read()))" "$NVR340" "$d/nvr.hex"
	printf 'AB\r\n\033[i' > "$d/s.bin"
	windows "$d" 1500 22500 $NICE "$o/Vtb_vt340" +verilator+rand+reset+0 +rom="$o/rom.hex" +krom="$o/krom.hex" \
	  +ms=22500 +nvr="$d/nvr.hex" +hostfile="$d/s.bin" +hostprn=200 +prnlog="$d/prn.log" \
	  || { echo "window over cap"; return 1; }
	# the XON written at ready (held while TxEN is off), then the screen:
	# AB and 24 line ends
	python3 -I -c "
import sys
got = bytes(int(l.split()[1], 16) for l in open(sys.argv[1]) if len(l.split()) == 2)
want = b'\x11AB' + b'\r\n' * 24
print('%d bytes, %s' % (len(got), 'match' if got == want else 'differ: ' + got[:24].hex(' ')))
sys.exit(got != want)" "$d/prn.log"
}

[ "${1:-}" = -l ] && { echo $CHUNKS; exit 0; }
# --seq: one parallel job's chunks, in order
seq=0; [ "${1:-}" = --seq ] && { seq=1; shift; }
SEL=${*:-$CHUNKS}
# core-crtload compares with core-net's output: run core-net first
sel=
for c in $SEL; do
	[[ " $sel " == *" core-net "* ]] && [ "$c" = core-net ] && continue
	[ "$c" = core-crtload ] && [[ " $sel " != *" core-net "* ]] && sel="$sel core-net"
	sel="$sel $c"
done
SEL=$sel
for c in $SEL; do declare -F "c_$c" > /dev/null || { echo "unknown chunk $c"; exit 2; }; done
NETOK=0
nf=0
runseq() {
	local c t0 out rc
	for c; do
		log "start $c"
		t0=$SECONDS
		out=$("c_$c" 2>&1); rc=$?
		if [ $rc = 0 ]; then result "$c" PASS $((SECONDS - t0)) "$(echo "$out" | tail -1)"; [ "$c" = core-net ] && NETOK=1
		else result "$c" FAIL $((SECONDS - t0)) "$(echo "$out" | tail -1)"; nf=$((nf + 1)); fi
	done
}
if [ $seq = 1 ]; then
	runseq $SEL
	f=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)/memory.peak
	[ -r "$f" ] && log "memory peak $(($(cat "$f") >> 20)) MB"
	exit $nf
fi

# Parallel: each job is a chunk, or chunks that share an in-tree build or
# core-net's output, run in order.  Longest first: the last PASS time in
# SUM, else EST.
TOGETHER="lint,lint-emu tb-lk201,tb-lk401 tb-crt,tb-arb,tb-vhold core-net,core-crtload"
declare -A EST=([vt420-dld2]=10482 [vt340-prn]=8596 [vt340-baud]=7732 [core-netclose]=7619 [vt420-baud]=7619
	[vt320-baud]=6772 [core-netssu]=6507 [vt420-dld]=5987 [core-netflow]=5714 [vt520-baud]=5100
	[vt420-lk401]=5088 [vt420-kbsw]=5088 [vt420]=4449 [vt320-setup]=4430 [core-naws]=4124 [vt320-dld]=3828
	[vt520-netssu]=3701 [tb-crt]=2347 [tb-baud]=2257 [vt320]=2113 [vt520-ascii]=1859 [vt510-rstclr]=1800
	[vt520-nvr]=1800 [vt520-naws]=1800 [vt520-netref]=1800 [tb-units]=1464 [vt340]=1434 [vt330]=1334
	[vt525-dld]=1330 [tb-vhold]=1303 [vt520-dld]=1286 [vt510]=1169 [vt340-hsync]=1169 [vt525]=1137 [vt520]=1136
	[tb-lk401]=786 [tb-adder]=774 [core-crtload]=747 [core-net]=667 [tb-whine]=635 [emu-pack]=551 [tb-lk201]=329
	[vt520-kbdbat]=122 [tb-ledovl]=121 [tb-bmem]=30 [lint]=4 [lint-emu]=3 [tb-arb]=1)
[ -f "$SUM" ] && while read -r c r t _; do [ "$r" = PASS ] && EST[$c]=${t%s}; done < "$SUM"
jobq() {	# "seconds chunk..." per job
	local g c j left=" $SEL "
	for g in $TOGETHER; do
		j=
		for c in $SEL; do [[ ",$g," == *",$c,"* ]] && { j="$j $c"; left=${left/ $c / }; }; done
		[ -n "$j" ] && echo $j
	done
	for c in $left; do echo $c; done
} 
SCOPE=${SCOPE-systemd-run --user --scope -q -p MemoryMax=8G -p MemorySwapMax=0}
pids=()
reap() {	# wait for one job to end
	local i
	while :; do
		for i in "${!pids[@]}"; do
			kill -0 "${pids[$i]}" 2>/dev/null && continue
			wait "${pids[$i]}"; nf=$((nf + $?)); unset "pids[$i]"; return
		done
		sleep 5
	done
}

log "regress in $W (cap ${CAP} s per process, $JOBS at once, $($VERILATOR --version))" | tee -a "$SUM"
if [ "$JOBS" -le 1 ]; then
	runseq $SEL
else
	export W BLAZE PORT M340 FW340 NVR340 ROM420 ROM320 CAP MINMEM RECORD NETFILE CRTMIN DLDMS DLD320MS DLD2MS FLOODMS
	make -C "$ROOT" obj_dir/sdram/sdram.sv > "$W/sdram.log" 2>&1 || { echo "sdram.sv failed"; exit 1; }
	while read -r j; do
		while [ ${#pids[@]} -ge "$JOBS" ]; do reap; done
		log "start $j"
		$SCOPE "$ROOT/scripts/regress.sh" --seq $j > "$W/job-${j%% *}.log" 2>&1 &
		pids+=($!)
	done < <(jobq | while read -r j; do
		e=0; for c in $j; do e=$((e + ${EST[$c]:-1800})); done; echo "$e $j"
	done | sort -rn | cut -d' ' -f2-)
	while [ ${#pids[@]} -gt 0 ]; do reap; done
fi
log "done: $nf failed" | tee -a "$SUM"
exit $((nf > 0))
