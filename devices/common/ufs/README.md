# Vendored Unisoc QogirN6Pro UFS driver (GPL-2.0)

`ufs-sprd-qogirn6pro.c` / `.h` — the Unisoc UMS9620 (qogirn6pro) UFS host driver. Not upstream in
the kernel donor; staged into `drivers/ufs/host/` + Kconfig/Makefile by `devices/common/ufs.py`.

Origin: `sprd-linux-devs/e5-linux` `devices/common/ufs/` (see sources.json), itself from the
mu300 U30-Air UFS port over `dikeckaan/zte-ums9620-kernel-5.4.254`. Kernel driver code is GPL-2.0.
The SHA-256 in sources.json is checked by `ufs.py` at build time.
