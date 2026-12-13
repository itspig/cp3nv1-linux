#!/bin/sh
# Beacon-freeze watchdog v2 (2026-12-14): tx_packets only counts host data
# frames, firmware beacons do not increment it, so an idle AP looks frozen.
# Require an associated station AND tx+rx both frozen. reloads only resets
# when traffic actually moves after a reload (v1 reset it every cycle, so
# escalation never fired and it reloaded every 3 minutes forever).
LOG=/root/ap-watch.log
prev_tx=-1; prev_rx=-1; frozen=0; reloads=0
sleep 180
while true; do
	tx=$(cat /sys/class/net/wlan0/statistics/tx_packets 2>/dev/null || echo -1)
	rx=$(cat /sys/class/net/wlan0/statistics/rx_packets 2>/dev/null || echo -1)
	sta=$(iw dev wlan0 station dump 2>/dev/null | grep -c '^Station')
	if [ "$sta" -ge 1 ] && [ "$tx" = "$prev_tx" ] && [ "$rx" = "$prev_rx" ] && [ "$tx" != "-1" ]; then
		frozen=$((frozen+1))
	else
		frozen=0
		[ "$tx" != "$prev_tx" ] && reloads=0
	fi
	prev_tx=$tx; prev_rx=$rx
	if [ "$frozen" -ge 3 ]; then
		echo "$(date) beacon frozen tx=$tx rx=$rx sta=$sta reloads=$reloads" >> $LOG
		dmesg | grep -vE 'loopcheck|WCN_VER|sipa_|sprd-fgu' | tail -n 80 >> $LOG
		if [ "$reloads" -ge 2 ]; then
			echo "$(date) escalating to reboot" >> $LOG; sync; reboot -f
		fi
		reloads=$((reloads+1)); frozen=0
		timeout 30 wifi reload >/dev/null 2>&1 || wifi up >/dev/null 2>&1
		sleep 60; prev_tx=-1; prev_rx=-1
	fi
	sleep 30
done
