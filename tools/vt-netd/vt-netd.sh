#!/bin/sh
# MiSTer Scripts menu: start vt-netd if it is stopped, stop it if it runs.
BIN=/media/fat/linux/vt-netd
PID=/tmp/vt-netd.pid
if [ -f $PID ] && kill -0 "$(cat $PID)" 2>/dev/null; then
	kill "$(cat $PID)"
	echo "vt-netd stopped"
elif [ -x $BIN ]; then
	$BIN && sleep 0.2
	[ -f $PID ] && echo "vt-netd started (pid $(cat $PID))" || echo "vt-netd did not start; see /var/log/messages"
else
	echo "$BIN not installed"
fi
sleep 2
