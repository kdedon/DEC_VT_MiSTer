#!/bin/bash
# Build the bench, start the local peers, run, stop the peers.
set -e
cd "$(dirname "$0")"
OUT=${1:-build}
make -s OUT="$OUT" "$OUT/vt_net_test"
D=$(mktemp -d)
for n in cert other; do
	openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=localhost" \
		-addext "subjectAltName=DNS:localhost" -keyout "$D/$n.key" -out "$D/$n.pem" 2>/dev/null
done
TP=$((20000 + RANDOM % 20000)); SP=$((TP + 1)); PB=$((TP + 10))
python3 -I servers.py --telnet $TP --tls $SP --cert "$D/cert.pem" --key "$D/cert.key" > "$D/srv.log" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null; wait $SRV 2>/dev/null || true; rm -rf "$D"' EXIT
for i in $(seq 50); do grep -q ready "$D/srv.log" && break; sleep 0.1; done
timeout 180 stdbuf -oL "./$OUT/vt_net_test" "$D" $TP $SP $PB
