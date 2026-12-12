#!/bin/sh
# CPE long-run monitor: one line per minute (procd respawns if it dies).
# Evidence for the C4 stability gate: asserts must stay 0, hostapd/dhcp up,
# wlan0 addressed, 5G up, VREG capped.
LOG=/root/cpe-steady.log
FG=/sys/class/power_supply/sc27xx-fgu
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
log "# start (pid $$)"
while :; do
	a=$(dmesg 2>/dev/null | grep -c 'Assert in cmd_tx')
	st=$(iw dev wlan0 station dump 2>/dev/null | grep -c Station)
	ap=$(ps 2>/dev/null | grep -c '[h]ostapd -B')
	dh=$(ps 2>/dev/null | grep -c '[c]pe-dhcp')
	ip=$(ip -4 addr show wlan0 2>/dev/null | grep -oE 'inet [0-9.]+' | awk '{print $2}')
	g5=$(ip -4 addr show sipa_eth0 2>/dev/null | grep -c inet)
	cap=$(cat $FG/capacity 2>/dev/null)
	cur=$(cat $FG/current_now 2>/dev/null)
	tmp=$(cat $FG/temp 2>/dev/null)
	ld=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)
	log "asserts=$a sta=$st hostapd=$ap dhcp=$dh wlan0=$ip 5g=$g5 cap=$cap cur=$cur temp=$tmp load=[$ld]"
	sleep 60
done
