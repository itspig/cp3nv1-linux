#!/bin/sh
# CP3NV1 CPE LAN side, netifd era: network.cpe (static wlan0) + dhcp.cpe
# (system dnsmasq DHCPv4, odhcpd RA/DHCPv6) + wan_6 prefix assignment.
# This script only keeps forwarding on, the ULA fallback, and fw4 zones.
log() { echo "[$(date '+%H:%M:%S')] $*" >> /root/cpe-lan.log; }
ip link set wlan0 up 2>/dev/null
ip -6 addr show wlan0 2>/dev/null | grep -q 'fd00:4::1' || \
	ip -6 addr add fd00:4::1/64 dev wlan0 2>/dev/null
sysctl -qw net.ipv4.ip_forward=1
sysctl -qw net.ipv6.conf.all.forwarding=1
lan=$(uci show firewall | sed -n "s/^firewall\.\([^.]*\)\.name='lan'/\1/p" | head -1)
wan=$(uci show firewall | sed -n "s/^firewall\.\([^.]*\)\.name='wan'/\1/p" | head -1)
[ -n "$lan" ] && uci set firewall.$lan.device='wlan0'
if [ -n "$wan" ]; then
	uci set firewall.$wan.device='sipa_eth0'
	uci set firewall.$wan.masq='1'
	uci set firewall.$wan.masq6='0'
	uci set firewall.$wan.mtu_fix='1'
fi
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1
log "cpe-lan done lan=$lan wan=$wan"
