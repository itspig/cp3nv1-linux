#!/bin/sh
# Beacon-freeze watchdog: AP up but tx_packets frozen across 3 checks (90s)
# means firmware stopped beaconing (SSID vanishes, no assert). Recover with
# wifi reload (safe since wcn-no-iftype-flip); escalate to reboot after 2
# failed reloads. Also snapshot dmesg tail for root-cause evidence.
LOG=/root/ap-watch.log
prev=-1; frozen=0; reloads=0
sleep 180
while true; do
	tx=$(cat /sys/class/net/wlan0/statistics/tx_packets 2>/dev/null || echo -1)
	if [ "$tx" = "$prev" ] && [ "$tx" != "-1" ]; then
		frozen=$((frozen+1))
	else
		frozen=0; reloads=0
	fi
	prev=$tx
	if [ "$frozen" -ge 3 ]; then
		echo "$(date) beacon frozen tx=$tx reloads=$reloads" >> $LOG
		dmesg | tail -n 60 >> $LOG
		if [ "$reloads" -ge 2 ]; then
			echo "$(date) escalating to reboot" >> $LOG; sync; reboot -f
		fi
		reloads=$((reloads+1)); frozen=0
		timeout 30 wifi reload >/dev/null 2>&1 || wifi up >/dev/null 2>&1
		sleep 60; prev=-1
	fi
	sleep 30
done
