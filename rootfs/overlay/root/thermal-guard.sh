#!/bin/sh
# CPE thermal guard: log temperatures and shed load before the phone cooks
# itself in a closed cabinet.  Thresholds (mu300-linux uses the same idea):
#   >= 85 C  -> stop the AP (hostapd) and log
#   >= 75 C  -> log a warning every cycle
# Runs from a procd service (thermalguard) every 60 s.
LOG=/root/thermal.log
HOT=85000
WARN=75000
max=0; maxz=""
for z in /sys/class/thermal/thermal_zone*/; do
	t=$(cat "$z/temp" 2>/dev/null) || continue
	[ -n "$t" ] || continue
	if [ "$t" -gt "$max" ] 2>/dev/null; then
		max=$t; maxz=$(cat "$z/type" 2>/dev/null)
	fi
done
[ -n "$maxz" ] || exit 0
if [ "$max" -ge "$HOT" ]; then
	echo "[$(date +%H:%M:%S)] HOT ${maxz}=$((max/1000))C - stopping hostapd to shed load" >>$LOG
	kill $(cat /var/run/hostapd-wlan0.pid 2>/dev/null) 2>/dev/null
elif [ "$max" -ge "$WARN" ]; then
	echo "[$(date +%H:%M:%S)] WARN ${maxz}=$((max/1000))C" >>$LOG
fi
