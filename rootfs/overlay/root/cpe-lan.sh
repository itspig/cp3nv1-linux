#!/bin/sh
# CP3NV1 CPE: give wlan0 (the hostapd AP) a LAN role - address, DHCP, NAT.
# Idempotent; safe to run at boot and by hand.
#
# v4: netifd refuses unconfigured wlan* devices (NO_DEVICE), so skip uci
# networking entirely:
#   - address: raw ip commands on wlan0
#   - DHCP: a dedicated dnsmasq instance with --port=0 (DNS off - the
#     system dnsmasq owns :53; DHCP :67 is per-interface so wlan0 is free)
#   - firewall: fw4 zone "device" lists point at the raw netdevs, which
#     fw4 turns into iifname/oifname rules without asking netifd
LOG=/root/cpe.log
LAN=192.168.4.1/24
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }

# The AP interface may not exist yet when this runs at boot (the module
# loads from ap-test); wait for it briefly.
i=0
while [ ! -d /sys/class/net/wlan0 ] && [ $i -lt 30 ]; do i=$((i+1)); sleep 2; done
[ -d /sys/class/net/wlan0 ] || { log "no wlan0, nothing to do"; exit 0; }

# --- address ------------------------------------------------------------
ip -4 addr show wlan0 | grep -q "inet $LAN" || { ip addr add $LAN dev wlan0 2>/dev/null && log "wlan0: $LAN"; }
ip link set wlan0 up 2>/dev/null

# --- DHCP (dedicated instance, DNS off) ---------------------------------
if ! ps | grep -q '[c]pe-dhcp'; then
	dnsmasq --pid-file=/tmp/cpe-dhcp.pid \
		--conf-file=/dev/null --port=0 \
		--no-hosts \
		--interface=wlan0 --bind-dynamic \
		--dhcp-range=192.168.4.10,192.168.4.150,255.255.255.0,12h \
		--dhcp-option=3,192.168.4.1 \
		--dhcp-option=6,192.168.4.1,223.5.5.5 \
		--dhcp-authoritative 2>>$LOG
	log "cpe dnsmasq up (--port=0, range 192.168.4.10-150)"
fi

# --- firewall: fw4 zones by device --------------------------------------
zlan=0; while uci -q get firewall.@zone[$zlan].name >/dev/null; do
	[ "$(uci -q get firewall.@zone[$zlan].name)" = "lan" ] && break; zlan=$((zlan+1)); done
zwan=0; while uci -q get firewall.@zone[$zwan].name >/dev/null; do
	[ "$(uci -q get firewall.@zone[$zwan].name)" = "wan" ] && break; zwan=$((zwan+1)); done
uci -q get firewall.@zone[$zlan].device 2>/dev/null | grep -q wlan0 || {
	uci add_list firewall.@zone[$zlan].device='wlan0'; log "lan zone: device wlan0"; }
uci -q get firewall.@zone[$zwan].device 2>/dev/null | grep -q sipa_eth0 || {
	uci add_list firewall.@zone[$zwan].device='sipa_eth0'; log "wan zone: device sipa_eth0"; }
uci commit firewall

/etc/init.d/firewall reload >/dev/null 2>&1
log "cpe-lan done (fw4 zones by device reloaded)"
