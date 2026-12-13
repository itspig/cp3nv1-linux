#!/bin/sh
# netifd owns AP when wireless UCI exists; manual path must not fight it
[ -f /etc/config/wireless ] && exit 0
# Boot-time AP bring-up for the CPE (safe, non-blocking).
# Design rules learned from the S98 hang incident:
#  - runs in the BACKGROUND (setsid) so it can never block rcS
#  - every blocking call is bounded (no raw iw/i2cget without a timeout)
#  - waits for the 5G data plane first (no resource contention at boot)
#  - never kills anything stuck in a driver call
#  - idempotent: skips if the AP is already up
LOG=/root/ap-auto.log
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
tmo(){ s=$1; shift; "$@" & p=$!; ( sleep "$s"; kill -9 $p 2>/dev/null ) & w=$!; wait $p 2>/dev/null; rc=$?; kill -9 $w 2>/dev/null; return $rc; }

log "=== ap-auto boot wait ==="
# wait up to 3 min for 5G to be up (sipa_eth0 has an address)
i=0
while [ $i -lt 36 ]; do
	ip -4 addr show sipa_eth0 2>/dev/null | grep -q inet && break
	i=$((i + 1)); sleep 5
done
if ! ip -4 addr show sipa_eth0 2>/dev/null | grep -q inet; then
	log "5G never came up - not starting AP"; exit 0
fi
log "5G up, bringing AP"

# module must not be loaded yet (fresh boot); load and bring up AP via the
# proven ap-test2 script, then configure the CPE LAN side.
if [ ! -d /sys/class/net/wlan0 ]; then
	sh /root/ap-test2.sh >/dev/null 2>&1
fi
sh /root/cpe-lan.sh >/dev/null 2>&1
ap=$(ps | grep -c '[h]ostapd -B')
dh=$(ps | grep -c '[c]pe-dhcp')
log "=== ap-auto done: hostapd=$ap dhcp=$dh wlan0=$(ip -4 addr show wlan0 2>/dev/null | grep -oE 'inet [0-9.]+' | awk '{print $2}') ==="

# AP is up: stay resident so procd respawn does not re-run this
# every 5 s (each run polls ip and reloads the firewall).
# ap-guard handles AP-down recovery separately.
while true; do sleep 3600; done
