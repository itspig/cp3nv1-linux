#!/bin/sh
# Wedge watchdog v2 (2026-12-14): sipa-* kernel threads sit in D during
# boot/dial and caused false reboots at uptime 343s; exclude them, raise
# boot grace to 600s, and capture S-state stacks of likely RTNL holders.
# v3 (2026-12-14): RTNL holder still unidentified, so capture more, and
# capture earlier. A first bad sample (bad=1) now snapshots without
# rebooting - by bad=3 (90 s later) a transient holder may be gone.
# Added per capture: wchan (cheap, survives when stack is empty), thread
# stacks of suspect processes (the holder may be a hostapd/netifd thread,
# not the main task), /proc/net/dev + loadavg + meminfo head (procfs only,
# no RTNL - never run ip/iw here, they queue behind the wedge), and
# /proc/lock_stat rtnl lines when present. lock_stat needs
# CONFIG_LOCK_STAT, which release OpenWrt kernels normally leave off, so
# expect "unavailable"; the capture says so explicitly instead of leaving
# a silent gap. Capture log rotates at 1 MB so early captures cannot fill
# the overlay.
LOG=${WEDGE_LOG:-/root/wedge-watch.log}
CAPTURE=${WEDGE_CAPTURE:-/root/wedge-capture.log}
PROC=${WEDGE_PROC:-/proc}
log() { echo "[$(date '+%H:%M:%S')] $*" >> $LOG; }
dcount() {
	n=0
	for s in $PROC/[0-9]*/stat; do
		[ -r "$s" ] || continue
		case "$(cat ${s%/stat}/comm 2>/dev/null)" in sipa-*) continue;; esac
		st=$(awk '{print $3}' "$s" 2>/dev/null)
		[ "$st" = "D" ] && n=$((n + 1))
	done
	echo $n
}
capture() { # capture <label> <uptime> <dcount>
	if [ -f "$CAPTURE" ] && [ "$(wc -c < "$CAPTURE" 2>/dev/null || echo 0)" -gt 1048576 ]; then
		tail -c 524288 "$CAPTURE" > "$CAPTURE.tmp" 2>/dev/null && mv "$CAPTURE.tmp" "$CAPTURE"
	fi
	{
		echo "=== wedge capture $1 $(date) uptime=$2 D=$3 ==="
		echo "--- loadavg"; cat $PROC/loadavg 2>/dev/null
		echo "--- meminfo"; head -n 5 $PROC/meminfo 2>/dev/null
		if [ -r "$PROC/lock_stat" ]; then
			echo "--- lock_stat (rtnl)"
			grep -i rtnl "$PROC/lock_stat" 2>/dev/null | head -n 20
		else
			echo "--- lock_stat: unavailable (kernel without CONFIG_LOCK_STAT)"
		fi
		echo "--- net/dev (procfs, no RTNL)"; cat $PROC/net/dev 2>/dev/null
		for p in $PROC/[0-9]*; do
			[ -d "$p" ] || continue
			st=$(awk '{print $3}' $p/stat 2>/dev/null)
			cm=$(cat $p/comm 2>/dev/null)
			case "$st:$cm" in
			D:*) ;;
			*:hostapd|*:iw|*:netifd|*:dnsmasq|*:wpa_supplicant|*:ubusd|*:odhcpd|*:procd|*:rpcd) ;;
			*) continue;;
			esac
			echo "--- $p $cm state=$st wchan=$(cat $p/wchan 2>/dev/null)"
			head -n 40 $p/stack 2>/dev/null
			# Thread stacks: RTNL may be held by a worker thread.
			tn=0
			for t in $p/task/[0-9]*; do
				[ -d "$t" ] || continue
				[ "$t" = "$p/task/${p##*/}" ] && continue
				tn=$((tn + 1)); [ $tn -gt 16 ] && break
				echo "--- $t $(cat $t/comm 2>/dev/null) state=$(awk '{print $3}' $t/stat 2>/dev/null) wchan=$(cat $t/wchan 2>/dev/null)"
				head -n 20 $t/stack 2>/dev/null
			done
		done
		echo "--- dmesg tail"
		dmesg | grep -vE 'loopcheck|WCN_VER|sipa_' | tail -n 100
	} >> "$CAPTURE" 2>&1
}
if [ "${WEDGE_LIB_ONLY:-0}" != 1 ]; then
log "=== wedge-watch v3 start ==="
bad=0
while true; do
	sleep 30
	up=$(cut -d. -f1 /proc/uptime)
	[ "$up" -lt 600 ] && continue
	d=$(dcount)
	load=$(awk '{print int($1)}' /proc/loadavg)
	if [ "$d" -ge 3 ] && [ "$load" -ge 3 ]; then
		bad=$((bad + 1)); log "D=$d load=$load bad=$bad"
		[ "$bad" -eq 1 ] && capture early "$up" "$d"
	else
		bad=0
	fi
	if [ "$bad" -ge 3 ]; then
		log "WEDGE confirmed D=$d load=$load, capturing stacks"
		capture confirmed "$up" "$d"
		log "reboot -f"; reboot -f; sleep 60
	fi
done
fi
