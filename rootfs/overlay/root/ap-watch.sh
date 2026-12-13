#!/bin/sh
# Beacon-freeze watchdog v3 (audit 2026-12-14): no busybox timeout applet on
# this image; reloads only resets when a station is present AND tx+rx both
# moved since before the reload (sentinel -1 must not count as traffic).
LOG=/root/ap-watch.log
prev_tx=-1; prev_rx=-1; frozen=0; reloads=0; base_tx=-1; base_rx=-1
trim(){ [ $(wc -c < $LOG 2>/dev/null || echo 0) -gt 262144 ] && tail -c 131072 $LOG > $LOG.t && mv $LOG.t $LOG; }
sleep 180
while true; do
	tx=$(cat /sys/class/net/wlan0/statistics/tx_packets 2>/dev/null || echo -1)
	rx=$(cat /sys/class/net/wlan0/statistics/rx_packets 2>/dev/null || echo -1)
	sta=$(iw dev wlan0 station dump 2>/dev/null | grep -c '^Station')
	if [ "$sta" -ge 1 ] && [ "$base_tx" -ge 0 ] && [ "$tx" -gt "$base_tx" ] && [ "$rx" -gt "$base_rx" ]; then
		reloads=0; base_tx=-1; base_rx=-1
	fi
	if [ "$sta" -ge 1 ] && [ "$tx" = "$prev_tx" ] && [ "$rx" = "$prev_rx" ] && [ "$tx" != "-1" ]; then
		frozen=$((frozen+1))
	else
		frozen=0
	fi
	prev_tx=$tx; prev_rx=$rx
	if [ "$frozen" -ge 6 ]; then
		trim; echo "$(date) beacon frozen tx=$tx rx=$rx sta=$sta reloads=$reloads" >> $LOG
		dmesg | grep -vE 'loopcheck|WCN_VER|sipa_|sprd-fgu' | tail -n 40 >> $LOG
		if [ "$reloads" -ge 2 ]; then
			echo "$(date) escalating to reboot" >> $LOG; reboot -f
		fi
		base_tx=$tx; base_rx=$rx; reloads=$((reloads+1)); frozen=0
		wifi reload >/dev/null 2>&1
		sleep 60; prev_tx=-1; prev_rx=-1
	fi
	sleep 30
done
