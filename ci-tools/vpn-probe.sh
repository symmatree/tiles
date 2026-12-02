#!/usr/bin/env bash
# vpn-probe.sh <ip>... -- report how the runner reaches each address over the WireGuard tunnel.
#
# For #1000-style plan failures: the tunnel is up and other hosts answer, but
# "dial tcp 10.0.128.11:6443: connect: no route to host". This prints, per address,
# what ping and a TCP connect to :6443 see, including which hop sends back an ICMP
# unreachable ("From <ip> ... Destination Host Unreachable"), plus the tunnel's
# handshake age and byte counters. It only reports; it always exits 0.
set -uo pipefail

echo "=== $(date -u +%FT%TZ) route and tunnel ==="
ip -4 route get "${1:-10.0.128.11}" || true
# latest-handshakes / transfer print "<peer public key> <value>"; keep only the value.
echo "handshake age: $(($(date +%s) - $(sudo wg show wg0 latest-handshakes | awk '{print $2}')))s"
sudo wg show wg0 transfer | awk '{print "rx " $2 " B, tx " $3 " B"}'

for ip in "$@"; do
	echo "=== ${ip} ==="
	ping -n -c 3 -i 0.3 -W 2 "${ip}" 2>&1 | grep -v -E '^(PING|$)' || true
	curl -sSk -o /dev/null --connect-timeout 5 \
		-w "tcp/6443: connect %{time_connect}s http %{http_code}\n" \
		"https://${ip}:6443/healthz" 2>&1 || echo "tcp/6443: curl exit $?"
done
exit 0
