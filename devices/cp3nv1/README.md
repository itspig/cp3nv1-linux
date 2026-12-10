# CP3NV1 board profile (bring-up)

This directory holds the CP3NV1 (Coolpad Daguan 3, UMS9620) board support:

- `base.config` — known-good UMS9620/6.18.54 full config, from `charli2014/e5-linux` `devices/changxing60/ci-seeds/ums9620-base.config` (MIT): UFS (`SCSI_UFS_SPRD_QOGIRN6PRO`), USB gadget ACM/NCM/ECM/RNDIS, ext4, initrd.
- `kernel.fragment` — CP3NV1 deltas on top of base.config (localversion).
- `initramfs/init` — diagnostic initramfs init (read-only: prints partitions/block/dmesg, drops to shell).
- `dts/` — **TODO**: `ums9620-cp3nv1.dts` derived from the device's stock `dtb_a`
  (map to mainline bindings: `sprd,ums9620-ufs`, PMIC, USB, SDIO-WiFi, SIPC modem).

Keep-list (never repartition on device): bootloader chain (`spl/sml/pm_sys/hypervsior/ise/teecfg/trustos/uboot`),
`misc`, `prodnv`, `persist`, `calinv`, `nr_*`, `l_agdsp`. Give-to-Linux: `userdata`(sda72, ext4 root), optionally `super`(sda46).
