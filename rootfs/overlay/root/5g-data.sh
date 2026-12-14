#!/bin/sh
# Bring the 5G data plane up on CP3NV1 (Coolpad Daguan 3, UMS9620).
# atd2 owns /dev/wwan0at0 exclusively; every AT goes through /root/atd.cmd.
#
# v2 (2026-12-12 postmortem of the 18:25 outage + slow dials):
#  - BUG: wait_radio/pdp_addr grepped the whole cumulative atd.log, so a
#    restart faked "radio up" from a 10-minute-old +CEREG line and never
#    escalated; pdp_addr could return an address from an older context.
#    Both now parse ONLY the response of their own AT call.
#  - BUG: verify/watch ran tcpcli2 with no timeout - on a dead bearer the
#    supervise shell hung forever (no redial, no log, no exit).  Wrapped
#    in `timeout 15` when available.
#  - SLOW: pdp_up was 26 s of blind sleeps, and the poll cycle re-fired
#    pdp_up on every miss, interrupting the carrier-side activation that
#    was about to finish (3.5-5 min dials).  Now response-driven (~8 s)
#    with 5 s polls; a re-dial happens only after a full 100 s window.
#  - BUG: configure_if bounced komari on every failed verify with the
#    same address; now only when the address actually changes.
#  - Escalation ladder: watch fails 3x -> redial; 3 consecutive failed
#    bring-ups -> full radio reset (CFUN=0 -> SFUN=2 -> SFUN=4).
# v3 (2026-12-14): AT channel had two unlocked writers (this script and
#    cp3status rpcd) sharing atd.cmd/atd.log. All AT now goes through
#    at-lib.sh: mkdir lock + fresh-window reply pairing. pdp_up and
#    radio_reset hold the lock across their whole sequence so a RAT-lock
#    SFUN cycle cannot land mid-dial; cp3status queries then report
#    unknown instead of stale. at() also returns on final result
#    (OK/ERROR/CONNECT) instead of always sleeping the full wait.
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
if [ -f "${AT_LIB:-/root/at-lib.sh}" ]; then
	. "${AT_LIB:-/root/at-lib.sh}"
else
	# Partial deploy (script synced without at-lib.sh): keep dialling the
	# old unlocked way rather than not at all, but say so in the log.
	log "WARNING at-lib.sh missing, AT channel unlocked"
	at_lock_acquire() { return 0; }
	at_lock_release() { return 0; }
	at_txn() {
		before=$(wc -l <$ATD_LOG 2>/dev/null || echo 0)
		printf '%s\n' "$1" >$ATD_CMD
		sleep "$2"
		tail -n +$((before + 1)) $ATD_LOG 2>/dev/null | tr -d '\r'
	}
fi
# no busybox `timeout` applet on this image, so the probe timeout is shell
# job control: kill the probe after 15 s no matter what state the bearer
# is in (a hung connect must never wedge the supervise loop).
tcp_probe() {                       # tcp_probe <src-addr> -> 0 on reply
	rm -f /tmp/.tcpcli.out
	/root/tcpcli2 "$1" 223.5.5.5 443 >/tmp/.tcpcli.out 2>&1 &
	p=$!
	( sleep 15; kill -9 $p 2>/dev/null ) &
	w=$!
	wait $p 2>/dev/null
	kill -9 $w 2>/dev/null
	grep -q reply /tmp/.tcpcli.out
}
at() {                                # at <cmd> <wait-s> -> fresh lines only
	# Lock wait 60 s: longest foreign hold is cp3status get (~9 s) or a
	# set_mode SFUN sequence (~16 s). On lock timeout at_txn writes
	# nothing and returns empty; callers' retry loops treat it as no reply.
	at_txn "$1" "$2" 60
}
start_atd() {
	if ps 2>/dev/null | grep -v grep | grep -q "atd2 $DEV"; then
		return 0
	fi
	# gomodem (S95modem5g) creates the AT node; at boot we may start before
	# it appears, so wait for it instead of failing straight into a respawn.
	w=0
	while [ ! -e "$DEV" ] && [ $w -lt 60 ]; do w=$((w + 1)); sleep 2; done
	[ -e "$DEV" ] || { log "no $DEV after 120s"; return 1; }
	# Truncating atd.log under a cp3status query would corrupt its fresh
	# window; take the AT lock first. If it stays busy, restart atd2
	# anyway - a dead atd2 is worse than one garbled signal reading.
	at_lock_acquire 15 || log "AT lock busy, restarting atd2 anyway"
	for p in $(ps 2>/dev/null | grep atd2 | grep -v grep | awk '{print $1}'); do kill -9 "$p" 2>/dev/null; done
	sleep 1; : >$ATD_LOG
	setsid $ATD $DEV $ATD_LOG sfun </dev/null >/root/atd2.err 2>&1 &
	sleep 2
	if ! ps 2>/dev/null | grep -v grep | grep -q "atd2 $DEV"; then
		log "atd2 failed"; at_lock_release; return 1
	fi
	log "atd2 up (sfun mode)"
	at_lock_release
	return 0
}
wait_radio() {                        # LTE + NR: PDP before NR attach loses data
	i=0
	while [ $i -lt 40 ]; do
		r=$(at "AT+SPACTCARD=$CARD;+CEREG?;+C5GREG?" 3)
		if echo "$r" | grep -qE '^\+CEREG: [0-9],(1|5)' && echo "$r" | grep -qE '^\+C5GREG: [0-9],(1|5)'; then
			log "radio up (LTE+NR registered)"; return 0
		fi
		if echo "$r" | grep -qE '^\+CEREG: [0-9],(1|5)'; then
			log "radio up (any RAT)"; return 0
		fi
		i=$((i + 1)); sleep 2
	done
	log "radio never registered"; return 1
}
radio_reset() {
	# Hold the lock across the whole SFUN sequence: a cp3status query or
	# RAT-lock landing between CFUN=0 and SFUN=4 would talk to a radio
	# that is mid-reset and could leave it off.
	at_lock_acquire 60 || { log "radio reset skipped: AT lock busy"; return 1; }
	log "radio reset (CFUN=0 -> SFUN=2 -> SFUN=4)"
	at "AT+SPACTCARD=$CARD;+CFUN=0" 5 >/dev/null
	sleep 3
	at "AT+SPACTCARD=$CARD;+SFUN=2" 5 >/dev/null
	sleep 5
	at "AT+SPACTCARD=$CARD;+SFUN=4" 4 >/dev/null
	sleep 3
	at_lock_release
}
pdp_addr() {                          # own response only - never stale
	# Dual-stack bearer returns two lines; first is IPv4, second IPv6.
	line=$(at "AT+SPACTCARD=$CARD;+CGCONTRDP=1" 2 | grep -a '^+CGCONTRDP:' | head -1)
	[ -n "$line" ] || return 0
	# Publish carrier DNS for the cp3cell proto handler to report to netifd.
	echo "$line" | cut -d: -f2 | cut -d, -f6,7 | tr ',' '\n' | grep -E '^[0-9.]+$' > /tmp/cp3-dns
	echo "$line" | cut -d: -f2 | cut -d, -f4 | cut -d. -f1-4
}
configure_if() {
	addr=$1
	ip link set $IF mtu 1400 2>/dev/null   # 5G bearer path: 1500 breaks TLS/WS
	ip link set $IF up 2>/dev/null
	ip addr flush dev $IF 2>/dev/null
	ip addr add "$addr/8" dev $IF 2>/dev/null
	ethtool -K $IF tx off rx off 2>/dev/null
	ip rule show | grep -q "from $addr" || ip rule add from "$addr" lookup 100 2>/dev/null
	ip route replace default dev $IF table 100 2>/dev/null
	# 5G is the WAN: drop the metric-0 default udhcpc installs on wlan0 and
	# make 5G the preferred default (wifi-up keeps a metric-20 fallback).
	for gw in $(ip route show default dev wlan0 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1)}' | sort -u); do
		ip route del default via "$gw" dev wlan0 2>/dev/null
	done
	ip route replace default dev $IF metric 5 2>/dev/null
	# The komari-agent keeps its long-lived control connection on the old
	# path; bounce it so it re-connects through the fresh default route.
	/etc/init.d/komari restart >/dev/null 2>&1 &
	# NOTE: do not renew/ifup wan here - netifd teardown flushes the
	# bearer address and route, forcing a re-dial loop. netifd's view
	# refreshes on next setup; kernel state above is authoritative.
}
pdp_up() {
	# Hold the lock across the whole dial (up to ~75 s): a set_mode SFUN
	# cycle landing between CGACT and CGDATA would kill the PDP being
	# built. cp3status get reports unknown meanwhile, which is honest -
	# the bearer is down anyway. Lock wait covers a set_mode in flight.
	at_lock_acquire 60 || { log "pdp_up skipped: AT lock busy"; return 1; }
	pdp_up_locked; rc=$?
	at_lock_release
	return $rc
}
pdp_up_locked() {
	apn=$(uci -q get network.wan.apn); [ -n "$apn" ] || apn=$APN
	pdptype=$(uci -q get network.wan.pdptype); [ -n "$pdptype" ] || pdptype=IPV4V6
	r=$(at "AT+SPACTCARD=$CARD;+CGDCONT=1,\"$pdptype\",\"$apn\"" 2)
	echo "$r" | grep -q ERROR && log "CGDCONT rejected"
	# mu300 measured: CGACT needs up to 20 s, CGDATA answers CONNECT
	# 10-20 s later. Blind short waits leave replies unread and the
	# first PDP with no data plane.
	at "AT+SPACTCARD=$CARD;+CGACT=1,1" 20 >/dev/null
	i=0
	while [ $i -lt 4 ]; do
		[ -n "$(pdp_addr)" ] && break
		i=$((i + 1)); sleep 2
	done
	if [ -z "$(pdp_addr)" ]; then
		log "no address, reassert CGACT"
		at "AT+SPACTCARD=$CARD;+CGACT=1,1" 8 >/dev/null
	fi
	r=$(at "AT+SPACTCARD=$CARD;+CGDATA=\"M-ETHER\",1" 45)
	if echo "$r" | grep -qE '(^|[^A-Z])CONNECT([^A-Z]|$)'; then
		log "CGDATA CONNECT"; return 0
	fi
	log "CGDATA no CONNECT in 45 s"
}
verify() {
	addr=$1
	rx0=$(cat /sys/class/net/$IF/statistics/rx_packets 2>/dev/null || echo 0)
	if tcp_probe "$addr"; then
		rx1=$(cat /sys/class/net/$IF/statistics/rx_packets)
		log "data plane ok (rx $rx0 -> $rx1)"; return 0
	fi
	return 1
}
one_up() {
	log "=== 5G data plane bring-up (v2) ==="
	if [ "$(grep -c '^sipa_dele' /proc/modules 2>/dev/null)" = "0" ]; then
		insmod $KMOD_DIR/$KMOD 2>>$LOG && log "loaded $KMOD"
	fi
	start_atd || return 1
	wait_radio || {
		radio_reset
		wait_radio || { log "radio dead even after reset"; return 1; }
	}
	pdp_up
	i=0
	while [ $i -lt 20 ]; do          # ~100 s: let the carrier finish
		addr=$(pdp_addr)
		if [ -n "$addr" ]; then
			cur=$(ip -4 addr show $IF 2>/dev/null | grep -oE 'inet [0-9.]+' | awk '{print $2}' | head -1)
			[ "$addr" = "$cur" ] || configure_if "$addr"
			verify "$addr" && { v6_up; log "=== up ($addr) ==="; return 0; }
		fi
		i=$((i + 1)); sleep 5
	done
	log "no data plane in 30 s, re-dial once"
	at "AT+SPACTCARD=$CARD;+CGACT=0,1" 3 >/dev/null; sleep 2
	pdp_up
	i=0
	while [ $i -lt 12 ]; do          # ~60 s more
		addr=$(pdp_addr)
		if [ -n "$addr" ]; then
			cur=$(ip -4 addr show $IF 2>/dev/null | grep -oE 'inet [0-9.]+' | awk '{print $2}' | head -1)
			[ "$addr" = "$cur" ] || configure_if "$addr"
			verify "$addr" && { v6_up; log "=== up ($addr) ==="; return 0; }
		fi
		i=$((i + 1)); sleep 5
	done
	log "still no data plane"; return 1
}
supervise() {
	bringups=0
	while true; do
		if one_up; then
			bringups=0
			n=0
			while true; do
				sleep 30
				# No RTNL polling: ip/iw dumps queue in D state behind a
				# wedged rtnl holder and amplify the wedge (2026-12-13).
				# Probe the known bearer address; v6 presence via procfs.
				live=$addr
				if [ -n "$live" ] && tcp_probe "$live"; then
					grep -q '2408' /proc/net/if_inet6 2>/dev/null || v6_up; n=0; continue
				fi
				n=$((n + 1)); log "watch: no traffic ($n)"
				[ $n -ge 3 ] && { log "watch: re-dialling"; break; }
			done
		else
			bringups=$((bringups + 1))
			log "bring-up failed ($bringups)"
			if [ $bringups -ge 3 ]; then
				radio_reset
				bringups=0
			fi
		fi
	done
}
v6_up() { # WAN IPv6 on the IPV4V6 bearer: IID link-local, RA prefix, then
	# move the carrier /64 onto wlan0 so AP clients SLAAC global addresses.
	r=$(at "AT+SPACTCARD=$CARD;+CGPADDR=1" 3)
	line=$(echo "$r" | grep '^+CGPADDR:' | tail -1)
	v6d=$(echo "$line" | cut -d, -f3)
	b13=$(echo "$v6d" | cut -d. -f13); b14=$(echo "$v6d" | cut -d. -f14)
	b15=$(echo "$v6d" | cut -d. -f15); b16=$(echo "$v6d" | cut -d. -f16)
	[ -n "$b13" ] || { log "v6: no IID in CGPADDR"; return 1; }
	iid=$(printf '%x:%x' $((b13 * 256 + b14)) $((b15 * 256 + b16)))
	[ "$iid" != "0:0" ] || { log "v6: IID is zero (IPv4 only)"; return 1; }
	c=/proc/sys/net/ipv6/conf/$IF
	echo 1 > $c/disable_ipv6
	echo 2 > $c/accept_ra
	echo 0 > $c/accept_ra_defrtr
	echo 1 > $c/accept_ra_pinfo
	echo 1 > $c/addr_gen_mode
	echo 0 > $c/disable_ipv6
	ip -6 addr add "fe80::$iid/64" dev $IF 2>/dev/null
	i=0; g=""
	while [ $i -lt 25 ]; do
		g=$(ip -6 -o addr show dev $IF scope global 2>/dev/null | awk '{print $4; exit}')
		[ -n "$g" ] && break
		i=$((i + 1)); sleep 1
	done
	ip -6 route replace default dev $IF metric 100 2>/dev/null
	[ -n "$g" ] || { log "v6: no RA prefix in 25s (IID $iid)"; return 1; }
	# Prefix64 from the full hex address in /proc/net/if_inet6 (scope 00).
	hex=$(awk -v i="$IF" '$6 == i && $4 == "00" {print $1; exit}' /proc/net/if_inet6)
	pfx=$(echo "$hex" | cut -c1-16 | sed 's/\(....\)\(....\)\(....\)\(....\)/\1:\2:\3:\4::/')
	old=$(cat /root/v6-prefix 2>/dev/null)
	echo "$pfx" > /root/v6-prefix
	log "v6 up ($g) prefix $pfx"
	if [ "$(uci -q get network.wan.proto)" = "cp3cell" ]; then log "v6: netifd wan_6 owns prefix, no move"; return 0; fi
	if [ -d /sys/class/net/wlan0 ]; then
		[ -n "$old" ] && [ "$old" != "$pfx" ] && \
			ip -6 addr del "${old}1/64" dev wlan0 2>/dev/null
		ip -6 addr add "${pfx}1/64" dev wlan0 2>/dev/null
		echo 0 > $c/accept_ra_pinfo
		ip -6 addr flush dev $IF scope global 2>/dev/null
		ip -6 route replace default dev $IF metric 100 2>/dev/null
		if [ "$old" != "$pfx" ]; then
			# New prefix: restart RA so clients renumber promptly.
			kill $(cat /tmp/cpe-dhcp.pid 2>/dev/null) 2>/dev/null
			sleep 2; sh /root/cpe-lan.sh >/dev/null 2>&1
			log "v6 prefix moved to wlan0, RA restarted"
		fi
	fi
	return 0
}
supervise