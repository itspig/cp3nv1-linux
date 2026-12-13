#!/bin/sh
# netifd owns AP when wireless UCI exists; manual path must not fight it
[ -f /etc/config/wireless ] && exit 0
# Keep the CPE AP alive: if hostapd died, wlan0 lost its AP type or address,
# or the DHCP instance is gone, re-run the bring-up (bounded, logged).
# Never kills anything stuck in a driver call - it only checks and restarts.
LOG=/root/ap-guard.log
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
tmo(){ s=$1; shift; "$@" & p=$!; ( sleep "$s"; kill -9 $p 2>/dev/null ) & w=$!; wait $p 2>/dev/null; rc=$?; kill -9 $w 2>/dev/null; return $rc; }
log "=== ap-guard start ==="
while :; do
	sleep 60
	[ -d /sys/class/net/wlan0 ] || { log "no wlan0 (module not loaded) - skip"; continue; }
	ap=$(ps | grep -c '[h]ostapd -B')
	typ=$(tmo 5 iw dev wlan0 info 2>/dev/null | grep -c 'type AP')
	dh=$(ps | grep -c '[c]pe-dhcp')
	if [ "$ap" = "0" ] || [ "$typ" = "0" ]; then
		log "AP down (hostapd=$ap type_ap=$typ) -> re-run ap-test2"
		timeout_pid=""
		sh /root/ap-test2.sh >/dev/null 2>&1
		sh /root/cpe-lan.sh >/dev/null 2>&1
		log "bring-up attempted: hostapd=$(ps | grep -c '[h]ostapd -B')"
	elif [ "$dh" = "0" ]; then
		log "DHCP instance gone -> re-run cpe-lan"
		sh /root/cpe-lan.sh >/dev/null 2>&1
	fi
done
