#!/bin/sh
# CP3NV1 CPE: keep the komari agent actually connected.
#
# Measured 2026-12-12 (twice): the agent process stays alive but its
# WebSocket dies - typically when the WLAN firmware restarts and the
# system freezes for a few seconds - and it never recovers on its own
# ("the agent keeps sending on a dead link").  The only cure is restarting
# the process, so do that from the outside: a TCP connect to the server
# every 60 s, N failures in a row -> /etc/init.d/komari restart.
LOG=/root/agent-watch.log
SERVER=t.220331.xyz
PORT=443
FAILS=0
TRIG=2
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
log "=== agent-watch start (${SERVER}:${PORT}, ${TRIG} strikes) ==="
while :; do
	sleep 60
	if [ "$(ps | grep -c '[k]omari-agent')" = "0" ]; then
		log "agent process gone -> restart"
		/etc/init.d/komari restart >/dev/null 2>&1
		FAILS=0
		continue
	fi
	# Can the agent reach its server at all?  A wedged socket shows up as
	# "process alive, no connection", so probe the endpoint ourselves.
	if nc -w 8 "$SERVER" "$PORT" </dev/null >/dev/null 2>&1; then
		[ "$FAILS" -gt 0 ] && log "server reachable again (was ${FAILS} down)"
		FAILS=0
		continue
	fi
	FAILS=$((FAILS + 1))
	log "cannot reach ${SERVER}:${PORT} (${FAILS}/${TRIG})"
	[ "$FAILS" -ge "$TRIG" ] && {
		log "restarting komari-agent after ${FAILS} failed probes"
		/etc/init.d/komari restart >/dev/null 2>&1
		FAILS=0
	}
done
