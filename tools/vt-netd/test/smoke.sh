#!/bin/bash
# Build the host vt-netd, start the local peers, run smoke.py against it.
set -e
cd "$(dirname "$0")"
make -s -C .. host
D=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=localhost" \
	-addext "subjectAltName=DNS:localhost" -keyout "$D/cert.key" -out "$D/cert.pem" 2>/dev/null
TP=$((20000 + RANDOM % 20000)); SP=$((TP + 1)); PB=$((TP + 10))
python3 -I servers.py --telnet $TP --tls $SP --cert "$D/cert.pem" --key "$D/cert.key" > "$D/srv.log" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null; wait $SRV 2>/dev/null || true; rm -rf "$D"' EXIT
for i in $(seq 50); do grep -q ready "$D/srv.log" && break; sleep 0.1; done
timeout 60 python3 -I smoke.py ../build/vt-netd-host "$D/ring" $TP $SP "$D/cert.pem" $PB "$D/pty"
