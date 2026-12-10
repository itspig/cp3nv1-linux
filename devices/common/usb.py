#!/usr/bin/env python3
"""Bring up the CP3NV1 (Coolpad Daguan 3, UMS9620) USB stack on the mainline donor.

Ported from sprd-linux-devs/e5-linux devices/m8 (MIT scripts; kernel code GPL-2.0):
the M8/changxing60/T551M phones share our qogirn6pro legacy DT topology
("Type-C and boost supply belong to the glue node; the real combined PHY is
usb-phy[1]; usb-phy[0] is only a dummy").

Stages, in order (run BEFORE `make allnoconfig`/merge, like common/ufs.py):
  1. copy the verified phy-sprd-ums9620-ssphy.c into drivers/usb/phy/
  2. append its Makefile/Kconfig entries (new symbol USB_SPRD_UMS9620_SSPHY)
  3. add the three DT compatibles: dwc3-of-simple "sprd,qogirn6pro-dwc3",
     dwc3 core "snps,sprd-dwc3", phy-generic "sprd,usb-dummy-phy"
  4. apply m8/usb.py    (BC1.2 / charger / D+/D- connect policy on the SS PHY)
  5. apply m8/usb-role.py (writes dwc3-sprd-role.h and hooks Type-C role -> UDC start
     into dwc3-of-simple, matching the stock "waiting dwc3 udc start" behavior)
  6. apply common/usb-ncm.py (NCM TX busy flush fix)
"""
import hashlib
import json
import runpy
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
V = HERE / 'usb/vendor'


def apply(kernel):
    kernel = Path(kernel)
    # 1. copy the verified SS PHY source
    prov = json.loads((V / 'm8/port/sources.json').read_text())
    # Only the USB SS PHY is vendored here; m8/port/sources.json lists the whole M8
    # port set (clk/pinctrl/pmdomain/charger/thermal), which we deliberately do not take.
    name = 'drivers/usb/phy/phy-sprd-ums9620-ssphy.c'
    expected = prov['files'][name]
    data = (V / 'm8/port' / name).read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError('USB source hash mismatch: ' + name)
    target = kernel / name
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)

    def append(name, marker, addition):
        path = kernel / name
        text = path.read_text()
        if marker not in text:
            path.write_text(text + '\n' + addition + '\n')

    def replace(name, old, new):
        path = kernel / name
        text = path.read_text()
        if new in text:
            return
        if text.count(old) != 1:
            raise ValueError('USB anchor missing: %s: %r' % (name, old[:60]))
        path.write_text(text.replace(old, new, 1))

    # 2. Makefile/Kconfig entries for the PHY
    append('drivers/usb/phy/Makefile', 'phy-sprd-ums9620-ssphy.o',
           'obj-$(CONFIG_USB_SPRD_UMS9620_SSPHY) += phy-sprd-ums9620-ssphy.o')
    append('drivers/usb/phy/Kconfig', 'config USB_SPRD_UMS9620_SSPHY',
           'config USB_SPRD_UMS9620_SSPHY\n\tbool "Unisoc UMS9620 USB PHY"\n\tdepends on ARCH_SPRD\n\tselect USB_PHY\n\tselect MFD_SYSCON')

    # 3. DT compatibles (exact strings from m8/prepare-kernel.py)
    for name, old, new in (
        ('drivers/usb/dwc3/dwc3-of-simple.c',
         '\t{ .compatible = "sprd,sc9860-dwc3" },',
         '\t{ .compatible = "sprd,sc9860-dwc3" },\n\t{ .compatible = "sprd,qogirn6pro-dwc3" },'),
        ('drivers/usb/dwc3/core.c',
         '\t\t.compatible = "synopsys,dwc3"\n\t},',
         '\t\t.compatible = "synopsys,dwc3"\n\t},\n\t{ .compatible = "snps,sprd-dwc3" },'),
        ('drivers/usb/phy/phy-generic.c',
         '\t{ .compatible = "usb-nop-xceiv" },',
         '\t{ .compatible = "usb-nop-xceiv" },\n\t{ .compatible = "sprd,usb-dummy-phy" },'),
    ):
        replace(name, old, new)

    # 4-6. the m8 USB bring-up chain (same order as devices/m8/prepare-kernel.py)
    runpy.run_path(str(V / 'm8/usb.py'))['apply'](kernel)
    runpy.run_path(str(V / 'm8/usb-role.py'))['apply'](kernel)
    runpy.run_path(str(V / 'common/usb-ncm.py'))['apply'](kernel)


if __name__ == '__main__':
    apply(sys.argv[1])
