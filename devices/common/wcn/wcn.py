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
  wcn-sync-gap         after an assert the power_on path resets the command
                       path and then immediately sends CMD_SYNC_VERSION; the
                       firmware is not listening yet, the miss asserts again,
                       and every later command returns -EIO.  Wait between the
                       two.
  wcn-assert-recover   the unconsumed-assert recovery power-cycled the chip, but an
                       asserted firmware still answers the WCN BASE loopcheck, so
                       wcn_bsp never saw its download handshake and every later
                       power_on timed out.  Restart the firmware instead of the
                       chip, and route power_on through the same path so nothing
                       in the driver can reach the chip power cycle any more
  wcn-probereq-ie      with randomisation fixed, scans got one step further and
                       hit CMD_SET_IE (cmd_id 25, reason 3, response timeout).
                       Ignoring the error was not enough - the assert fires
                       before the error is returned, so the chip still gets
                       power-cycled and any association in flight dies.  The
                       command is not sent at all now, which costs nothing: a
                       scan without the extra IE still returns every BSS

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
           Path(__file__).with_name('wcn-sync-gap.patch'),
           Path(__file__).with_name('wcn-assert-recover.patch'))


ALREADY_APPLIED_SIGNS = {'wcn-sync-gap', 'wcn-reset-fallback'}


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
        # Forward only, in order.  The reverse pass this used to do first (to
        # make a partially patched tree look pristine) cannot work any more:
        # wcn-assert-recover removes a block wcn-sync-gap added, so undoing
        # sync-gap alone leaves that removal without its context and the
        # forward pass then fails on a tree it has never seen.  A tree that is
        # already patched is simply detected and left alone.  Two patches are
        # then neither forward- nor reverse-applicable: sync-gap's context sits
        # inside what assert-recover inserts, and reset-fallback's assert
        # branch is rewritten by assert-recover.  So "not applicable either
        # way" is the signature of its own output, and anything else is a
        # donor revision this project does not know.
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
