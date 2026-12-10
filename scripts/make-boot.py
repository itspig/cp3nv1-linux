#!/usr/bin/env python3
"""Assemble a CP3NV1 (Coolpad Daguan 3, UMS9620) Linux boot image from the device's OWN
stock boot + misc, using the vendored mu300 packer (boot/build-boot-image.py, MIT).

Steps: wrap the mainline Image for the Unisoc LK (scripts/wrap-image.py) -> hand it to
boot/build-boot-image.py which preserves the stock boot header/vbmeta/footer, swaps
kernel+ramdisk, and emits <out> plus <out>.json and <out>.misc-slot-<slot>-trial.bin.

Run on the MagicBook after `gh run download` of the cp3nv1-kernel artifact:
  python3 scripts/make-boot.py \
    --stock-boot dumps/boot_a.img --misc-head dumps/misc-head.bin \
    --kernel out/Image --modules out/modules --busybox work/busybox \
    --linux-slot b --trial-guard 120 --out out/boot-linux-slotb.img
"""
import argparse, subprocess, sys, tempfile
from pathlib import Path
HERE = Path(__file__).resolve().parent
TOP = HERE.parent

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--stock-boot', type=Path, required=True)
    ap.add_argument('--misc-head', type=Path, required=True)
    ap.add_argument('--kernel', type=Path, required=True, help='arch/arm64/boot/Image')
    ap.add_argument('--modules', type=Path, required=True, help='flat dir of built *.ko')
    ap.add_argument('--module-order', type=Path, help='module load order file (default: empty=built-ins only)')
    ap.add_argument('--init', type=Path, default=TOP / 'devices/cp3nv1/initramfs/init')
    ap.add_argument('--busybox', type=Path, required=True)
    ap.add_argument('--ueventd-perms', type=Path, default=TOP / 'boot/ueventd-perms.sh')
    ap.add_argument('--linux-slot', choices=['a', 'b'], default='b')
    ap.add_argument('--trial-guard', type=int, default=0)
    ap.add_argument('--device', default=None)
    ap.add_argument('--out', type=Path, required=True)
    a = ap.parse_args()

    builder = TOP / 'boot/build-boot-image.py'
    if not builder.is_file():
        sys.exit('Missing vendored builder: %s' % builder)
    a.out.parent.mkdir(parents=True, exist_ok=True)

    image_lk = a.out.with_suffix('.Image.lk')
    subprocess.run([sys.executable, str(HERE / 'wrap-image.py'), str(a.kernel), str(image_lk)], check=True)

    order = a.module_order
    cleanup = None
    if order is None:
        fd = tempfile.NamedTemporaryFile('w', suffix='.order', delete=False)
        fd.write(''); fd.close(); order = Path(fd.name); cleanup = order

    cmd = [sys.executable, str(builder),
           '--stock-boot', str(a.stock_boot), '--misc-head', str(a.misc_head),
           '--kernel', str(image_lk), '--modules', str(a.modules), '--module-order', str(order),
           '--init', str(a.init), '--busybox', str(a.busybox),
           '--ueventd-perms', str(a.ueventd_perms),
           '--linux-slot', a.linux_slot, '--out', str(a.out)]
    if a.trial_guard:
        cmd += ['--trial-guard', str(a.trial_guard)]
    if a.device:
        cmd += ['--device', a.device]
    try:
        subprocess.run(cmd, check=True)
    finally:
        if cleanup and cleanup.exists():
            cleanup.unlink()
    print('built', a.out)

if __name__ == '__main__':
    main()
