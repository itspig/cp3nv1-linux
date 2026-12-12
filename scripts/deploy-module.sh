#!/bin/bash
# Deploy a WCN module release to the phone with a symbol-level gate.
#
# Why this exists: the 2026-12-12 session lost three client-association
# tests to a CMD_TX_DATA call site that sat in a function the patch set
# never touched, and source-level greps on a *different* donor revision
# kept saying "no callers".  The gate below disassembles the actual
# artifact and refuses to ship if sc2355_xmit_data2cmd_wq still has a
# caller - that is the check that finally caught it.
#
# usage: scripts/deploy-module.sh <sha7> [--dry-run]
#   requires: aarch64-linux-gnu-objdump, curl, the komari.sh CLI,
#             gh-proxy reachable from both this host and the phone
set -euo pipefail

SHA=${1:?usage: deploy-module.sh <sha7>}
HERE=$(cd "$(dirname "$0")/.." && pwd)
KOMARI=${KOMARI:-$HERE/../Chats/scripts/komari.sh}
NODE=${NODE:-MIFI}
BASE="https://github.com/itspig/cp3nv1-linux/releases/download/modules-$SHA"
PROXY="http://gh-proxy.com/$BASE"
ART=/root/wcn-$SHA.ko

echo "== download $SHA =="
curl -sL "$PROXY/sprd_wlan_combo.ko" -o "$ART"
SIZE=$(stat -c%s "$ART")
[ "$SIZE" -gt 20000000 ] || { echo "FAIL: artifact is $SIZE bytes"; exit 1; }
MD5=$(md5sum "$ART" | awk '{print $1}')
echo "size $SIZE  md5 $MD5"

echo "== symbol gate: CMD_TX_DATA callers =="
aarch64-linux-gnu-objdump -d "$ART" > /tmp/wcn-$SHA.dis
FN=$(grep -E '^[0-9a-f]+ <sc2355_xmit_data2cmd_wq>:' /tmp/wcn-$SHA.dis | awk '{print $1}')
[ -n "$FN" ] || { echo "FAIL: symbol not found"; exit 1; }
CALLERS=$(grep -c "bl.*<$FN> <sc2355_xmit_data2cmd_wq>" /tmp/wcn-$SHA.dis || true)
echo "callers of sc2355_xmit_data2cmd_wq: $CALLERS"
if [ "$CALLERS" != "0" ]; then
	grep -n "bl.*<$FN> <sc2355_xmit_data2cmd_wq>" /tmp/wcn-$SHA.dis | head -5
	echo "FAIL: the module still pushes data through the command channel"
	exit 1
fi
echo "gate passed"

[ "${2:-}" = "--dry-run" ] && { echo "dry run: not touching the phone"; exit 0; }

echo "== phone download =="
"$KOMARI" exec "$NODE" "uclient-fetch -T 600 -O /tmp/wcn-new.ko '$PROXY/sprd_wlan_combo.ko' 2>&1 | tail -1"
GOT=$("$KOMARI" exec "$NODE" "md5sum /tmp/wcn-new.ko | awk '{print \$1}'" | tr -d '\r' | tail -1)
[ "$GOT" = "$MD5" ] || { echo "FAIL: phone md5 $GOT != $MD5"; exit 1; }
echo "phone md5 matches"

echo "== install (module must not be loaded) =="
LOADED=$("$KOMARI" exec "$NODE" "lsmod | grep -c '^sprd_wlan_combo'" | tr -d '\r' | tail -1)
[ "$LOADED" = "0" ] || { echo "FAIL: sprd_wlan_combo is loaded; reboot first"; exit 1; }
"$KOMARI" exec "$NODE" "K=/lib/modules/\$(uname -r)/sprd_wlan_combo.ko; cp \$K \$K.prev-$SHA; cp /tmp/wcn-new.ko \$K; md5sum \$K"
echo "installed; run /root/ap-test2.sh on the node to bring the AP up"
