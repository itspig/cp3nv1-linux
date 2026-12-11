#!/bin/sh
# Watchdog: roll the boot slot back by itself when a new kernel boots but the
# box never becomes reachable.
#
# Why this exists.  A kernel that boots but leaves the network dead (for
# example a driver thread stuck in D stops every packet from leaving, so usb0
# answers no ARP and ssh never connects) is indistinguishable from a dead phone
# from the outside, yet the box is healthy enough to fix itself.  Misc on this
# board uses a private Unisoc layout (a "DOWNLOAD" command word, no AOSP
# bootloader_control retry counter), so the bootloader will not roll back on its
# own -- this has to run in userspace, from the kernel that is being tried.
#
# How.  The previous boot's verdict is written before the new image is flashed:
#   /root/bootslot.ok      the slot we know is good (boot_b today)
#   /root/bootslot.try     the slot we are about to try
# On every boot the script arms a deadline.  When the box proves it is reachable
# (a marker file the phone can only write after its network came up, or a ping
# back to the host) the attempt is promoted to "ok"; if the deadline passes
# without that proof the script rewrites the good slot's kernel into the boot
# partition and reboots, so the box returns to a working state unattended.
#
# The proof has to come from outside the boot partition, otherwise a wedged
# kernel could simply be quiet and pass.  Here it is the komari agent reaching
# the server plus usb0 carrying real traffic, both of which need the network
# stack to make progress.
LOG=/root/watchdog.log
STATE=/root
TRY_F=$STATE/bootslot.try
OK_F=$STATE/bootslot.ok
DEADLINE=300            # seconds after boot to prove reachability
GOOD_IMG=$STATE/bootslot.good.img
BOOT_DEV=/dev/sda37     # boot_b, where the Linux image lives

log() { echo "[$(date +%H:%M:%S)] uptime=$(cut -d' ' -f1 /proc/uptime) $*" >>$LOG; }

# reachable: usb0 has both seen and sent real traffic since boot, and the
# agent is running.  ARP alone is not enough -- a wedged tx path still receives.
reachable() {
	rx=$(cat /sys/class/net/usb0/statistics/rx_packets 2>/dev/null || echo 0)
	tx=$(cat /sys/class/net/usb0/statistics/tx_packets 2>/dev/null || echo 0)
	# before dhcp/ssh a fresh boot sits in the low tens; 50 both ways means the
	# link really carried a session
	[ "${rx:-0}" -gt 50 ] && [ "${tx:-0}" -gt 50 ] || return 1
	ps 2>/dev/null | grep -v grep | grep -q komari || return 1
	return 0
}

promote() {
	[ -f "$TRY_F" ] || { log "nothing being tried"; return 0; }
	try=$(cat "$TRY_F")
	echo "$try" >"$OK_F"
	rm -f "$TRY_F"
	log "attempt $try promoted to known-good"
}

rollback() {
	good=$(cat "$OK_F" 2>/dev/null)
	# The image of the known-good slot has to be saved next to the scripts,
	# because once the bad kernel is on boot_b its bytes are gone.  flash-boot.sh
	# writes it before every attempt.
	if [ -z "$good" ] || [ ! -f "$GOOD_IMG" ]; then
		log "rollback wanted but no saved image (good=$good img=$GOOD_IMG)"
		return 1
	fi
	log "ROLLBACK: restoring $good from $GOOD_IMG and rebooting"
	dd if="$GOOD_IMG" of=$BOOT_DEV bs=1M 2>>$LOG || {
		log "rollback write failed"
		return 1
	}
	sync
	log "rollback written, rebooting"
	reboot -f
}

armed() {
	[ -f "$TRY_F" ] || return 1
	up=$(cut -d' ' -f1 /proc/uptime | cut -d. -f1)
	[ "${up:-0}" -gt "$DEADLINE" ]
}

main() {
	log "=== watchdog start ==="
	[ -f "$TRY_F" ] || { log "no attempt pending"; return 0; }

	# give the boot a moment, then poll until the deadline
	while :; do
		if reachable; then
			promote
			return 0
		fi
		if armed; then
			log "deadline passed without reachability"
			rollback
			return 0
		fi
		sleep 15
	done
}

main "$@"
