#!/usr/bin/env python3
"""Build a CP3NV1 (Coolpad Daguan 3, UMS9620) Linux boot image from the device's OWN stock boot + misc.

Adapted from sprd-linux-devs/linux_device_t551m make-boot.py (MIT). It only ORCHESTRATES:
  1) wrap the mainline arm64 Image for the Unisoc LK (scripts/wrap-image.py, from mu300/e5 upstream), then
  2) pack kernel+initramfs into the stock boot image (header/vbmeta/footer preserved) + misc slot-b trial block.

The low-level packer `boot/build-boot-image.py` and the initramfs `boot/init` are NOT shipped here: they are
device-tailored and brick-critical, so we vendor the vetted MIT code from dikeckaan/mu300-linux (boot/) or
sprd-linux-devs/e5-linux (boot/) instead of hand-writing it. See boot/README.md.

Usage (on MagicBook, once CI produced the kernel artifact):
  python3 scripts/make-boot.py --stock-boot dumps/boot_a.img --misc-head dumps/misc-head.bin \
    --kernel out/Image --modules out/modules --module-order out/module-order.txt \
    --init boot/init --busybox work/busybox --cmdline "" --out out/boot-linux-slotb.img
"""
import argparse, subprocess, sys
from pathlib import Path
HERE = Path(__file__).resolve().parent

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--stock-boot', type=Path, required=True, help="device's own boot_a.img")
    ap.add_argument('--misc-head', type=Path, required=True)
    ap.add_argument('--kernel', type=Path, required=True, help="arch/arm64/boot/Image")
    ap.add_argument('--modules', type=Path, required=True)
    ap.add_argument('--module-order', type=Path, required=False)
    ap.add_argument('--init', type=Path, required=False)
    ap.add_argument('--busybox', type=Path, required=True)
    ap.add_argument('--cmdline', default='')
    ap.add_argument('--out', type=Path, required=True)
    a = ap.parse_args()

    builder = HERE.parent / 'boot' / 'build-boot-image.py'
    init = a.init or (HERE.parent / 'boot' / 'init')
    if not builder.is_file():
        sys.exit("Missing boot builder: %s\nVendor it from dikeckaan/mu300-linux (boot/build-boot-image.py, MIT)\n"
                 "or sprd-linux-devs/e5-linux, then re-run." % builder)
    if not init.is_file():
        sys.exit("Missing initramfs init: %s" % init)

    image_lk = a.out.with_suffix('.Image.lk')
    a.out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([sys.executable, str(HERE / 'wrap-image.py'), str(a.kernel), str(image_lk)], check=True)

    cmd = [sys.executable, str(builder),
           '--stock-boot', str(a.stock_boot), '--misc-head', str(a.misc_head),
           '--kernel', str(image_lk), '--modules', str(a.modules), '--init', str(init),
           '--busybox', str(a.busybox), '--cmdline', a.cmdline, '--out', str(a.out)]
    if a.module_order:
        cmd += ['--module-order', str(a.module_order)]
    subprocess.run(cmd, check=True)
    print('built', a.out)

if __name__ == '__main__':
    main()
