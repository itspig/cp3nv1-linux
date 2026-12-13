#!/bin/sh
# Wedge watchdog v2 (2026-12-14): sipa-* kernel threads sit in D during
# boot/dial and caused false reboots at uptime 343s; exclude them, raise
# boot grace to 600s, and capture S-state stacks of likely RTNL holders.
LOG=/root/wedge-watch.log
log() { echo "[$(date '+%H:%M:%S')] $*" >> $LOG; }
dcount() {
	n=0
	for s in /proc/[0-9]*/stat; do
		[ -r "$s" ] || continue
		case "$(cat ${s%/stat}/comm 2>/dev/null)" in sipa-*) continue;; esac
		st=$(awk '{print $3}' "$s" 2>/dev/null)
		[ "$st" = "D" ] && n=$((n + 1))
	done
	echo $n
}
log "=== wedge-watch v2 start ==="
bad=0
while true; do
	sleep 30
	up=$(cut -d. -f1 /proc/uptime)
	[ "$up" -lt 600 ] && continue
	d=$(dcount)
	load=$(awk '{print int($1)}' /proc/loadavg)
	if [ "$d" -ge 3 ] && [ "$load" -ge 3 ]; then
		bad=$((bad + 1)); log "D=$d load=$load bad=$bad"
	else
		bad=0
	fi
	if [ "$bad" -ge 2 ]; then
		log "WEDGE confirmed D=$d load=$load, capturing stacks"
		{
			echo "=== wedge capture $(date) uptime=$up D=$d ==="
			for p in /proc/[0-9]*; do
				st=$(awk '{print $3}' $p/stat 2>/dev/null)
				cm=$(cat $p/comm 2>/dev/null)
				case "$st:$cm" in
				D:*) ;;
				*:hostapd|*:iw|*:netifd|*:dnsmasq|*:wpa_supplicant) ;;
				*) continue;;
				esac
				echo "--- $p $cm state=$st"
				cat $p/stack 2>/dev/null
			done
			dmesg | grep -vE 'loopcheck|WCN_VER|sipa_' | tail -n 100
		} >> /root/wedge-capture.log 2>&1
		sync; log "reboot -f"; reboot -f; sleep 60
	fi
done
