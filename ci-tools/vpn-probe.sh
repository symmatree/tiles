#!/usr/bin/env bash
# vpn-probe.sh <ip>... -- report how the runner would route each address, and the
# runner's own addressing, without sending anything to the addresses.
#
# For the intermittent "dial tcp 10.0.128.11:6443: connect: no route to host" plan
# failures. On run 47017783724 the runner's NIC was 10.0.132.5 and
# `ip route get 10.0.128.10` answered `dev enp39s0`, not `dev wg0`: a local subnet
# route on the runner covering 10.0.128.x beat the tunnel's 10.0.0.0/16, so the
# packets never entered the tunnel. On a passing run it answered `dev wg0`. This
# records the runner's addresses and routing table on every run so the subnets
# GitHub hands out (prefix length, gateway) can be seen before choosing a fix.
# It only reports; it always exits 0.
set -uo pipefail

echo "=== $(date -u +%FT%TZ) runner addresses ==="
ip -4 -br addr || true
echo "=== routes (main table) ==="
ip -4 route || true
echo "=== policy rules ==="
ip -4 rule || true
echo "=== route lookup per address (local; sends nothing) ==="
for ip in "$@"; do
	ip -4 -o route get "${ip}" 2>&1 || true
done
echo "=== tunnel ==="
# latest-handshakes / transfer print "<peer public key> <value>"; keep only the value.
hs=$(sudo wg show wg0 latest-handshakes | awk '{print $2}')
if [ "${hs:-0}" -eq 0 ]; then echo "handshake: none yet"; else echo "handshake age: $(($(date +%s) - hs))s"; fi
sudo wg show wg0 transfer | awk '{print "rx " $2 " B, tx " $3 " B"}'
exit 0
