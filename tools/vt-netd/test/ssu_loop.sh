#!/bin/bash
# Build the host vt-netd and run the TD/SMP loopback against it.
set -e
cd "$(dirname "$0")"
make -s -C .. host
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
timeout 120 python3 -I ssu_loop.py ../build/vt-netd-host "$D/ring" "$D/pty"
