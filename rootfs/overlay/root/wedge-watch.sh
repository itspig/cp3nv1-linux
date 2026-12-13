#!/bin/sh
# Wedge watchdog: D-state accumulation = RTNL/cmd_lock queue (2026-12-13).
# Capture stacks once, then force-reboot. Headless CPE must self-recover.
LOG=/root/wedge-watch.log
log() { echo "[$(date '+%H:%M:%S')] $*" >> $LOG; }
dcount() {
	n=0
	for s in /proc/[0-9]*/stat; do
		[ -r "$s" ] || continue
		st=$(awk '{print $3}' "$s" 2>/dev/null)
		[ "$st" = "D" ] && n=$((n + 1))
	done
	echo $n
}
log "=== wedge-watch start ==="
bad=0
while true; do
	sleep 30
	up=$(cut -d. -f1 /proc/uptime)
	[ "$up" -lt 300 ] && continue
	d=$(dcount)
	load=$(awk '{print int($1)}' /proc/loadavg)
	if [ "$d" -ge 3 ] && [ "$load" -ge 3 ]; then
		bad=$((bad + 1))
		log "D=$d load=$load bad=$bad"
	else
		bad=0
	fi
	if [ "$bad" -ge 2 ]; then
		log "WEDGE confirmed D=$d load=$load, capturing stacks"
		{
			echo "=== wedge capture $(date) uptime=$up D=$d ==="
			for p in /proc/[0-9]*; do
				[ "$(awk '{print $3}' $p/stat 2>/dev/null)" = "D" ] || continue
				echo "--- $p $(cat $p/comm 2>/dev/null)"
				cat $p/stack 2>/dev/null
			done
			dmesg | tail -n 100
		} >> /root/wedge-capture.log 2>&1
		sync
		log "reboot -f"
		reboot -f
		sleep 60
	fi
done
