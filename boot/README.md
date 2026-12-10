# boot/ — vendored boot-image toolchain (NOT hand-written)

The Android boot-image packer (`build-boot-image.py`) and the initramfs `init` are **brick-critical** and
device-tailored, so we vendor the vetted MIT code instead of re-implementing it:

- From `dikeckaan/mu300-linux` `boot/` (MIT), or
- From `sprd-linux-devs/e5-linux` `boot/` (MIT).

Place them here before running `scripts/make-boot.py`:
```
boot/build-boot-image.py    # stock-boot header/vbmeta/footer preserved; kernel+ramdisk swapped; misc slot-b trial
boot/init                   # Linux initramfs init
boot/module-order.txt       # load order for UFS/USB/storage modules (device-specific)
```
`scripts/wrap-image.py` (vendored, standalone) is already present and wraps the mainline `Image` for the
Unisoc LK loading address (0x80080000 -> branch to 0x80200000; x0=DTB untouched).

Why not fork mu300 directly: mu300 is a headless hotspot on vendor 5.4/eMMC and has no UFS driver; CP3NV1 is
UFS and we run mainline 6.18. We borrow mu300's boot/ concepts + code (MIT) but base the build on
e5/T551M (mainline 6.18). See docs/ROADMAP.md.
