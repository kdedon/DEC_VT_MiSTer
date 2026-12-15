#!/bin/bash
# Board release test: each check loads the core on the MiSTer, feeds the
# terminal through vt-netd, takes screenshots of ascal's stored frame
# (native size) and compares them pixel for pixel with references.
#   scripts/board-release.sh [-n] [-l] [--record] RBF [check ... | tp | all]
#     -n, --dry-run  print every board command, run none
#     -l             list the checks
#     --record       a check without a reference saves its settled shot as one
# Environment: MISTER_PW (asked for when unset), MISTER_HOST, REFS, W,
# NETD (ARM vt-netd; default from releases/vt-netd_*.zip), BLAZE, NVR340,
# TP (third-party programs and streams, tools/board/thirdparty.sh).
# docs/regress.md, "Board release test".
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
HOST=${MISTER_HOST:?set MISTER_HOST to the MiSTer address}
W=${W:-$ROOT/board-out}
REFS=${REFS:-$W/refs}
BLAZE=${BLAZE:-$HOME/git/vterm/blaze}
NVR340=${NVR340:-}
NETD=${NETD:-}
TP=${TP:-$W/thirdparty}
PTY=${PTY:-/run/mister-serial}
NSHOT=${NSHOT:-5}                 # shots per check, 0.5 s apart
INI_MD5=def8dc652acf1d02a50459e6b9f18f5b
SET=DVTBT                         # prefix of the test's own files
F=/media/fat
T_DIR=$F/_Test
CFG_DIR=$F/config
BT="python3 -I $ROOT/tools/board/bt.py"

BASE="boot-vt320 boot-vt330 boot-vt340 boot-vt420 boot-vt510 boot-vt520 boot-vt525
dld-vt320 dld-vt420 dld-vt520 dld-vt525 ascii-vt520 baud-vt320 baud-vt420 baud-vt520
naws-vt420 naws-vt520 netflow-vt420 prn-vt340"
# third-party programs and streams (tools/board/thirdparty.sh)
TPCHECKS="v340-vt340 v340-vt330 demo-vt320 demo-vt340 demo-vt420 demo-vt520 soko-vt320 soko-vt340
soko-vt420 rex-vt420 rex-vt520 rex-vt525 dsr-vt340 modes-vt340"
CHECKS="$BASE $TPCHECKS"

DRY=0 RECORD=0 RBF=
SEL=()
while [ $# -gt 0 ]; do
	case $1 in
	-n|--dry-run) DRY=1 ;;
	--record) RECORD=1 ;;
	-l) echo "base:" $BASE; echo "tp:" $TPCHECKS; exit 0 ;;
	-*) echo "unknown option $1"; exit 2 ;;
	*) if [ -z "$RBF" ]; then RBF=$1
	   elif [ "$1" = all ]; then SEL+=($CHECKS)
	   elif [ "$1" = tp ]; then SEL+=($TPCHECKS)
	   else SEL+=("$1"); fi ;;
	esac
	shift
done
[ -n "$RBF" ] && [ -f "$RBF" ] || { echo "usage: $0 [-n] [-l] [--record] RBF [check ...]"; exit 2; }
[ ${#SEL[@]} -gt 0 ] || SEL=($BASE)
for c in "${SEL[@]}"; do echo " $CHECKS " | tr '\n' ' ' | grep -q " $c " || { echo "no check $c"; exit 2; }; done

mkdir -p "$W" "$REFS"
for c in "${SEL[@]}"; do
	case ${c%%-*} in v340|demo|soko|rex|dsr|modes)
		"$ROOT/tools/board/thirdparty.sh" "$TP" || { echo "third-party files missing"; exit 1; }
		break ;;
	esac
done
V=$TP/src/hackerb9/vt340test
T=$(mktemp -d "${TMPDIR:-/tmp}/bt.XXXXXX")
mkdir "$T/empty"
SUM=$W/summary.txt
: > "$SUM"
STAMP=$(date +%Y%m%d%H%M%S)
B_RBF=$T_DIR/${SET}_$STAMP.rbf
B_MGL=$T_DIR/$SET.mgl
B_CFG=$CFG_DIR/DEC_VT_v2.CFG     # the user's settings: saved first, restored at the end
CFG_SAVE=$W/DEC_VT_v2.CFG.orig
CFG_MD5=
B_NETD=/tmp/${SET}_vt-netd
B_NETPID=/tmp/${SET}_netd.pid
B_BRPID=/tmp/${SET}_bridge.pid
NETD_PID=

log() { echo "$(date +%T) $*"; }
result() {	# check PASS|FAIL seconds detail
	printf '%-14s %-4s %4ds  %s\n' "$1" "$2" "$3" "$4" | tee -a "$SUM"
}

# ---- ssh: password from SSH_ASKPASS (pw.sh in T reads MISTER_PW; T is removed at exit)
if [ "$DRY" = 0 ] && [ -z "${MISTER_PW:-}" ]; then
	read -rsp "MiSTer root password: " MISTER_PW; echo
fi
export MISTER_PW
printf '#!/bin/sh\nprintf "%%s\\n" "$MISTER_PW"\n' > "$T/pw.sh"; chmod 700 "$T/pw.sh"
SSHO=(-o StrictHostKeyChecking=accept-new -o ControlMaster=auto -o ControlPath="$T/cm" -o ControlPersist=600)
sshenv() { SSH_ASKPASS="$T/pw.sh" SSH_ASKPASS_REQUIRE=force DISPLAY=x "$@" < /dev/null; }
# b CMD: run on the board (dry run: print)
b() {
	if [ "$DRY" = 1 ]; then echo "board\$ $*" >&2; return 0; fi
	sshenv ssh "${SSHO[@]}" root@"$HOST" "$*"
}
put() {	# local remote
	if [ "$DRY" = 1 ]; then echo "board< $2  ($1)" >&2; return 0; fi
	sshenv scp -q "${SSHO[@]}" "$1" root@"$HOST":"$2"
}
get() {	# remote local
	if [ "$DRY" = 1 ]; then echo "board> $1" >&2; return 0; fi
	sshenv scp -q "${SSHO[@]}" root@"$HOST":"$1" "$2"
}
cmd() { b "echo '$1' > /dev/MiSTer_cmd"; }	# Main's command pipe
rmb() { local f; for f in "$@"; do b "rm -f -- '$f'"; done; }	# own files, exact names

# ---- board state checks
ini_ok() { [ "$DRY" = 1 ] && { b "md5sum $F/MiSTer.ini"; return 0; }; [ "$(b "md5sum $F/MiSTer.ini" | cut -d' ' -f1)" = $INI_MD5 ]; }
vol_ok() {	# DEC_VT_volume.cfg must hold 03 before every core load; never written here
	[ "$DRY" = 1 ] && { b "od -An -tx1 $CFG_DIR/DEC_VT_volume.cfg"; return 0; }
	[ "$(b "od -An -tx1 $CFG_DIR/DEC_VT_volume.cfg" | tr -d ' \n')" = 03 ]
}

# DEC_VT_v2.CFG: copied to the host before the first load (md5 kept), the
# exact bytes put back at the end, or the file removed if there was none
save_cfg() {
	[ "$DRY" = 1 ] && { b "md5sum $B_CFG"; echo "board> $B_CFG" >&2; return 0; }
	[ -e "$CFG_SAVE" ] && { echo "$CFG_SAVE exists: an earlier run did not restore it"; return 1; }
	if CFG_MD5=$(b "[ -e $B_CFG ] && md5sum $B_CFG" | cut -d' ' -f1) && [ -n "$CFG_MD5" ]; then
		get "$B_CFG" "$CFG_SAVE" && [ "$(md5sum < "$CFG_SAVE" | cut -d' ' -f1)" = "$CFG_MD5" ] || return 1
		log "DEC_VT_v2.CFG saved, md5 $CFG_MD5"
	else
		CFG_MD5=absent; log "no DEC_VT_v2.CFG on the board"
	fi
}
restore_cfg() {
	[ -n "$CFG_MD5" ] || [ "$DRY" = 1 ] || return 0
	if [ "$CFG_MD5" = absent ]; then
		rmb "$B_CFG"
		[ "$DRY" = 1 ] || b "[ ! -e $B_CFG ]" || { echo "DEC_VT_v2.CFG not removed"; LEAK=1; }
	else
		put "$CFG_SAVE" "$B_CFG"
		[ "$DRY" = 1 ] && { b "md5sum $B_CFG"; return; }
		if [ "$(b "md5sum $B_CFG" | cut -d' ' -f1)" = "$CFG_MD5" ]; then rm -f "$CFG_SAVE"
		else echo "DEC_VT_v2.CFG md5 differs after restore; the copy is $CFG_SAVE"; LEAK=1; fi
	fi
}

CLEANED=0
cleanup() {
	[ "$CLEANED" = 1 ] && return; CLEANED=1
	log "cleanup"
	cmd "load_core $F/menu.rbf"
	[ "$DRY" = 1 ] || sleep 5
	if [ -n "$NETD_PID" ]; then	# ours only: kill by PID after checking its command line
		if [ "$DRY" = 1 ] || b "tr '\\0' ' ' < /proc/$NETD_PID/cmdline" | grep -q "^$B_NETD "; then
			b "kill $NETD_PID"
		else
			echo "vt-netd PID $NETD_PID is not ours any more; not killed"
		fi
	fi
	unbridge
	restore_cfg
	rmb "$B_RBF" "$B_MGL" "$B_NETD" "$B_NETPID" "$B_BRPID" /tmp/${SET}_s1.bin \
	  /tmp/${SET}_ans.bin /tmp/${SET}_prn.bin /tmp/${SET}_xon.bin
	for c in "${SEL[@]}"; do rmb "$T_DIR/${SET}_$c.nvr"; done
	# no new config file may be left; none is removed here
	if [ "$DRY" = 1 ]; then b "ls -1 $CFG_DIR"
	elif [ -s "$T/cfg0" ]; then
		b "ls -1 $CFG_DIR" | LC_ALL=C sort > "$T/cfg1"
		local n
		for n in $(LC_ALL=C comm -13 "$T/cfg0" "$T/cfg1"); do
			echo "LEAK: new config file $n (not removed)"; LEAK=1
		done
	fi
	ini_ok || { echo "MiSTer.ini md5 changed"; LEAK=1; }
	vol_ok || { echo "DEC_VT_volume.cfg is not 03"; LEAK=1; }
	[ "$DRY" = 1 ] || sshenv ssh "${SSHO[@]}" -O exit root@"$HOST" 2> /dev/null
	rm -rf "$T"
}
LEAK=0
trap 'cleanup' EXIT
trap 'exit 130' INT TERM

# ---- preflight
log "preflight on $HOST"
ini_ok || { echo "MiSTer.ini md5 is not $INI_MD5: stop"; exit 1; }
vol_ok || { echo "DEC_VT_volume.cfg is not 03: stop"; exit 1; }
b "ls -1 $CFG_DIR" | LC_ALL=C sort > "$T/cfg0" || exit 1
s=$(b "ls -1 $T_DIR $F/screenshots $CFG_DIR /tmp 2>/dev/null | grep -i '^$SET'")
[ "$DRY" = 1 ] || [ -z "$s" ] || { echo "files from an earlier run (remove by name):"; echo "$s"; exit 1; }

save_cfg || { echo "DEC_VT_v2.CFG could not be saved: stop"; exit 1; }

# vt-netd: ours, from /tmp, with TD/SMP off (its auto probe puts the VT5xx
# factory line, four sessions on Comm1, into sessions: the plain pty then
# drops the streams), stopped at the end.  A running copy is not ours to stop.
if p=$(b "pidof vt-netd") && [ "$DRY" = 0 ]; then
	echo "vt-netd already running (PID $p): stop it first (Scripts > vt-netd)"; exit 1
else
	if [ -z "$NETD" ]; then
		z=$(ls "$ROOT"/releases/vt-netd_*.zip | tail -1)
		(cd "$T" && unzip -q "$z" vt-netd/vt-netd) && NETD=$T/vt-netd/vt-netd
	fi
	put "$NETD" "$B_NETD"
	b "chmod 755 $B_NETD && $B_NETD -p $B_NETPID --ssu=off < /dev/null > /dev/null 2>&1" || { echo "vt-netd did not start"; exit 1; }
	[ "$DRY" = 1 ] && NETD_PID='$PID' || { sleep 1; NETD_PID=$(b "cat $B_NETPID"); }
	log "vt-netd started, PID $NETD_PID"
fi

put "$RBF" "$B_RBF"

# ---- one check: NVR and OSD status for it, core load, boot
boot_s() {	# seconds from load_core: the bench's power-up plus about 12 s of loading
	case $1 in vt320) echo 20 ;; vt420) echo 27 ;; *) echo 26 ;; esac
}
# xon: after load_core, Comm1's new pty (the old one goes with the FPGA
# reconfiguration), then the VT330/VT340's power-up XON or 25 s.  Bytes sent
# before it are lost.  The reader clears IXON, or vt-netd takes the DC1 as
# flow control.
xon() {
	b "p=$PTY/comm1; o=/tmp/${SET}_xon.bin; s=\$(date +%s)
	  i=0; while [ -e \$p ] && [ \$i -lt 75 ]; do sleep 0.2; i=\$((i+1)); done
	  i=0; until [ -e \$p ] || [ \$i -ge 200 ]; do sleep 0.2; i=\$((i+1)); done
	  [ -e \$p ] || { echo 'no $PTY/comm1'; exit 1; }
	  stty -F \$p -ixon; cat \$p > \$o & r=\$!
	  i=0; until [ -n \"\$(tr -dc '\\021' < \$o)\" ] || [ \$i -ge 50 ]; do sleep 0.5; i=\$((i+1)); done
	  stty -F \$p ixon; kill \$r
	  if [ -n \"\$(tr -dc '\\021' < \$o)\" ]; then echo \"XON \$((\$(date +%s) - s)) s after the load\"
	  else echo 'no XON in 25 s'; fi; rm -f \$o"
}
nvr() {	# check model out
	local a=()
	case $2 in
	vt320) [ "${1%%-*}" = baud ] && a=(--speed 19200) ;;
	vt420) [ "${1%%-*}" = baud ] && a=(--speed 38400) ;;
	# VT5xx: the factory image (S1 Comm1, S2 Comm2) as the benches use it;
	# the VT525's session bar shows one icon per session with a port
	vt520|vt525) a=(--base "$BLAZE/roms/$2/nvr-factory.bin" --ports comm1 comm2 off off)
		[ "${1%%-*}" = naws ] && a=(--base "$BLAZE/roms/$2/nvr-factory.bin" --ports comm1 comm2 comm3 off) ;;
	vt330|vt340) [ -f "$NVR340" ] || return 1; a=(--base "$NVR340" --keep-map) ;;
	esac
	python3 -I "$ROOT/tools/mknvr.py" --model "$2" "${a[@]}" "$3" > /dev/null
}
# NVR: a fresh test copy per check (never the user's in games/DEC_VT), on S0
# through the launcher; removed when the check ends
start() {	# check model [cfg flags]: core loaded, power-up done
	local c=$1 m=$2; shift 2
	nvr "$c" "$m" "$T/nvr" || { echo "no NVR for $m (NVR340?)"; return 1; }
	$BT cfg "$m" "$@" "$T/cfg"
	$BT mgl "_Test/$SET" "$T_DIR/${SET}_$c.nvr" "$T/mgl"
	put "$T/nvr" "$T_DIR/${SET}_$c.nvr" && put "$T/mgl" "$B_MGL" && put "$T/cfg" "$B_CFG" || return 1
	vol_ok || { echo "DEC_VT_volume.cfg is not 03: stop"; return 1; }
	cmd "load_core $B_MGL"
	case $m in
	vt330|vt340)
		log "$c: loaded, waiting for XON"
		xon || return 1
		# the "OK" banner stays until a character comes; boot shoots it
		[ "${c%%-*}" = boot ] && return 0
		printf '\r\033[H\033[2J' > "$T/wake"; send "$T/wake" comm1 || return 1
		[ "$DRY" = 1 ] || sleep 1 ;;
	*)
		log "$c: loaded, waiting $(boot_s "$m") s"
		[ "$DRY" = 1 ] || sleep "$(boot_s "$m")"
		b "for i in \$(seq 20); do [ -e $PTY/comm1 ] && exit 0; sleep 1; done; exit 1" || { echo "no $PTY/comm1"; return 1; } ;;
	esac
}
send() {	# local-file port: write it into the port's pty (the writer closes at once)
	put "$1" "/tmp/${SET}_s1.bin" && b "cat /tmp/${SET}_s1.bin > $PTY/$2; rm -f /tmp/${SET}_s1.bin"
}
# settle MAX: screenshots 1.5 s apart until the last four are one picture or
# two alternating (the cursor blinking): no change for 4.5 s
settle() {
	b "n=$F/screenshots/${SET}_settle.png; a=x; b=y; c=z; i=0
	  while [ \$i -lt $1 ]; do rm -f \$n; echo 'screenshot ${SET}_settle.png' > /dev/MiSTer_cmd
	    j=0; until [ -s \$n ] || [ \$j -gt 50 ]; do sleep 0.1; j=\$((j+1)); done; sleep 0.3
	    m=\$(md5sum < \$n); rm -f \$n
	    [ \"\$m\" = \"\$b\" ] && [ \"\$a\" = \"\$c\" ] && exit 0
	    c=\$b; b=\$a; a=\$m; i=\$((i+1)); sleep 1.5; done; exit 1" || log "not settled after $1 shots"
}
# shots CHECK: NSHOT screenshots 0.5 s apart to W/CHECK_n.png, removed from the board
shots() {
	local c=$1 n names=
	for n in $(seq "$NSHOT"); do names="$names ${SET}_${c}_$n.png"; done
	b "for f in$names; do echo \"screenshot \$f\" > /dev/MiSTer_cmd
	  j=0; until [ -s $F/screenshots/\$f ] || [ \$j -gt 50 ]; do sleep 0.1; j=\$((j+1)); done; sleep 0.5; done"
	for n in $(seq "$NSHOT"); do
		get "$F/screenshots/${SET}_${c}_$n.png" "$W/${c}_$n.png"
		rmb "$F/screenshots/${SET}_${c}_$n.png"
	done
}
# judge CHECK: PASS when a shot equals the reference
judge() {
	local c=$1 r n best= bl=999999999 l k
	[ "$DRY" = 1 ] && { echo "compare $W/${c}_[1-$NSHOT].png with $REFS/$c.png"; return 0; }
	r=$REFS/$c.png
	if [ ! -f "$r" ]; then
		if [ "$RECORD" = 1 ]; then
			for n in $(seq 2 "$NSHOT"); do
				$BT same "$W/${c}_$((n - 1)).png" "$W/${c}_$n.png" && { cp "$W/${c}_$n.png" "$r"; echo "recorded $r"; return 0; }
			done
			echo "no two equal shots to record"; return 1
		fi
		echo "no reference $r"; return 1
	fi
	for n in $(seq "$NSHOT"); do
		[ -f "$W/${c}_$n.png" ] || { echo "shot $n missing"; continue; }
		l=$($BT cmp "$W/${c}_$n.png" "$r" "$W/${c}_diff.png")
		[ $? = 0 ] && { echo "shot $n: $l"; rm -f "$W/${c}_diff.png"; return 0; }
		k=${l%% *}; [[ $k =~ ^[0-9]+$ ]] || k=999999998
		[ "$k" -lt "$bl" ] && { bl=$k; best="shot $n: $l"; }
	done
	[ -f "$W/${c}_1.png" ] && $BT cmp "$W/${c}_1.png" "$r" "$W/${c}_diff.png" > /dev/null
	echo "$best"; return 1
}

# ---- third-party programs on the host, joined to Comm1's pty through ssh:
# the terminal answers their queries.  The board end keeps the reader's PID.
BRIDGE="SSH_ASKPASS=$T/pw.sh SSH_ASKPASS_REQUIRE=force DISPLAY=x ssh ${SSHO[*]} root@$HOST \
 'cat $PTY/comm1 & r=\$!; echo \$r > $B_BRPID; cat > $PTY/comm1; kill \$r; rm -f $B_BRPID'"
unbridge() {	# a reader left by a broken bridge: killed by PID after checking its command line
	local p
	p=$(b "cat $B_BRPID 2> /dev/null") || return 0
	[ -n "$p" ] && [ "$DRY" = 0 ] || return 0
	if b "tr '\\0' ' ' < /proc/$p/cmdline" | grep -q "^cat $PTY/comm1 "; then b "kill $p"; fi
	rmb "$B_BRPID"
}
# sub NAME [MAX]: settle, shots and judge for one of a check's screens
sub() {
	local o r
	settle "${2:-30}"; shots "$1"; o=$(judge "$1"); r=$?
	echo "$1: $o"
	echo "$1" >> "$T/sub.$([ $r = 0 ] && echo pass || echo fail)"
}
subsum() {	# the check's verdict from its screens
	local p f
	p=$(cat "$T/sub.pass" 2> /dev/null | wc -l); f=$(cat "$T/sub.fail" 2> /dev/null | tr '\n' ' ')
	rm -f "$T/sub.pass" "$T/sub.fail"
	[ -z "$f" ] && { echo "$p screens match"; return 0; }
	echo "$p match, differ: $f"; return 1
}
# play CHECK KEYS [bt.py play options] -- PROG ARGS: PROG on the host through
# the bridge; each "shot NAME" of KEYS is judged as CHECK_NAME
play() {
	local c=$1 k=$2 a n pin pout; shift 2
	if [ "$DRY" = 1 ]; then
		echo "host\$ bt.py play --keys $k --bridge (ssh to $PTY/comm1) $*" >&2
		for n in $(awk '$1 == "shot" { print $2 }' "$k"); do sub "${c}_$n"; done
		return 0
	fi
	coproc PLAY { $BT play --keys "$k" --cwd "$T/empty" --bridge "$BRIDGE" "$@" 2> "$T/play.err"; }
	exec {pin}<&"${PLAY[0]}" {pout}>&"${PLAY[1]}"
	while read -r -u $pin a n; do
		case $a in
		shot) sub "${c}_$n"; echo ok >&$pout ;;
		done) echo "program exit $n" ;;
		esac
	done
	exec {pin}<&- {pout}>&-
	wait
	unbridge
	[ -s "$T/play.err" ] && tail -3 "$T/play.err"
	return 0
}

# ---- checks; each prints its detail and returns 0 on PASS
ck_boot() {	# power-up screen
	start "$1" "$2" || return 1
	settle 20; shots "$1"; judge "$1"
}
ck_dld() {	# mkdld.py soft fonts (VT320: 12-line cells, 15-dot pitch); dldchk on the shot
	local a=() p=10
	[ "$2" = vt320 ] && { a=(0 0 0 2); p=15; }
	python3 -I "$ROOT/tb/vt520/mkdld.py" "$T/s.bin" "${a[@]}"
	start "$1" "$2" && send "$T/s.bin" comm1 || return 1
	settle 25; shots "$1"
	[ "$DRY" = 1 ] && { judge "$1"; return; }
	$BT ppm "$W/${1}_1.png" "$T/s.ppm"
	python3 -I "$ROOT/tb/vt520/dldchk.py" "$T/s.ppm" $p | tail -1 || return 1
	judge "$1"
}
ck_ascii() {	# WYSE 60 sequences (vt520-ascii's stream, no Set-Up keys)
	python3 -I "$ROOT/tb/vt520/mkascii.py" "$T/s.bin"
	start "$1" "$2" && send "$T/s.bin" comm1 || return 1
	settle 25; shots "$1"; judge "$1"
}
ck_baud() {	# mkbaud.py stream (no bench pauses, no rate sweep): every DA answered, final page
	python3 -I "$ROOT/tb/common/mkbaud.py" "$T/s.bin" --frames 2 --scroll --smooth 4 --no-pause > /dev/null
	start "$1" "$2" || return 1
	put "$T/s.bin" "/tmp/${SET}_s1.bin" || return 1
	b "cat $PTY/comm1 > /tmp/${SET}_ans.bin & r=\$!; sleep 0.5; cat /tmp/${SET}_s1.bin > $PTY/comm1
	  sleep 20; kill \$r; rm -f /tmp/${SET}_s1.bin"
	get "/tmp/${SET}_ans.bin" "$T/ans.bin"; rmb "/tmp/${SET}_ans.bin"
	settle 40; shots "$1"
	[ "$DRY" = 1 ] || $BT da "$T/s.bin" "$T/ans.bin" || return 1
	judge "$1"
}
ck_naws() {	# session sizes on the Raw lines after DECCOLM / DECSNLS
	local e
	if [ "$2" = vt420 ]; then
		start "$1" "$2" --comm2 || return 1
		printf '\033[?3h\033[36*|' > "$T/c2"; send "$T/c2" comm2 || return 1
		e="24 80|36 132"
	else
		start "$1" "$2" --comm2 --comm3 || return 1
		printf '\033[?3h\033[36*|' > "$T/c2"; printf '\033[48*|' > "$T/c3"
		send "$T/c2" comm2 && send "$T/c3" comm3 || return 1
		e="24 80|36 132|48 80"
	fi
	[ "$DRY" = 1 ] || sleep 3
	local got; got=$(b "for p in comm1 comm2 comm3; do [ -e $PTY/\$p ] && stty -F $PTY/\$p size; done" | paste -sd'|')
	echo "sizes $got"; [ "$DRY" = 1 ] || [ "$got" = "$e" ]
}
ck_netflow() {	# netflood.py's 6000 bytes (smooth scroll, numbered lines) at pty speed
	python3 -I -c 'import sys
d = b"\x1b[?4h"; n = 0
while len(d) < 6000: d += b"L%05d\r\n" % n; n += 1
open(sys.argv[1], "wb").write(d[:6000])' "$T/s.bin"
	start "$1" "$2" && send "$T/s.bin" comm1 || return 1
	settle 120; shots "$1"; judge "$1"
}
ck_prn() {	# Media Copy: Comm3 carries the screen (vt340-prn)
	start "$1" "$2" --comm3 || return 1
	printf 'AB\r\n\033[i' > "$T/s.bin"
	put "$T/s.bin" "/tmp/${SET}_s1.bin" || return 1
	b "cat $PTY/comm3 > /tmp/${SET}_prn.bin & r=\$!; sleep 1; cat /tmp/${SET}_s1.bin > $PTY/comm1
	  sleep 10; kill \$r; rm -f /tmp/${SET}_s1.bin"
	get "/tmp/${SET}_prn.bin" "$T/prn.bin"; rmb "/tmp/${SET}_prn.bin"
	[ "$DRY" = 1 ] && return 0
	python3 -I -c 'import sys
g = open(sys.argv[1], "rb").read().replace(b"\x11", b"")
w = b"AB" + b"\r\n" * 24
print("%d bytes, %s" % (len(g), "match" if g == w else "differ: " + g[:24].hex(" ")))
sys.exit(g != w)' "$T/prn.bin"
}

# third-party screens end with the cursor hidden (DECTCEM): a blinking
# cursor keeps settle waiting for its phase
# Soft reset before each vt340test screen (RIS reruns the self-test, ~17.5 s):
# CAN ends an open string; DECSTR; normal screen (background_select_2 leaves
# reverse), jump scroll, sixel scrolling; the VT340's factory map (sixel
# colours in the order that also reaches entry 0, then DECRSTS; percents that
# floor and round to the 4-bit levels); home, erase all (single-width lines).
# VT330: its grey map is left alone.
V340MAP='1;2;20;20;80/2;2;80;14;14/3;2;20;80;20/4;2;80;20;80/5;2;20;80;80/6;2;80;80;20/7;2;47;47;47/8;2;27;27;27/9;2;34;34;60/10;2;60;27;27/11;2;34;60;34/12;2;60;34;60/13;2;34;60;60/14;2;60;60;34/15;2;80;80;80/0;2;0;0;0'
v340reset() {	# model out
	printf '\030\033\\\033[!p\033[?5l\033[?4l\033[?80l' > "$2"
	[ "$1" = vt340 ] && printf '\033P0;1;0q#%s\033\\\033P2$p%s\033\\' "${V340MAP//\//#}" "$V340MAP" >> "$2"
	printf '\033[H\033[2J' >> "$2"
}
ck_v340() {	# vt340test: each script's screen after a soft reset
	local f
	start "$1" "$2" || return 1
	v340reset "$2" "$T/rst"
	for f in $(ls "$TP"/gen/v340/*.vt | LC_ALL=C sort); do
		{ cat "$T/rst" "$f"; printf '\033[?25l'; } > "$T/s.bin"
		send "$T/s.bin" comm1 || return 1
		sub "${1}_$(basename "$f" .vt)" 40
	done
	subsum
}
ck_demo() {	# soft-font demo screens for the model's cell size
	local f g
	case $2 in vt320) g=320 ;; vt330|vt340) g=340 ;; *) g=420 ;; esac
	start "$1" "$2" || return 1
	for f in $(ls "$TP"/gen/demo/*$g*.vt | LC_ALL=C sort); do
		{ printf '\033[!p\033[H\033[2J'; cat "$f"; printf '\033[?25l'; } > "$T/s.bin"
		send "$T/s.bin" comm1 || return 1
		sub "${1}_$(basename "$f" .vt)"
	done
	subsum
}
ck_soko() {	# VT Sokoban on the host: every level solved, a screen per level
	start "$1" "$2" || return 1
	play "$1" "$TP/gen/soko.keys" --timeout 1500 -- "$TP/bin/vtsokoban"
	subsum
}
ck_rex() {	# VT-Rex (random, timed): played once live with --record, then replayed
	local v=$REFS/$1.vt
	if [ ! -s "$v" ]; then
		[ "$RECORD" = 1 ] || { echo "no recorded stream $v (--record plays one)"; return 1; }
		start "$1" "$2" || return 1
		printf 'idle 5\nstop\nend\n' > "$T/rex.keys"
		play "$1" "$T/rex.keys" --rec "$T/rex.bin" --timeout 180 -- "$TP/bin/vtrex"
		if [ "$DRY" = 1 ]; then v=$T/rex.bin; : > "$v"
		elif [ "$(wc -c < "$T/rex.bin")" -lt 2000 ] || grep -q requires "$T/rex.bin"; then
			echo "no game recorded: $(tr -cd '[:print:]' < "$T/rex.bin" | tail -c 80)"; return 1
		else cp "$T/rex.bin" "$v"; echo "recorded $v"; fi
	fi
	start "$1" "$2" && send "$v" comm1 || return 1
	settle 60; shots "$1"; judge "$1"
}
ck_dsr() {	# vt340test dsr_multiple: the reports against a real VT340's
	start "$1" "$2" || return 1
	echo 'exit 60' > "$T/dsr.keys"
	play "$1" "$T/dsr.keys" --rec "$T/dsr.bin" --timeout 90 -- /bin/bash --noprofile --norc "$V/j4james/dsr_multiple.sh"
	[ "$DRY" = 1 ] || $BT dsr "$T/dsr.bin" "$V/j4james/dsr_multiple.output"
}
ck_modes() {	# vt340test checkmode: DECRQM for every known mode against a real VT340's
	start "$1" "$2" || return 1
	echo 'exit 300' > "$T/modes.keys"
	play "$1" "$T/modes.keys" --stdout "$T/modes.md" --env timeout=1 --timeout 330 -- \
	  /bin/bash --noprofile --norc "$V/checkmode" --output-markdown
	[ "$DRY" = 1 ] || $BT modes "$T/modes.md" "$V/j4james/trawlmodes-default.md"
}

fails=0 t_all=$SECONDS
for c in "${SEL[@]}"; do
	t0=$SECONDS
	log "== $c"
	out=$("ck_${c%%-*}" "$c" "${c#*-}" 2>&1); rc=$?
	rmb "$T_DIR/${SET}_$c.nvr"
	[ "$DRY" = 1 ] || vol_ok || { result "$c" FAIL 0 "DEC_VT_volume.cfg is not 03: stop"; fails=$((fails + 1)); break; }
	echo "$out" | sed 's/^/   /'
	[ "$DRY" = 1 ] && { result "$c" DRY 0 ""; continue; }
	[ $rc = 0 ] && result "$c" PASS $((SECONDS - t0)) "$(echo "$out" | grep -v '^board\|^[0-9:]* ' | tail -1)" \
	  || { result "$c" FAIL $((SECONDS - t0)) "$(echo "$out" | tail -1)"; fails=$((fails + 1)); }
done
cleanup
[ "$LEAK" = 0 ] || { echo "board left changed (see above)"; fails=$((fails + 1)); }
echo "$(grep -c PASS "$SUM") passed, $fails failed, $(( (SECONDS - t_all) / 60 )) min"
[ $fails = 0 ]
