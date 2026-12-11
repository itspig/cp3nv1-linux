#!/bin/sh
# Turn wlan0 into an access point: 5 GHz where the firmware allows it, 2.4 GHz
# otherwise, WPA2-PSK, bridged with the USB gadget so both are one network.
#
# This is the OTHER direction of the SC2355's one-way mode switch: hostapd takes
# the driver's station interface and makes it an AP, and nothing turns it back
# (iw dev wlan0 set type managed is refused with Invalid argument).  Run
# wifi-connect.sh at most once per boot, then choose: STA or AP.
#
# What the firmware dictates (mu300, same driver and chip, measured):
#   * one AP interface only - {managed, AP} <= 1 - so 2.4 and 5 GHz cannot be
#     served at the same time
#   * 5 GHz AP only on 36-48 and 149-165 (the firmware's own ACS list)
#   * the firmware takes the AP channel from the DS Parameter Set element of the
#     beacon.  Upstream hostapd adds it on 2.4 GHz only, which is why 5 GHz
#     START_AP used to fail with NOT_SUPPORT.  Our vendor tree already inserts
#     it (sprd_add_ds_params, bug 2722816/2652217), so this is handled.
#   * WPA2-PSK only.  SAE is refused: the SME lives in the firmware and there is
#     no authenticate command, so WPA3 clients cannot join.
LOG=${AP_LOG:-/root/ap.log}
IF=wlan0
BR=br-ap
AP_ADDR=192.168.43.1
AP_NET=192.168.43.0/24
CONF=/root/hostapd.conf
DHCP_RANGE='192.168.43.10,192.168.43.200,255.255.255.0,12h'

log() { echo "[$(date +%H:%M:%S)] $*" >>$LOG; }

stop_all() {
	for p in $(ps 2>/dev/null | grep -E 'hostapd|wpa_supplicant|dnsmasq .*br-ap' | grep -v grep | awk '{print $1}'); do
		kill "$p" 2>/dev/null
	done
	sleep 1
}

write_conf() {  # write_conf CHANNEL HW_MODE
	cat >$CONF <<-EOF
	driver=nl80211
	interface=$IF
	bridge=$BR
	ssid=${AP_SSID:-CP3NV1}
	hw_mode=$2
	channel=$1
	country_code=CN
	ieee80211d=1
	wpa=2
	wpa_key_mgmt=WPA-PSK
	wpa_pairwise=CCMP
	rsn_pairwise=CCMP
	wpa_passphrase=${AP_PSK:?AP_PSK must be set}
	auth_algs=1
	ignore_broadcast_ssid=0
	max_num_sta=8
	EOF
	chmod 600 $CONF
}

bridge_up() {
	if ! ip link show $BR >/dev/null 2>&1; then
		ip link add name $BR type bridge || return 1
	fi
	ip addr flush dev $BR 2>/dev/null
	ip addr add $AP_ADDR/24 dev $BR
	ip link set $BR up
	# the USB gadget joins the same bridge, so a laptop on usb0 is on the AP's
	# network instead of behind a second NAT
	for g in usb0; do
		ip link show $g >/dev/null 2>&1 || continue
		ip addr flush dev $g 2>/dev/null
		ip link set $g master $BR 2>/dev/null
	done
	return 0
}

nat_up() {
	# clients reach the internet through whatever the default route is now
	# (sipa_eth0 for 5G, or an upstream station link)
	WAN=${WAN:-sipa_eth0}
	iptables -t nat -C POSTROUTING -o $WAN -j MASQUERADE 2>/dev/null ||
		iptables -t nat -A POSTROUTING -o $WAN -j MASQUERADE
	iptables -C FORWARD -i $BR -o $WAN -j ACCEPT 2>/dev/null ||
		iptables -A FORWARD -i $BR -o $WAN -j ACCEPT
	iptables -C FORWARD -i $WAN -o $BR -j ACCEPT 2>/dev/null ||
		iptables -A FORWARD -i $WAN -o $BR -j ACCEPT
	sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1
}

lan_up() {
	printf 'interface=%s\nbind-dynamic\ndhcp-range=%s\ndhcp-option=3,%s\ndhcp-option=6,%s\n' \
		"$BR" "$DHCP_RANGE" "$AP_ADDR" "$AP_ADDR" >/tmp/dnsmasq-ap.conf
	rm -f /tmp/dnsmasq-ap.pid
	dnsmasq --conf-file=/tmp/dnsmasq-ap.conf --pid-file=/tmp/dnsmasq-ap.pid || return 1
	return 0
}

try_start() {  # try_start CHANNEL HW_MODE
	write_conf "$1" "$2"
	: >/tmp/hostapd.out
	setsid hostapd -B -P /tmp/hostapd.pid -f /tmp/hostapd.out $CONF </dev/null >/dev/null 2>&1
	sleep 6
	if grep -q 'AP-ENABLED' /tmp/hostapd.out 2>/dev/null; then
		log "AP-ENABLED on $2 channel $1"
		return 0
	fi
	log "channel $1 ($2) refused: $(grep -iE 'not support|failed|error' /tmp/hostapd.out | head -2 | tr '\n' ' ')"
	for p in $(ps 2>/dev/null | grep hostapd | grep -v grep | awk '{print $1}'); do
		kill "$p" 2>/dev/null
	done
	sleep 2
	return 1
}

main() {
	log "=== AP bring-up ==="
	# Ordered by what the caller can act on, cheapest first: a missing tool or
	# passphrase is fixable right now, whereas a missing wlan0 may only mean the
	# modules are not loaded yet.  Reporting the wrong one wastes a reboot.
	for tool in hostapd dnsmasq iptables; do
		command -v $tool >/dev/null 2>&1 || { log "$tool is not installed"; return 1; }
	done
	[ -n "$AP_PSK" ] || { log "AP_PSK is not set"; return 1; }
	[ -e /sys/class/net/$IF ] || { log "no $IF: load wcn_bsp and sprd_wlan_combo first"; return 1; }

	stop_all
	bridge_up || { log "bridge setup failed"; return 1; }

	# 5 GHz first: 36 is in the firmware's own list and needs no DFS wait.
	# try_start clears /tmp/hostapd.out itself, so a stale AP-ENABLED from an
	# earlier attempt cannot pass for this one - hence the started flag.
	started=0
	for ch in 36 40 44 48 149 153 157 161 165; do
		try_start "$ch" a && { started=1; break; }
	done
	if [ $started -eq 0 ]; then
		log "no 5 GHz channel accepted, falling back to 2.4 GHz"
		for ch in 1 6 11; do
			try_start "$ch" g && { started=1; break; }
		done
	fi
	[ $started -eq 1 ] || { log "AP did not start"; return 1; }

	lan_up || log "dnsmasq failed"
	nat_up || log "NAT failed"
	ip -4 addr show $BR >>$LOG 2>&1
	log "=== done: ssid=${AP_SSID:-CP3NV1} on $AP_ADDR ==="
}

main "$@"
