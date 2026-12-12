#!/bin/sh
# AP bring-up v2 (safe, evidence-captured, CPE-complete).
# Adds: kills the dmesg watcher on exit, runs cpe-lan when AP is up.
LOG=/root/ap-test.log
WATCH=/root/ap-watch.log
M=/lib/modules/$(uname -r)
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
setasserts(){ dmesg | grep -c 'Assert in cmd_tx' 2>/dev/null; }
cleanup(){ [ -n "$WATCHPID" ] && kill "$WATCHPID" 2>/dev/null; }
trap cleanup EXIT INT TERM

log "=== ap-test2 start (asserts=$(setasserts)) ==="
: > $WATCH
setsid sh -c 'while :; do dmesg | tail -400 > /root/.apwatch.tmp 2>/dev/null; mv /root/.apwatch.tmp /root/ap-watch.log; sleep 3; done' \
	>/dev/null 2>&1 &
WATCHPID=$!
log "watcher pid $WATCHPID"
for m in wcn_bsp sprd_wlan_combo; do
	lsmod | grep -q "^$m" && { log "$m already loaded"; continue; }
	insmod "$M/$m.ko" 2>>$LOG; log "insmod $m rc=$?"
done
i=0; while [ ! -d /sys/class/net/wlan0 ] && [ $i -lt 20 ]; do i=$((i+1)); sleep 1; done
[ -d /sys/class/net/wlan0 ] || { log "ABORT no wlan0"; exit 1; }
log "wlan0 present asserts=$(setasserts)"
ip link set wlan0 down 2>>$LOG
iw dev wlan0 set type __ap 2>>$LOG; log "settype rc=$?"
ip link set wlan0 address 40:45:da:1a:2b:3c 2>>$LOG
ip link set wlan0 up 2>>$LOG; log "up rc=$? asserts=$(setasserts)"
iw dev wlan0 info 2>&1 | grep -E 'type|ssid' >>$LOG
: > /root/ap.out
hostapd -B -P /var/run/hostapd-wlan0.pid -f /root/ap.out /root/hap.conf 2>>$LOG
log "hostapd -B rc=$?"
sleep 6
log "after hostapd: asserts=$(setasserts) ap.out=$(wc -c </root/ap.out 2>/dev/null) bytes"
iw dev wlan0 info 2>&1 | grep -E 'type|ssid' >>$LOG
if grep -q AP-ENABLED /root/ap.out 2>/dev/null; then
	log "RESULT AP-ENABLED"
	sh /root/cpe-lan.sh >/dev/null 2>&1
	log "cpe-lan applied (dhcp+fw4)"
else
	log "RESULT NOT-ENABLED: $(tail -2 /root/ap.out 2>/dev/null | tr '\n' '|')"
fi
log "=== ap-test2 done ==="
