#!/bin/sh
# Connect wlan0 to the network named in /etc/wpa_supplicant/wpa_supplicant.conf,
# then take a DHCP lease.  The credentials live in that file only: this
# version-controlled script never learns the SSID or the passphrase.
#
# Run after the WCN modules are loaded.  sprd_wlan_combo creates wlan0, but the
# chip only works once the assert-recovery patch is in place -- without it every
# scan fails with "can not get msg: hif->exit" because nothing in userspace
# answers the driver's assert event.
#
# This has to coexist with OpenWrt's own wpad: that daemon owns
# /var/run/wpa_supplicant/global and brings up its own interfaces from
# /etc/config/wireless.  Measured on the device 2026-12-11, `wpa_cli -g global
# interface_add wlan0 nl80211 ...` answers FAIL while wpad holds it, so this
# script runs a private supplicant on wlan0 with its own control socket and
# leaves wpad alone.  Running both on the interface would delete each other's
# keys (mu300 §31n), hence the wpad-on-wlan0 check below.
LOG=${WIFI_LOG:-/root/wifi.log}
IF=wlan0
CTRL=/var/run/wpa_supplicant
CONF=/etc/wpa_supplicant/wpa_supplicant.conf
DRIVER=nl80211

log() { echo "[$(date +%H:%M:%S)] $*" >>$LOG; }

stop_ours() {
	# only the instance this script starts: identified by its control socket,
	# so wpad's global daemon is never a casualty
	if [ -e "$CTRL/$IF" ]; then
		wpa_cli -p $CTRL -i $IF terminate >/dev/null 2>&1
		sleep 1
	fi
	for p in $(ps 2>/dev/null | grep "wpa_supplicant.*-i $IF" | grep -v grep | awk '{print $1}'); do
		kill "$p" 2>/dev/null
	done
	sleep 1
}

wpad_owns_wlan0() {
	# wpad driving wlan0 itself is a conflict, not something to kill even
	# harder: report it and let the caller disable it deliberately
	wpa_cli -g $CTRL/global interface 2>/dev/null | grep -qx "$IF"
}

preflight() {
	[ -e /sys/class/net/$IF ] || { log "no $IF: load wcn_bsp and sprd_wlan_combo first"; return 1; }
	[ -f "$CONF" ] || { log "no $CONF"; return 1; }
	command -v wpa_supplicant >/dev/null 2>&1 || { log "wpa_supplicant is not installed"; return 1; }
	if wpad_owns_wlan0; then
		log "wpad already drives $IF; disable the wireless interface in /etc/config/wireless first"
		return 1
	fi
	return 0
}

wait_state() {  # wait_state SECONDS: leave the last status in $STATUS
	i=0
	STATUS=''
	while [ $i -lt $1 ]; do
		STATUS=$(wpa_cli -p $CTRL -i $IF status 2>/dev/null)
		case "$STATUS" in
			*wpa_state=COMPLETED*) return 0 ;;
			*wpa_state=4WAY_HANDSHAKE*|*wpa_state=DISCONNECTED*|*wpa_state=AUTHENTICATE*|*wpa_state=ASSOCIATING*) ;;
		esac
		i=$((i + 1))
		sleep 1
	done
	return 1
}

main() {
	log "=== wifi bring-up ==="
	preflight || return 1
	mkdir -p "$CTRL"

	stop_ours
	ip link set $IF down 2>/dev/null
	ip link set $IF up 2>/dev/null
	sleep 2

	log "starting a private wpa_supplicant on $IF"
	setsid wpa_supplicant -B -i $IF -c $CONF -D $DRIVER \
		-P $CTRL/$IF.pid -f /root/wpa.log </dev/null >/dev/null 2>&1
	sleep 5
	if ! wpa_cli -p $CTRL -i $IF status >/dev/null 2>&1; then
		log "wpa_supplicant did not start"
		tail -8 /root/wpa.log >>$LOG 2>/dev/null
		return 1
	fi

	# SAE is refused by this firmware (the SME is inside it and there is no
	# authenticate command), so a network offered only as WPA3 cannot be
	# joined.  Say that now instead of timing out forever.
	log "key_mgmt: $(wpa_cli -p $CTRL -i $IF get_capability key_mgmt 2>/dev/null | tr '\n' ' ')"
	case "$(wpa_cli -p $CTRL -i $IF get_capability key_mgmt 2>/dev/null)" in
		*SAE*) ;;
		*) log "note: no SAE in the driver's key_mgmt, WPA3-only networks will fail" ;;
	esac

	log "scanning"
	wpa_cli -p $CTRL -i $IF scan >/dev/null 2>&1
	sleep 8
	wpa_cli -p $CTRL -i $IF scan_results 2>/dev/null | head -12 >>$LOG

	if wait_state 60; then
		log "associated: $(echo "$STATUS" | tr '\n' ' ')"
	else
		log "did not associate, last state: $(echo "$STATUS" | tr '\n' ' ')"
		tail -10 /root/wpa.log >>$LOG 2>/dev/null
		return 1
	fi

	if command -v udhcpc >/dev/null 2>&1; then
		log "requesting lease"
		udhcpc -i $IF -n -q -t 6 -T 3 -R -s /usr/share/udhcpc/default.script >>$LOG 2>&1
	fi
	ip -4 addr show $IF >>$LOG 2>&1
	log "=== done ==="
}

main "$@"
