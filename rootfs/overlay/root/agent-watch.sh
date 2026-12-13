#!/bin/sh
# agent-watch v2 (audit): probe must not churn during dial-up/outage.
# Only act when WAN has an address; require 3 fails; backoff between restarts.
LOG=/root/agent-watch.log; SERVER=t.220331.xyz; PORT=443
FAILS=0; TRIG=3; BACKOFF=60
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
wan_up(){ ip addr show sipa_eth0 2>/dev/null | grep -q 'inet '; }
log "=== agent-watch v2 start ==="
while :; do
	sleep $BACKOFF
	wan_up || { FAILS=0; continue; }
	if [ "$(ps | grep -c '[k]omari-agent')" = "0" ]; then
		log "agent gone -> restart"; /etc/init.d/komari restart >/dev/null 2>&1; FAILS=0; continue
	fi
	if nc -w 8 "$SERVER" "$PORT" </dev/null >/dev/null 2>&1; then FAILS=0; BACKOFF=60; continue; fi
	FAILS=$((FAILS+1)); log "unreachable (${FAILS}/${TRIG})"
	if [ "$FAILS" -ge "$TRIG" ]; then
		log "restarting komari (backoff ${BACKOFF}s)"
		/etc/init.d/komari restart >/dev/null 2>&1; FAILS=0
		BACKOFF=$((BACKOFF*2)); [ $BACKOFF -gt 960 ] && BACKOFF=960
	fi
done
