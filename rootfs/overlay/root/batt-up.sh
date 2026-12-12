#!/bin/sh
# Load the battery stack (CP3NV1 CPE) and expose it via power_supply.
# 2026-12-12 whats-new: the modules were never shipped by CI; they are in
# the modules-<sha> release as sprd_battery_info / sprd-charger-manager /
# ump96xx_fuel_gauge and load strictly in that order (each one's symbols
# come from the previous).  They are BTF-stripped, otherwise the phone's
# modprobe rejects them with "failed to validate module BTF: -22".
LOG=/root/batt.log
M=/lib/modules/$(uname -r)/kernel/drivers/power/supply
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }
log "=== batt-up start ==="
for m in sprd_battery_info sprd-charger-manager ump96xx_fuel_gauge; do
	lsmod | grep -q "^$(echo $m | tr '-' '_')" && { log "$m already loaded"; continue; }
	insmod "$M/$m.ko" 2>>$LOG && log "insmod $m rc=0" || log "insmod $m FAILED rc=$?"
done
sleep 1
log "power_supply: $(ls /sys/class/power_supply/ 2>/dev/null | tr '\n' ' ')"
for f in capacity voltage_now current_now temp status health; do
	[ -r /sys/class/power_supply/battery/$f ] && \
		log "battery/$f = $(cat /sys/class/power_supply/battery/$f)"
done
log "=== batt-up done ==="
