#!/bin/sh
# Bring the 5G data plane up on CP3NV1 (Coolpad Daguan 3, UMS9620).
# atd2 owns /dev/wwan0at0 exclusively; every AT goes through /root/atd.cmd.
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
at() {                                # at <cmd> <wait-s>
	before=$(wc -l <$ATD_LOG 2>/dev/null || echo 0)
	printf '%s\n' "$1" >$ATD_CMD
	sleep "$2"
	tail -n +$((before + 1)) $ATD_LOG 2>/dev/null | tr -d '\r'
}
start_atd() {
	if ps 2>/dev/null | grep -v grep | grep -q "atd2 $DEV"; then
		log "atd2 already running"; return 0
	fi
	# gomodem (S95modem5g) creates the AT node; at boot we may start before
	# it appears, so wait for it instead of failing straight into a respawn.
	w=0
	while [ ! -e "$DEV" ] && [ $w -lt 60 ]; do w=$((w + 1)); sleep 2; done
	[ -e "$DEV" ] || { log "no $DEV after 120s"; return 1; }
	for p in $(ps 2>/dev/null | grep atd2 | grep -v grep | awk '{print $1}'); do kill -9 "$p" 2>/dev/null; done
	sleep 1; : >$ATD_LOG
	setsid $ATD $DEV $ATD_LOG sfun </dev/null >/root/atd2.err 2>&1 &
	sleep 2
	ps 2>/dev/null | grep -v grep | grep -q "atd2 $DEV" || { log "atd2 failed"; return 1; }
	log "atd2 up (sfun mode)"
	return 0
}
# atd2 runs the whole radio sequence (CFUN=0 -> SFUN=2 -> bands -> SFUN=4 ->
# poll +CEREG).  It never prints a literal "sequence complete"; registration
# shows up as +CEREG: 2,1 ("+CEREG: 1,<tac>,<ci>,<act>") or +CFUN: 1 with a
# registered <stat>.  Wait for one of those instead of the old phantom string.
wait_radio() {
	i=0
	while [ $i -lt 90 ]; do
		if grep -qE '^\+CEREG: 2,1' $ATD_LOG 2>/dev/null || \
		   grep -qE '^\+CEREG: 1,"' $ATD_LOG 2>/dev/null; then
			log "radio up (registered)"; return 0
		fi
		i=$((i + 1)); sleep 5
	done
	log "radio never registered"; return 1
}
pdp_addr() {
	at "AT+SPACTCARD=$CARD;+CGCONTRDP=1" 6 >/dev/null
	grep -a CGCONTRDP: $ATD_LOG | tail -1 | cut -d: -f2 | cut -d, -f4 | cut -d. -f1-4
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
	# 5G is the WAN: make it the preferred default and drop the metric-0
	# default that udhcpc installs on wlan0 (wifi-up puts a metric-20 one
	# back as a fallback).  Keeps the CPE on 5G even though wlan0 (STA) may
	# still be up during the transition; once wlan0 is an AP there is no
	# competing default at all.
	for gw in $(ip route show default dev wlan0 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1)}' | sort -u); do
		ip route del default via "$gw" dev wlan0 2>/dev/null
	done
	ip route replace default dev $IF metric 5 2>/dev/null
	# The komari-agent keeps its long-lived control connection on the old
	# path (it was hung on a dead route for the whole test session until a
	# manual restart - user hint 2026-12-12).  Bounce it so it re-connects
	# through the fresh default route; procd brings it right back.
	/etc/init.d/komari restart >/dev/null 2>&1 &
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
		log "data plane ok (rx $rx0 -> $rx1)"; return 0; }
	return 1
}
one_up() {
	log "=== 5G data plane bring-up ==="
	if [ "$(grep -c '^sipa_dele' /proc/modules 2>/dev/null)" = "0" ]; then
		insmod $KMOD_DIR/$KMOD 2>>$LOG && log "loaded $KMOD"
	fi
	start_atd || return 1
	wait_radio || return 1
	pdp_up || true
	# CGACT needs 30-60 s on the carrier side.  Polling for the address used
	# to re-fire pdp_up on every miss and kept interrupting the activation
	# in progress - that turned a ~1 min activation into a 3.5-5 min loop
	# (data.log 09:41:57->09:45:25, 10:01:06->10:05+ observed 2026-12-12).
	# Now: wait and poll; only re-dial after 6 misses (~1 min).
	i=0; miss=0
	while [ $i -lt 25 ]; do
		addr=$(pdp_addr)
		if [ -z "$addr" ]; then
			miss=$((miss + 1))
			if [ $miss -ge 6 ]; then pdp_up; miss=0; fi
			i=$((i + 1)); sleep 5
			continue
		fi
		configure_if "$addr"
		verify "$addr" && { log "=== up ($addr) ==="; return 0; }
		i=$((i + 1)); sleep 5
	done
	log "interface up but no traffic yet"; return 1
}

# procd respawns us on ANY exit and we must not recurse, so run one bring-up
# attempt at a time in a flat loop.  Once the plane is up we keep watching it;
# if three 30 s health checks in a row fail (bearer dropped, address changed,
# interface lost its addr) we simply loop back and bring it up again.  That
# is the auto-heal a headless CPE needs.
supervise() {
	while true; do
		one_up
		# one_up returns 0 once the plane is verified up.  Then watch it.
		n=0
		while true; do
			sleep 30
			live=$(ip -4 addr show $IF 2>/dev/null | grep -oE 'inet [0-9.]+' | awk '{print $2}' | head -1)
			if [ -n "$live" ] && /root/tcpcli2 "$live" 223.5.5.5 443 2>&1 | grep -q reply; then
				n=0; continue
			fi
			n=$((n + 1)); log "watch: no traffic ($n)"
			[ $n -ge 3 ] && { log "watch: re-dialling"; break; }
		done
	done
}
supervise
