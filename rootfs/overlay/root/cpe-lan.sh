#!/bin/sh
# CPE LAN side: wlan0 (AP) 192.168.4.1/24 + DHCP + NAT out via 5G (sipa_eth0).
# Run AFTER ap-keep.sh has the AP beaconing.  Idempotent.  fw4 keeps its own
# structure; we only insert the accept rules it needs and own a private NAT
# table (nft, no iptables on this image).
LOG=/root/cpe.log
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
log "=== cpe-lan start ==="
ip addr show wlan0 | grep -q "inet 192.168.4.1" || {
	ip addr add 192.168.4.1/24 dev wlan0 2>>$LOG && log "wlan0 addr 192.168.4.1/24"
}
# DHCP for AP clients (dedicated dnsmasq instance; port=0 disables DNS so the
# main dnsmasq on usb0 keeps serving the management network)
mkdir -p /var/etc /var/run
cat > /var/etc/dnsmasq.wlan.conf <<'CONF'
interface=wlan0
bind-interfaces
dhcp-range=192.168.4.100,192.168.4.200,255.255.255.0,12h
dhcp-option=3,192.168.4.1
dhcp-option=6,192.168.4.1
port=0
CONF
kill $(cat /var/run/dnsmasq.wlan.pid 2>/dev/null) 2>/dev/null
dnsmasq --conf-file=/var/etc/dnsmasq.wlan.conf -x /var/run/dnsmasq.wlan.pid 2>>$LOG \
	&& log "dnsmasq.wlan up (192.168.4.100-200)" || log "dnsmasq.wlan FAILED"
# --- nft: private NAT table ---
nft list table ip cpe >/dev/null 2>&1 || nft add table ip cpe
nft list chain ip cpe postrouting >/dev/null 2>&1 || nft add chain ip cpe postrouting '{ type nat hook postrouting priority srcnat; }'
nft list ruleset | grep -q "masquerade.*sipa_eth0" || \
	nft add rule ip cpe postrouting ip saddr 192.168.4.0/24 oifname "sipa_eth0" masquerade
log "NAT masquerade 192.168.4.0/24 -> sipa_eth0"
# --- nft: let fw4 pass the CPE flows (its forward/input default is drop) ---
nft list chain inet fw4 input  | grep -q 'iifname "wlan0" accept' || \
	nft insert rule inet fw4 input iifname "wlan0" accept
nft list chain inet fw4 forward | grep -q 'iifname "wlan0" oifname "sipa_eth0" accept' || \
	nft insert rule inet fw4 forward iifname "wlan0" oifname "sipa_eth0" accept
nft list chain inet fw4 forward | grep -q 'iifname "sipa_eth0" oifname "wlan0" ct state established,related accept' || \
	nft insert rule inet fw4 forward iifname "sipa_eth0" oifname "wlan0" ct state established,related accept
echo 1 > /proc/sys/net/ipv4/ip_forward
log "fw4 pass-through rules inserted, ip_forward=1"
log "=== cpe-lan done ==="
