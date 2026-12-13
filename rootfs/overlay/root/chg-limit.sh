#!/bin/sh
# CP3NV1 CPE: keep the battery at ~80% by capping the charger's VREG.
#
# The SGM41513 sits at I2C 2-0x1a with NO kernel driver bound (checked
# 2026-12-12), so userspace owns it through /dev/i2c-2.  REG04 bits[7:3] are
# VREG: 3.856 V + code * 32 mV (code 18 = 4.432 V = the stock full-charge
# voltage, code 6 = 4.048 V ~ 80 % SoC on this cell).  Capping VREG stops the
# charge *in hardware*: no polling loop is needed to interrupt it, a reboot or
# a watchdog reset cannot resume the charge past the cap, and the battery never
# sits at 4.43 V (this pack is already at 15715 cycles).
#
# The capacity thresholds come from the fuel gauge (per-mille):
#   >= 800 (80 %) -> drop VREG to the 80 % voltage
#   <= 750 (75 %) -> restore the stock VREG (mu300-linux uses the same 5 point
#                    hysteresis in its charge-limit)
LOG=/root/chg.log
BUS=2; ADDR=0x1a
VREG_REG=0x04
VREG_FULL=0x90      # 4.432 V
VREG_CAP80=0x30     # 4.048 V
LIMIT=$(uci -q get cp3.charge.limit); case $LIMIT in ''|*[!0-9]*) LIMIT=80;; esac
STOP=$((LIMIT*10))            # per-mille
RESUME=$((STOP-50))
FG=/sys/class/power_supply/sc27xx-fgu
log(){ echo "[$(date +%H:%M:%S)] $*" >>$LOG; }

[ -e /dev/i2c-$BUS ] || { log "no /dev/i2c-$BUS"; exit 1; }
command -v i2cget >/dev/null || { log "i2c-tools missing"; exit 1; }

want=known
log "=== chg-limit start (stop=$STOP resume=$RESUME) ==="
while :; do
	cap=$(cat $FG/capacity 2>/dev/null)
	if [ -z "$cap" ]; then sleep 30; continue; fi
	cur=$(i2cget -y $BUS $ADDR $VREG_REG 2>/dev/null)
	case "$cur" in 0x*) ;; *) sleep 30; continue ;; esac
	if [ "$cap" -ge "$STOP" ]; then
		if [ "$cur" != "$VREG_CAP80" ]; then
			i2cset -y $BUS $ADDR $VREG_REG $VREG_CAP80 2>/dev/null
			chk=$(i2cget -y $BUS $ADDR $VREG_REG 2>/dev/null)
			log "cap=$cap >= $STOP: VREG $cur -> $chk (charging capped ~80%)"
		fi
	elif [ "$cap" -le "$RESUME" ]; then
		if [ "$cur" != "$VREG_FULL" ]; then
			i2cset -y $BUS $ADDR $VREG_REG $VREG_FULL 2>/dev/null
			chk=$(i2cget -y $BUS $ADDR $VREG_REG 2>/dev/null)
			log "cap=$cap <= $RESUME: VREG $cur -> $chk (charging restored)"
		fi
	fi
	sleep 60
done
