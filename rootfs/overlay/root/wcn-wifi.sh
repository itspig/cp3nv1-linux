#!/bin/sh
# Boot: load WCN modules, then netifd wifi up (UCI wireless), then CPE LAN.
# Replaces ap-auto/ap-test2 manual hostapd. Background only, never blocks rcS.
LOG=/root/wcn-wifi.log
log() { echo "[$(date '+%H:%M:%S')] $*" >> $LOG; }
log "=== wcn-wifi start ==="
M=/lib/modules/$(uname -r)
for m in wcn_bsp sprd_wlan_combo; do
	lsmod | grep -q "^$m" && { log "$m already loaded"; continue; }
	insmod "$M/$m.ko" >>$LOG 2>&1; log "insmod $m rc=$?"
done
i=0; while [ ! -d /sys/class/ieee80211/phy0 ] && [ $i -lt 30 ]; do i=$((i+1)); sleep 1; done
[ -d /sys/class/ieee80211/phy0 ] || { log "ABORT no phy0"; exit 1; }
log "phy0 present, wifi up"
ok=0
for try in 1 2 3; do
	wifi up >>$LOG 2>&1; log "wifi up try $try rc=$?"
	sleep 5
	if iw dev wlan0 info 2>/dev/null | grep -q 'type AP'; then ok=1; break; fi
	log "wlan0 not AP yet"
done
iw dev wlan0 info 2>/dev/null | grep -E 'ssid|type' >>$LOG
[ "$ok" = 1 ] || { log "ABORT AP did not come up"; exit 1; }
sh /root/cpe-lan.sh >/dev/null 2>&1
log "=== wcn-wifi done ==="
