#!/bin/sh
# Bring the 5G data plane up on CP3NV1 (Coolpad Daguan 3, UMS9620).
#
# Split of responsibility, and it matters:
#   * atd2 owns /dev/wwan0at0 exclusively.  Closing that fd while the CP is
#     alive leaves the CP's AT server silent until the next CP restart, so
#     there is exactly one daemon and every AT goes through /root/atd.cmd.
#   * atd2 runs in "sfun" mode, which is what drives the radio: probe for a
#     live CP, then CFUN=0 -> SFUN=2 -> band locks -> SFUN=4 and wait for
#     registration.  That sequence must live in ONE place; running a second
#     copy from here (as an earlier version did, with atd2 in "hold" mode) put
#     two conflicting power-change sequences on the same channel and wedged
#     the whole system on a CP reset loop.
#   * this script therefore starts atd2 and then waits for it to report that
#     the radio is up, and only handles the PDP context and the interface.
#
# The PHY CP asserts in drv_rfcom_com.c:1236 unless crystal_type is valid;
# modem_control copies this kernel's /proc/cmdline verbatim into the CP command
# line, so gomodem.sh bind-mounts a cmdline with "crystal=1" (DCXO).
#
# Reading the bearer's address back out of the log is where this script silently
# stalled once: atd2 writes "[NNNN] >> AT+...\r+URC...", so a /^+CGCONTRDP:/
# anchor never matched, pdp_addr() returned an empty string, and the loop below
# re-ran pdp_up() forever without ever configuring sipa_eth0 (measured
# 2026-12-11: PDP was up with 10.106.10.101 and the interface stayed DOWN).
# The extraction is a field cut now, not a line-anchored pattern.
LOG=/root/data.log
ATD_CMD=/root/atd.cmd
ATD_LOG=/root/atd.log
ATD=/root/atd2
DEV=/dev/wwan0at0
IF=sipa_eth0
CARD=0
APN=${APN:-3gnet}
KMOD=sipa-dele.ko
KMOD_DIR=/lib/modules/$(uname -r)/extra

log() { echo "[$(date +%H:%M:%S)] $*" >>$LOG; }

at() {                                # at <cmd> <wait-s>: lines it produced
	before=$(wc -l <$ATD_LOG 2>/dev/null || echo 0)
	printf '%s\n' "$1" >$ATD_CMD
	sleep "$2"
	tail -n +$((before + 1)) $ATD_LOG 2>/dev/null | tr -d '\r'
}

start_atd() {
	if ps 2>/dev/null | grep -v grep | grep -q "atd2 $DEV"; then
		log "atd2 already running"
		return 0
	fi
	[ -e "$DEV" ] || { log "no $DEV yet"; return 1; }
	for p in $(ps 2>/dev/null | grep atd2 | grep -v grep | awk '{print $1}'); do
		kill -9 "$p" 2>/dev/null
	done
	sleep 1
	: >$ATD_LOG
	# "sfun": probe the CP, then run the radio-on sequence once
	setsid $ATD $DEV $ATD_LOG sfun </dev/null >/root/atd2.err 2>&1 &
	sleep 2
	ps 2>/dev/null | grep -v grep | grep -q "atd2 $DEV" || {
		log "atd2 failed to start: $(head -2 /root/atd2.err 2>/dev/null)"
		return 1
	}
	log "atd2 up (sfun mode)"
	return 0
}

# atd2 runs the whole radio sequence itself and then keeps the channel busy for
# a 180 s registration watch (60 x 3 s).  Sending PDP commands into that window
# puts two users on the same AT channel and the CP ends up unhappy, so wait for
# its explicit "hand over" marker before touching the channel.
wait_radio() {
	i=0
	while [ $i -lt 70 ]; do
		if grep -q "sfun sequence complete" $ATD_LOG 2>/dev/null; then
			if grep -q '^+CFUN: 1' $ATD_LOG 2>/dev/null; then
				log "radio up"
				return 0
			fi
			log "atd2 finished but the radio is off"
			return 1
		fi
		i=$((i + 1))
		sleep 5
	done
	log "atd2 never finished its sequence"
	return 1
}

pdp_addr() {
	at "AT+SPACTCARD=$CARD;+CGCONTRDP=1" 6 |
		grep -a CGCONTRDP: $ATD_LOG | tail -1 | cut -d: -f2 | cut -d, -f4 | cut -d. -f1-4
}

configure_if() {
	addr=$1
	ip link set $IF up 2>/dev/null
	ip addr flush dev $IF 2>/dev/null
	ip addr add "$addr/8" dev $IF 2>/dev/null
	ethtool -K $IF tx off rx off 2>/dev/null
	ip rule show | grep -q "from $addr" || ip rule add from "$addr" lookup 100 2>/dev/null
	ip route replace default dev $IF table 100 2>/dev/null
}

pdp_up() {
	at "AT+SPACTCARD=$CARD;+CGDCONT=1,\"IP\",\"$APN\"" 6 >/dev/null
	at "AT+SPACTCARD=$CARD;+CGACT=1,1" 12 >/dev/null
	at "AT+SPACTCARD=$CARD;+CGDATA=\"M-ETHER\",1" 8 >/dev/null
}

verify() {
	addr=$1
	rx0=$(cat /sys/class/net/$IF/statistics/rx_packets 2>/dev/null || echo 0)
	/root/tcpcli2 "$addr" 223.5.5.5 443 2>&1 | grep -q "reply" && {
		rx1=$(cat /sys/class/net/$IF/statistics/rx_packets)
		log "data plane ok (rx $rx0 -> $rx1)"
		return 0
	}
	return 1
}

main() {
	log "=== 5G data plane bring-up ==="
	# the delegate is what asks the CP for the WWAN downlink
	if [ "$(grep -c '^sipa_dele' /proc/modules 2>/dev/null)" = "0" ]; then
		insmod $KMOD_DIR/$KMOD 2>>$LOG && log "loaded $KMOD"
	fi
	start_atd || return 1
	wait_radio || return 1
	pdp_up || true
	# the CP asks for the downlink some seconds after the context is up and may
	# renumber the address; keep re-reading until real traffic passes
	i=0
	while [ $i -lt 15 ]; do
		addr=$(pdp_addr)
		if [ -z "$addr" ]; then
			pdp_up
			addr=$(pdp_addr)
		fi
		[ -n "$addr" ] && configure_if "$addr"
		[ -n "$addr" ] && verify "$addr" && { log "=== up ==="; return 0; }
		i=$((i + 1))
		sleep 10
	done
	log "interface up but no traffic yet"
	return 1
}

main
