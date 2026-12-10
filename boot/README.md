# boot/ — vendored boot-image toolchain (mu300-linux, MIT)

Vendored from `dikeckaan/mu300-linux` `boot/` (MIT), the ancestor packer:

- `build-boot-image.py` — packs the Linux kernel + busybox initramfs into a copy of the device's
  OWN stock boot image (header/vbmeta/footer preserved), sets up a bootloader_control trial block,
  and writes `<out>`, `<out>.json`, `<out>.misc-slot-<slot>-trial.bin`. Requires `--modules`,
  `--busybox`, `--ueventd-perms`; also reads `../rootfs/overlay/opt/mu300/lib/storage.sh`.
- `module-order.txt` — mu300's module load order (reference; CP3NV1 mainly uses built-in UFS/DWC3,
  so `scripts/make-boot.py` passes an empty order unless you supply one).
- `init.mu300-reference` — mu300's full initramfs init (reference only; mu300-hotspot specific).
- `ueventd-perms.sh` — no-op placeholder for `--ueventd-perms` (mu300 used it for its modem chroot).
- `../rootfs/overlay/opt/mu300/lib/storage.sh` — required sibling read by the builder.

`scripts/wrap-image.py` (vendored, standalone) wraps the mainline `Image` for the Unisoc LK
(0x80080000 -> branch to 0x80200000; x0=DTB untouched).

CP3NV1 uses its own `devices/cp3nv1/initramfs/init` (brings up the built-in DWC3 USB gadget:
ACM console on ttyGS0 + NCM network 192.168.77.1, prints partitions/UFS/dmesg, drops a shell).
