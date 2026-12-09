#!/bin/sh
# Install vt-netd on a MiSTer. Run on the MiSTer with the vt-netd binary
# (and vt-netd.sh) in the same directory as this script:
#   sh install.sh          install, start at boot, start now
#   sh install.sh remove   stop, take out the boot lines and the files
# An existing user-startup.sh is never replaced: a marked block is added
# once (running this again changes nothing) and "remove" deletes only it.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=${VTNETD_ROOT:-/media/fat}
LINUX=$ROOT/linux
SCRIPTS=$ROOT/Scripts
BIN=$LINUX/vt-netd
STARTUP=$LINUX/user-startup.sh
BEGIN="# vt-netd begin"
END="# vt-netd end"

stop() {
	[ -f /tmp/vt-netd.pid ] && kill "$(cat /tmp/vt-netd.pid)" 2>/dev/null || true
	i=0
	while [ -f /tmp/vt-netd.pid ] && [ $i -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
}

if [ "$1" = remove ]; then
	stop
	if [ -f "$STARTUP" ]; then
		sed -i "/^$BEGIN\$/,/^$END\$/d" "$STARTUP"
	fi
	rm -f "$BIN" "$SCRIPTS/vt-netd.sh"
	echo "vt-netd removed"
	exit 0
fi

[ -f "$HERE/vt-netd" ] || { echo "no vt-netd next to $0"; exit 1; }
stop
if [ "$HERE/vt-netd" != "$BIN" ]; then cp "$HERE/vt-netd" "$BIN"; fi
chmod 755 "$BIN"
if [ -f "$HERE/vt-netd.sh" ] && [ -d "$SCRIPTS" ]; then
	if [ "$HERE/vt-netd.sh" != "$SCRIPTS/vt-netd.sh" ]; then cp "$HERE/vt-netd.sh" "$SCRIPTS/vt-netd.sh"; fi
fi

if [ ! -f "$STARTUP" ]; then
	printf '#!/bin/sh\n' > "$STARTUP"
	chmod 755 "$STARTUP"
fi
if ! grep -q "^$BEGIN\$" "$STARTUP"; then
	[ -z "$(tail -c 1 "$STARTUP")" ] || echo >> "$STARTUP"
	cat >> "$STARTUP" <<BLOCK
$BEGIN
[ -x $BIN ] && $BIN
$END
BLOCK
fi

"$BIN"
sleep 0.2
[ -f /tmp/vt-netd.pid ] && echo "vt-netd installed and running (pid $(cat /tmp/vt-netd.pid))" \
	|| { echo "vt-netd installed but did not start; see /var/log/messages"; exit 1; }
