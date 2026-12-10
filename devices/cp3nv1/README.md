# CP3NV1 board profile (bring-up)

This directory holds the CP3NV1 (Coolpad Daguan 3, UMS9620) board support:

- `kernel.fragment` — mainline 6.18 config additions (UFS/SPRD/USB-gadget/ext4).
- `initramfs/init` — diagnostic initramfs init (read-only: prints partitions/block/dmesg, drops to shell).
- `dts/` — **TODO**: `ums9620-cp3nv1.dts` derived from the device's stock `dtb_a`
  (map to mainline bindings: `sprd,ums9620-ufs`, PMIC, USB, SDIO-WiFi, SIPC modem).

Keep-list (never repartition on device): bootloader chain (`spl/sml/pm_sys/hypervsior/ise/teecfg/trustos/uboot`),
`misc`, `prodnv`, `persist`, `calinv`, `nr_*`, `l_agdsp`. Give-to-Linux: `userdata`(sda72, ext4 root), optionally `super`(sda46).
