#!/bin/sh
# Wedge watchdog v4 (2026-12-14).
#
# v3 proved the detection and disproved the remedy: 17:38 bad=1 D=4,
# 17:39 bad=3 D=6, "WEDGE confirmed", reboot -f ran at 17:39:08 - and
# the machine never rebooted.  Uptime kept climbing to 2565 s and then
# froze; only a physical restart recovered it.  busybox reboot -f is
# apparently not unconditional here (sync / kernel reboot path blocked
# behind the WCN shutdown or the corrupt EXT4 bitmap in messages), so
# v4 escalates: reboot -f in the background, wait 60 s, then sysrq-b
# (immediate reboot, no sync, no shutdown hooks), checking
# /proc/sys/kernel/sysrq first and enabling it if needed, then a second
# sysrq-b round.  If the box is still alive after all that, the loop
# keeps re-triggering instead of assuming the reboot worked.
#
# Second trigger, for the blind spot where only WCN is stuck and D/load
# stay under the v3 thresholds: AP tx+rx packet counters frozen across
# samples while a station is present AND tx_drop keeps rising.  The
# tx_drop condition is the half-open-vif signature (2026-12-14: ARP
# generated every second, dropped in iface_start_xmit with error 697,
# tx/rx frozen) and it is what separates a dead AP from an idle one -
# an associated but idle station also has frozen counters, but nothing
# is being dropped.  Counters come from /proc/net/dev and station
# presence from /proc/net/arp (complete entries on the AP interface):
# procfs only, never iw/ip, which queue behind the very RTNL wedge
# this script exists to escape (hostapd itself was D in
# nl80211_pre_doit/rtnl_lock).  Note tx_drop only rises on this path
# since the wcn-halfopen-xmit driver patch counts the drop; on older
# modules this trigger stays silent and v3 behaviour is unchanged.
#
# Every external command is bounded.  There is no busybox timeout
# applet on this image, so bounded() is setsid + a watcher that
# kill -9s the process group.  capture() and dcount() run in a
# background subshell with a bounded wait for the same reason: a
# watchdog that blocks inside its own diagnostics is just another
# D-state process.  sipa-* kernel threads are still excluded from the
# D count (they sit in D during boot/dial and caused false reboots).
LOG=${WEDGE_LOG:-/root/wedge-watch.log}
CAPTURE=${WEDGE_CAPTURE:-/root/wedge-capture.log}
PROC=${WEDGE_PROC:-/proc}
SYSRQ_TRIGGER=${WEDGE_SYSRQ_TRIGGER:-/proc/sysrq-trigger}
SYSRQ_CTL=${WEDGE_SYSRQ_CTL:-/proc/sys/kernel/sysrq}
REBOOT_CMD=${WEDGE_REBOOT_CMD:-reboot}
POLL=${WEDGE_POLL:-30}
GRACE=${WEDGE_GRACE:-600}
REBOOT_WAIT=${WEDGE_REBOOT_WAIT:-60}
CMD_TO=${WEDGE_CMD_TIMEOUT:-20}
AP_IF=${WEDGE_AP_IF:-wlan0}
AP_BAD_MAX=${WEDGE_AP_BAD:-6}
log() { echo "[$(bounded 5 date '+%H:%M:%S' 2>/dev/null)] $*" >> "$LOG"; }

# bounded <secs> <cmd...>: run cmd in its own session, kill -9 the
# whole process group after <secs>.  Returns the command's exit code
# (137 when the watcher had to kill it).
bounded() {
	_secs=$1; shift
	setsid "$@" & _pid=$!
	# Watcher must not inherit stdout: in a command substitution its
	# sleep would hold the pipe open for the full timeout.
	( sleep "$_secs"; kill -9 -"$_pid" 2>/dev/null ) >/dev/null 2>&1 & _watch=$!
	wait "$_pid" 2>/dev/null; _rc=$?
	kill -9 "$_watch" 2>/dev/null; wait "$_watch" 2>/dev/null
	return $_rc
}

# bounded_bg <secs> <outfile> <cmd-or-function...>: same bound for
# shell functions, which setsid cannot exec.  The subshell is killed
# on timeout; orphaned children cannot block the watchdog.
bounded_bg() {
	_secs=$1; _out=$2; shift 2
	( "$@" ) > "$_out" 2>/dev/null & _pid=$!
	_n=0
	while kill -0 "$_pid" 2>/dev/null && [ "$_n" -lt "$_secs" ]; do
		sleep 1; _n=$((_n + 1))
	done
	if kill -0 "$_pid" 2>/dev/null; then
		kill -9 "$_pid" 2>/dev/null; wait "$_pid" 2>/dev/null
		return 124
	fi
	wait "$_pid" 2>/dev/null
}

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
		echo "--- net/arp"; cat $PROC/net/arp 2>/dev/null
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
		bounded 10 dmesg 2>/dev/null | grep -vE 'loopcheck|WCN_VER|sipa_' | tail -n 100
	} >> "$CAPTURE" 2>&1
}

capture_bounded() { # capture_bounded <label> <uptime> <dcount>
	bounded_bg "$CMD_TO" /dev/null capture "$1" "$2" "$3" ||
		log "capture $1 timed out after ${CMD_TO}s, continuing"
}

# ap_probe: echo "<rx_packets> <tx_packets> <tx_drop> <station 0/1>"
# from procfs only.  Empty output when the interface is absent.
ap_probe() {
	stats=$(bounded 5 awk -v ifc="$AP_IF:" \
		'$1 == ifc { print $3, $11, $13 }' $PROC/net/dev 2>/dev/null)
	[ -n "$stats" ] || return 0
	sta=0
	bounded 5 awk -v ifc="$AP_IF" \
		'$6 == ifc && $3 != "0x0" { found = 1 } END { exit !found }' \
		$PROC/net/arp 2>/dev/null && sta=1
	echo "$stats $sta"
}

# AP frozen-counter state, kept in globals: ap_sample must run in the
# main shell, not a command substitution.
AP_BAD=0; AP_PREV_RX=-1; AP_PREV_TX=-1; AP_PREV_DROP=-1
ap_sample() {
	set -- $(ap_probe)
	if [ $# -ne 4 ]; then
		AP_BAD=0; AP_PREV_RX=-1; AP_PREV_TX=-1; AP_PREV_DROP=-1
		return
	fi
	if [ "$AP_PREV_RX" -ge 0 ] && [ "$1" = "$AP_PREV_RX" ] &&
	   [ "$2" = "$AP_PREV_TX" ] && [ "$3" -gt "$AP_PREV_DROP" ] &&
	   [ "$4" = 1 ]; then
		AP_BAD=$((AP_BAD + 1))
		log "AP frozen rx=$1 tx=$2 tx_drop=$3 station=1 ap_bad=$AP_BAD"
	else
		AP_BAD=0
	fi
	AP_PREV_RX=$1; AP_PREV_TX=$2; AP_PREV_DROP=$3
}

sysrq_b() { # sysrq_b [force-enable]
	ctl=$(cat "$SYSRQ_CTL" 2>/dev/null || echo unknown)
	if [ "$ctl" = 0 ] || [ "${1:-}" = force ]; then
		log "enabling sysrq (ctl was $ctl)"
		echo 1 > "$SYSRQ_CTL" 2>/dev/null ||
			log "sysrq ctl write failed"
	fi
	log "sysrq b (ctl=$ctl)"
	echo b > "$SYSRQ_TRIGGER" 2>/dev/null ||
		{ log "sysrq-trigger write failed"; return 1; }
}

# Multi-level reboot: reboot -f, then sysrq-b, then force-enable +
# sysrq-b again, waiting REBOOT_WAIT between levels.  Every level is
# fire-and-wait, never a blocking call: the 2026-12-14 wedge is what
# happens when the remedy itself blocks.
do_reboot() {
	log "reboot -f (background, ${REBOOT_WAIT}s before sysrq escalation)"
	setsid "$REBOOT_CMD" -f >> "$LOG" 2>&1 & _pid=$!
	sleep "$REBOOT_WAIT"
	kill -9 -"$_pid" 2>/dev/null
	log "still alive after reboot -f, escalating to sysrq"
	sysrq_b
	sleep "$REBOOT_WAIT"
	log "still alive after sysrq b, forcing sysrq on and retrying"
	sysrq_b force
	sleep "$REBOOT_WAIT"
	log "still alive after all reboot levels; loop will re-trigger"
}

if [ "${WEDGE_LIB_ONLY:-0}" != 1 ]; then
log "=== wedge-watch v4 start ==="
bad=0; attempted=0
while true; do
	sleep "$POLL"
	read up _ < $PROC/uptime 2>/dev/null; up=${up%%.*}
	case "$up" in ''|*[!0-9]*) up=0;; esac
	if [ "$up" -lt "$GRACE" ]; then
		bad=0; AP_BAD=0; AP_PREV_RX=-1; AP_PREV_TX=-1; AP_PREV_DROP=-1
		continue
	fi
	tmp=${TMPDIR:-/tmp}/wedge-dcount.$$
	if bounded_bg "$CMD_TO" "$tmp" dcount; then
		d=$(cat "$tmp" 2>/dev/null); case "$d" in ''|*[!0-9]*) d=0;; esac
	else
		# /proc itself not answering is a wedge sample, not a pass.
		log "dcount timed out after ${CMD_TO}s"
		d=99
	fi
	rm -f "$tmp"
	read load _ < $PROC/loadavg 2>/dev/null; load=${load%%.*}
	case "$load" in ''|*[!0-9]*) load=0;; esac
	if [ "$d" -ge 3 ] && [ "$load" -ge 3 ]; then
		bad=$((bad + 1)); log "D=$d load=$load bad=$bad"
		[ "$bad" -eq 1 ] && [ "$attempted" -eq 0 ] &&
			capture_bounded early "$up" "$d"
	else
		bad=0
	fi
	ap_sample
	[ "$AP_BAD" -eq 1 ] && [ "$attempted" -eq 0 ] &&
		capture_bounded early-ap "$up" "$d"
	if [ "$bad" -ge 3 ] || [ "$AP_BAD" -ge "$AP_BAD_MAX" ]; then
		log "WEDGE confirmed D=$d load=$load bad=$bad ap_bad=$AP_BAD"
		[ "$attempted" -eq 0 ] && capture_bounded confirmed "$up" "$d"
		attempted=1
		do_reboot
		bad=0; AP_BAD=0; AP_PREV_RX=-1; AP_PREV_TX=-1; AP_PREV_DROP=-1
	fi
done
fi
