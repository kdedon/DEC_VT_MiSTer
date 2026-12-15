#!/bin/bash
# Third-party test programs and streams for scripts/board-release.sh.
#   tools/board/thirdparty.sh DIR
# Fetches every file of thirdparty.txt (pinned commit, sha256 checked) into
# DIR/src, builds into DIR/bin and writes the byte streams into DIR/gen:
#   gen/v340/NAME.vt   vt340test scripts run to a file, static demos copied
#   gen/demo/NAME.vt   soft-font demo screens (vtraid, vtcity, vtsokoban)
#   gen/soko.keys      bt.py play script solving every Sokoban level
#   bin/vtsokoban bin/vtrex
# Downloads are untrusted: nothing is run from inside DIR/src, builds and
# scripts run with a clean environment from an empty directory, under a
# time limit.  Generated streams must match their sha256 in thirdparty.txt.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
MAN=$HERE/thirdparty.txt
[ $# = 1 ] || { echo "usage: $0 DIR"; exit 2; }
mkdir -p "$1"
D=$(cd "$1" && pwd)
S=$D/src B=$D/build G=$D/gen
for t in curl cc g++ bash timeout sha256sum python3; do
	command -v $t > /dev/null || { echo "$t not found (needed for the third-party checks)"; exit 1; }
done
ENV=(env -i PATH=/usr/bin:/bin HOME=/nonexistent LC_ALL=C)
STAMP=$( (cat "$MAN" "$HERE/thirdparty.sh" "$HERE/bt.py") | sha256sum | cut -d' ' -f1)
[ "$(cat "$D/ok" 2> /dev/null)" = "$STAMP" ] && exit 0
rm -f "$D/ok"

# ---- fetch
while read -r repo commit path sum; do
	case $repo in ''|'#'*|gen) continue ;; esac
	f=$S/$repo/$path
	[ -f "$f" ] && [ "$(sha256sum < "$f" | cut -d' ' -f1)" = "$sum" ] && continue
	mkdir -p "$(dirname "$f")"
	curl -fsSL --proto =https --max-time 60 -o "$f.part" "https://raw.githubusercontent.com/$repo/$commit/$path" \
	  || { echo "fetch failed: $repo $path"; exit 1; }
	[ "$(sha256sum < "$f.part" | cut -d' ' -f1)" = "$sum" ] || { rm -f "$f.part"; echo "sha256 differs: $repo $path"; exit 1; }
	chmod 444 "$f.part"; mv "$f.part" "$f"
done < "$MAN"

# ---- build: compilers and generated tools run from an empty work dir
rm -rf "$B" "$G"; mkdir -p "$B/soko/levels" "$B/empty" "$D/bin" "$G/v340" "$G/demo"
run() {	# compiler output to build.log, shown when a build fails
	(cd "$B/empty" && "${ENV[@]}" timeout 300 "$@") >> "$B/build.log" 2>&1 || { tail -20 "$B/build.log"; exit 1; }
}
# onlcr SRC DST: as cat or a script shows SRC through a tty's output
# processing (LF to CR LF); the board's ptys are raw
onlcr() {
	python3 -I -c 'import sys
open(sys.argv[2], "wb").write(open(sys.argv[1], "rb").read().replace(b"\n", b"\r\n"))' "$1" "$2"
}
K=$S/tenox7/vtsokoban
run cc -O2 -o "$B/soko/mktiles" "$K/mktiles.c"
run cc -O2 -o "$B/soko/embed_levels" "$K/embed_levels.c"
cp "$K"/levels/*.sok "$B/soko/levels/"
(cd "$B/soko" && "${ENV[@]}" timeout 60 ./mktiles -o soko_tiles.h > /dev/null \
  && "${ENV[@]}" timeout 60 ./mktiles -d soko_demo > /dev/null && "${ENV[@]}" timeout 60 ./embed_levels > /dev/null)
run cc -O2 -I"$B/soko" -o "$D/bin/vtsokoban" "$K/vtsokoban.c" "$K/vt_term.c"
for m in 320 340 420; do onlcr "$B/soko/soko_demo$m.vt" "$G/demo/soko$m.vt"; done
R=$S/j4james/vtrex
run g++ -std=c++20 -O2 -o "$D/bin/vtrex" "$R"/src/*.cpp -lpthread
for m in 320 340 420; do onlcr "$S/tenox7/vtraid/raid_demo$m.vt" "$G/demo/raid$m.vt"; done
for m in 320 340 420 420w8 420w9; do onlcr "$S/tenox7/vtcity/fontdemo$m.vt" "$G/demo/city$m.vt"; done

# ---- vt340test: each script's output on a 24 x 80 screen, no input
V=$S/hackerb9/vt340test
for f in "$V"/j4james/*.sh; do
	n=$(basename "$f" .sh)
	[ "$n" = dsr_multiple ] && continue	# asks the terminal: run live
	(cd "$B/empty" && "${ENV[@]}" TERM=vt220 LINES=24 COLUMNS=80 timeout 30 bash --noprofile --norc "$f" \
	  < /dev/null > "$B/$n.out" 2> /dev/null) || true
	onlcr "$B/$n.out" "$G/v340/$n.vt"
done
for p in kermitdemos/FEATURES.VT kermitdemos/CHARDEMO.VT kermitdemos/COLORS.VT charset/dectech.vt \
  charset/components.vt sixeltests/cat-vt340.six sixeltests/colorwheel.six sixeltests/map8.six regis/hersheydemo.regis; do
	n=$(basename "$p"); onlcr "$V/$p" "$G/v340/${n%.*}.vt"
done
chmod 444 "$G"/*/*.vt

# ---- generated streams against their pinned sums
bad=0
while read -r repo _ path sum; do
	[ "$repo" = gen ] || continue
	[ -f "$G/$path" ] && [ "$(sha256sum < "$G/$path" | cut -d' ' -f1)" = "$sum" ] || { echo "generated $path differs"; bad=1; }
done < "$MAN"
[ $bad = 0 ] || exit 1
python3 -I "$HERE/bt.py" soko "$K/levels" "$G/soko.keys"	# about a minute
echo "$STAMP" > "$D/ok"
echo "third-party files in $D"
