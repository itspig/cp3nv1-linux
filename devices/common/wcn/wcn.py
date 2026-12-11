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
"""
from pathlib import Path
import subprocess
import tempfile

PATCHES = (Path(__file__).with_name('wcn-pmu-apb.patch'),
           Path(__file__).with_name('wcn-btwf-path.patch'),
           Path(__file__).with_name('wcn-reset-fallback.patch'),
           Path(__file__).with_name('wcn-scan-random-mac.patch'),
           Path(__file__).with_name('wcn-probereq-ie.patch'))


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
        for patch in reversed(PATCHES):
            if subprocess.run(args + ['--reverse', '--check', str(patch)],
                              cwd=stage, capture_output=True).returncode == 0:
                subprocess.run(args + ['--reverse', str(patch)], cwd=stage, check=True)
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
