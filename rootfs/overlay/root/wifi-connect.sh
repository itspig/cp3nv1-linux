#!/bin/sh
# Connect wlan0 to the network named in /etc/wpa_supplicant/wpa_supplicant.conf,
# then take a DHCP lease.  The credentials live in that file only: this script
# is version-controlled, the config is not.
#
# Run after the WCN modules are loaded: sprd_wlan_combo creates wlan0, but the
# chip only becomes usable once the assert-recovery patch is in place --
# without it every scan fails with "can not get msg: hif->exit" because nothing
# in userspace answers the driver's assert event.
LOG=/root/wifi.log
IF=wlan0
CTRL=/var/run/wpa_supplicant

log() { echo "[$(date +%H:%M:%S)] $*" >>$LOG; }

stop_all() {
	for p in $(ps 2>/dev/null | grep -E 'wpa_supplicant|udhcpc' | grep -v grep | awk '{print $1}'); do
		kill "$p" 2>/dev/null
	done
	sleep 1
}

main() {
	log "=== wifi bring-up ==="
	mkdir -p "$CTRL"
	ip link set $IF down 2>/dev/null
	ip link set $IF up 2>/dev/null
	sleep 2

	stop_all
	log "starting wpa_supplicant"
	setsid wpa_supplicant -B -i $IF -c /etc/wpa_supplicant/wpa_supplicant.conf \
		-D nl80211 -f /root/wpa.log </dev/null >/dev/null 2>&1
	sleep 5
	if ! wpa_cli -i $IF status >/dev/null 2>&1; then
		log "wpa_supplicant did not start"
		tail -5 /root/wpa.log >>$LOG 2>/dev/null
		return 1
	fi

	log "scanning"
	wpa_cli -i $IF scan >/dev/null 2>&1
	sleep 8
	wpa_cli -i $IF scan_results 2>/dev/null | head -12 >>$LOG

	i=0
	while [ $i -lt 20 ]; do
		st=$(wpa_cli -i $IF status 2>/dev/null)
		case "$st" in
			*wpa_state=COMPLETED*)
				log "associated: $(echo "$st" | tr '\n' ' ')"
				break
				;;
		esac
		i=$((i + 1))
		sleep 3
	done
	[ $i -ge 20 ] && { log "did not associate"; return 1; }

	# DHCP: try udhcpc if the image ships one, otherwise fall back to a static
	# address inside the AP's /24 (recorded from the lease the phone's other
	# links use is not possible, so this stays a last resort).
	if command -v udhcpc >/dev/null 2>&1; then
		log "requesting lease"
		udhcpc -i $IF -n -q -t 6 -T 3 -R -s /usr/share/udhcpc/default.script >>$LOG 2>&1
	fi
	ip -4 addr show $IF >>$LOG 2>&1
	log "=== done ==="
}

main "$@"
