#!/bin/sh
# CP3NV1 cellular proto handler for netifd.
# Phase 3a: registration shim. The data plane (dial/watch/redial) is still
# owned by /root/5g-data.sh supervise; this handler reports the current
# bearer state to netifd so LuCI/firewall see a real wan interface.
# If the bearer is not up yet, setup waits for supervise to bring it up.
[ -n "$INCLUDE_ONLY" ] || {
	. /lib/functions.sh
	. ../netifd-proto.sh
	init_proto "$@"
}

proto_cp3cell_init_config() {
	no_device=0
	available=1
	config_add_string apn
	config_add_string pdptype
	config_add_boolean peerdns
}

proto_cp3cell_setup() {
	local config="$1"
	local apn pdptype peerdns ip dns1 dns2 i
	json_get_vars apn pdptype peerdns

	# Wait for the bearer address (supervise dials; slow dials take ~5 min,
	# cap at 10 min and keep the interface available on failure).
	i=0
	while [ $i -lt 120 ]; do
		ip=$(ip -4 -o addr show dev sipa_eth0 scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
		[ -n "$ip" ] && break
		i=$((i + 1)); sleep 5
	done
	if [ -z "$ip" ]; then
		proto_notify_error "$config" "NO_BEARER"
		proto_set_available "$config" 1
		return 1
	fi

	# Carrier DNS published by supervise from CGCONTRDP; fall back to resolv.
	dns1=$(sed -n '1p' /tmp/cp3-dns 2>/dev/null)
	dns2=$(sed -n '2p' /tmp/cp3-dns 2>/dev/null)
	[ -n "$dns1" ] || dns1=$(grep -m1 '^nameserver' /tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null | awk '{print $2}')

	proto_init_update "sipa_eth0" 1
	proto_add_ipv4_address "$ip" 8
	proto_add_ipv4_route "0.0.0.0" 0 "${dns1:-}" "$ip" 5
	if [ "$peerdns" != "0" ]; then
		[ -n "$dns1" ] && proto_add_dns_server "$dns1"
		[ -n "$dns2" ] && proto_add_dns_server "$dns2"
	fi
	proto_send_update "$config"

	# Dynamic wan_6: odhcp6c learns the carrier /64 from RA on the bearer
	# (extendprefix) and netifd assigns it to interfaces with ip6assign.
	json_init
	json_add_string name "${config}_6"
	json_add_string ifname "@$config"
	json_add_string proto "dhcpv6"
	json_add_string reqaddress "try"
	json_add_string reqprefix "0"
	json_add_boolean extendprefix 1
	json_add_boolean norelease 1
	proto_add_dynamic_defaults
	json_close_object
	ubus call network add_dynamic "$(json_dump)"
}

proto_cp3cell_teardown() {
	local config="$1"
	# Phase 3a: do not tear down the bearer; supervise owns it.
	proto_init_update "sipa_eth0" 0
	proto_send_update "$config"
}

[ -n "$INCLUDE_ONLY" ] || add_protocol cp3cell
