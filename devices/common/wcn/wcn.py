#!/usr/bin/env python3
"""WCN (SC2355 marlin3lite over SDIO) bring-up fix for the donor tree.

The vendor dtbo that LK hands the kernel on CP3NV1 has a complete
sprd-marlin3 node, but marlin_parse_dt() rejects it because the node
carries neither "sprd,syscon-pmu-apb" nor "sprd,reg-m2-apb-xtl-wait-addr":
it prints "(ignore)" and returns -EINVAL anyway.  wcn_bsp then stays in
"Loading", sprd_wlan_combo gives up on its symbols ("Unknown symbol
start_marlin ...") and no wlan0 ever appears.

This makes both lookups genuinely optional, the way the log line promises.

Three more fixes are stacked on top, each one uncovered only after the previous
one let bring-up get further:

  wcn-btwf-path        the dtbo's sprd,btwf-file-name is empty, so fall back to
                       /lib/firmware/wcnmodem.bin instead of a block device
                       path that does not exist on this board
  wcn-reset-fallback   an unconsumed assert event used to leave the driver
                       wedged with hif->exit set; power-cycle the chip instead
  wcn-scan-random-mac  CMD_RND_MAC is sent even when randomisation is off, and
                       this firmware never answers it, so every station scan
                       timed out, asserted, and reset the chip
  wcn-assert-recover   the unconsumed-assert recovery power-cycled the chip, but an
                       asserted firmware still answers the WCN BASE loopcheck, so
                       wcn_bsp never saw its download handshake and every later
                       power_on timed out.  Restart the firmware instead of the
                       chip (this replaces wcn-sync-gap: waiting a fixed 500 ms
                       between the reset and CMD_SYNC_VERSION is now a bounded
                       wait on marlin_get_download_status()), run the restart
                       outside hif->reset_lock (sc2355_reset takes it at its
                       end; with the lock held the reset work deadlocked in D
                       state for good, loadavg pinned at 1.00, and no assert
                       ever recovered again), and clear the wcn_bsp card-dump
                       flag first - the first assert sets it forever on
                       OpenWrt (reset_dump defaults to "dump", nothing ever
                       switches it to "reset"), and both start_marlin() and
                       stop_marlin() refuse to run while it is set, so the
                       restart silently did nothing
  wcn-keep-radio-awake the WCN chip's idle-sleep grant is refused by default
                       (wcn_allow_cp_sleep=0): on this board the deep sleep
                       turns the wifi radio completely deaf (no DTIM wake, no
                       PS-poll; hostapd buffers every unicast frame and the
                       air carries none of them).  A router must never miss
                       downlink frames, so the chip stays awake forever and
                       the wake path is left untouched.
  wcn-skip-power-backoff the periodic EVT_FRESH_POWER_BO answer
                       CMD_POWER_SAVE/SET_POWER_BACKOFF is skipped (module
                       param disable_power_backoff=1); this firmware asserts
                       cmd_tx.c:2352 on it every 1-2 minutes.
  wcn-data2cmd-queue    DNS/DHCP/vowifi/RTSP frames are no longer forced
                       onto the CMD_TX_DATA command path (tx_filter_ip_pkt);
                       the firmware asserts cmd_tx.c:2352 there, once per few
                       minutes, killing the link.  They use the ordinary data
                       queue, like EAPOL already does.
  wcn-disable-fw-pwrdown the firmware FW_PWR_DOWN event is ignored (module
                       param disable_powersave=1 by default) so the radio
                       never drops into its low-power/deep-sleep state where
                       it is deaf to downlink.  Same fix as armbian/uwe5622#18.
  wcn-eapol-nodcmd     EAPOL is not sent through CMD_TX_DATA either: that
                       fast path asserts cmd_tx.c line 2352 on this firmware
                       while handling the frame.  EAPOL uses the normal data
                       queue (which waits for the peer LUT), and the "not
                       connected" gate lets EAPOL through while CONNECTING.
  wcn-npi-connect      the connect path sends an ACS NPI message
                       (CMD_NPI_MSG) right before CMD_CONNECT as a workaround
                       from an older firmware; this one asserts in cmd_tx.c
                       line 2352 on it.  The NPI message is not sent any more.
  wcn-probereq-ie      with randomisation fixed, scans got one step further and
                       hit CMD_SET_IE (cmd_id 25, reason 3, response timeout).
                       Ignoring the error was not enough - the assert fires
                       before the error is returned, so the chip still gets
                       power-cycled and any association in flight dies.  The
                       command is not sent at all now, which costs nothing: a
                       scan without the extra IE still returns every BSS

  wcn-halfopen-xmit    half-open vif xmit drops are silent and counted
                       (tx_dropped) instead of printk-ing error 697 once
                       a second and rotating messages.log away;
                       iface_open fails visibly when init_fw fails
                       instead of starting the queue on a dead vif;
                       a stale OPEN bit with mode NONE is reopened for
                       real instead of fake-opening with ctx_id 0
  wcn-hardening        audit follow-ups: bounded restart_lock wait,
                       blocked commands fail -EBUSY instead of fake
                       success (the half-open vif / dead beacon),
                       cmd_lock errors preserved, ghost peer cleanup
                       on close/stop/del-station/restart, vif ref
                       drain 40 s + underflow clamp, beacon guards

Two things about this firmware that cost a round each, so they are written down:

  * The board config is wifi_board_config.xpe.ini, not wifi_board_config.ini.
    Marlin3Lite AB (chip id 2, what this board reports) takes the "xpe" variant
    in hw_param.c, and the stock Android dmesg says so in the same log line.
    Pointing the driver at the plain .ini is not the fix it looks like.
  * "recv rsp[CMD_DOWNLOAD_INI] status[SPRD_CMD_STATUS_UNKNOWN_ERROR]" is noise.
    cmdevt_recv_rsp_timeout() reports whether a response arrived, not what it
    said, so the remaining sections are still sent and nothing fails on it.
    Chasing it wastes time; the scan path is where this board actually breaks.
"""
from pathlib import Path
import subprocess
import tempfile

PATCHES = (Path(__file__).with_name('wcn-pmu-apb.patch'),
           Path(__file__).with_name('wcn-btwf-path.patch'),
           Path(__file__).with_name('wcn-reset-fallback.patch'),
           Path(__file__).with_name('wcn-scan-random-mac.patch'),
           Path(__file__).with_name('wcn-probereq-ie.patch'),
           Path(__file__).with_name('wcn-assert-recover.patch'),
           Path(__file__).with_name('wcn-assert-circuit-breaker.patch'),
           Path(__file__).with_name('wcn-npi-connect.patch'),
           Path(__file__).with_name('wcn-eapol-nodcmd.patch'),
           Path(__file__).with_name('wcn-skip-qosmap.patch'),
           Path(__file__).with_name('wcn-keep-radio-awake.patch'),
           Path(__file__).with_name('wcn-disable-fw-pwrdown.patch'),
           Path(__file__).with_name('wcn-data2cmd-queue.patch'),
           Path(__file__).with_name('wcn-arp-normal-queue.patch'),
           Path(__file__).with_name('wcn-skip-mcfilter.patch'),
           Path(__file__).with_name('wcn-skip-powersave.patch'),
           Path(__file__).with_name('wcn-skip-hostwakeup.patch'),
           Path(__file__).with_name('wcn-skip-power-backoff.patch'),
           Path(__file__).with_name('wcn-ap-mcast-normal-queue.patch'),
           Path(__file__).with_name('wcn-skip-getstation.patch'),
           Path(__file__).with_name('wcn-skip-addba.patch'),
           Path(__file__).with_name('wcn-teardown-async.patch'),
           Path(__file__).with_name('wcn-cmdlock-interruptible.patch'),
           Path(__file__).with_name('wcn-vif-lifetime.patch'),
           Path(__file__).with_name('wcn-restart-serialize.patch'),
           Path(__file__).with_name('wcn-no-iftype-flip.patch'),
           Path(__file__).with_name('wcn-dump-station.patch'),
           Path(__file__).with_name('wcn-ap-peer-stats.patch'),
           Path(__file__).with_name('wcn-hardening.patch'),
           Path(__file__).with_name('wcn-halfopen-xmit.patch'))


ALREADY_APPLIED_SIGNS = {'wcn-reset-fallback'}


def apply(kernel):
    kernel = Path(kernel).resolve()
    paths = sorted({line[6:] for patch in PATCHES
                    for line in patch.read_text().splitlines()
                    if line.startswith('+++ b/')})
    with tempfile.TemporaryDirectory(prefix='e5-wcn-') as directory:
        stage = Path(directory)
        for name in paths:
            target = stage/name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((kernel/name).read_bytes())
        args = ['git', 'apply', '--whitespace=nowarn']
        # Forward only, in order.  A tree that is already patched is detected
        # and left alone: wcn-reset-fallback's assert branch is rewritten by
        # wcn-assert-recover, so on this project's own output that patch is
        # neither forward- nor reverse-applicable.  "Not applicable either
        # way" for exactly that patch is the signature of an already patched
        # tree; anything else is a donor revision this project does not know.
        def applicable(patch):
            for direction in (['--check'], ['--reverse', '--check']):
                if subprocess.run(args + direction + [str(patch)], cwd=stage,
                                  capture_output=True).returncode == 0:
                    return True
            return False
        stuck = [patch.stem for patch in PATCHES if not applicable(patch)]
        if set(stuck) <= ALREADY_APPLIED_SIGNS and (
                stuck or not all(subprocess.run(args + ['--check', str(patch)],
                                                cwd=stage, capture_output=True).returncode == 0
                                 for patch in PATCHES)):
            print('wcn: already applied')
            return
        for patch in PATCHES:
            result = subprocess.run(args + ['--check', str(patch)], cwd=stage,
                                    capture_output=True, text=True)
            if result.returncode:
                raise ValueError('WCN source differs from the supported revision: '
                                 + result.stderr.strip())
            subprocess.run(args + [str(patch)], cwd=stage, check=True)
        for name in paths:
            (kernel/name).write_bytes((stage/name).read_bytes())
    print('wcn: pmu_apb_gpr / xtl-wait-addr made optional')


if __name__ == '__main__':
    import sys
    apply(sys.argv[1] if len(sys.argv) > 1 else 'linux-lts-e5')
