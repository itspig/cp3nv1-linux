# cp3nv1-linux

Mainline Linux bring-up for the **Coolpad Daguan 3 (酷派大观3)**, model **CP3NV1** (Unisoc **UMS9620 / T760**).

Goal (A-tier, headless): run a real Linux (OpenWrt) as a headless 5G router/server; Android is being abandoned; the whole UFS is given to Linux.

## Confirmed hardware (on-device recon, 2026-12-10)
- SoC: `Spreadtrum UMS9620 SoC` (`ro.board.platform=ums9620`), hardware `agn2262SG`; Android 13, unlocked (`orange`), dynamic partitions.
- Storage: **UFS** (`ufs@2000000`, block `sda`, **logical block 4096**), 119.2 GiB, fully partitioned (no free gap).
- `userdata` = `/dev/sda72` (~110 GiB) — will be formatted ext4 as Linux root.
- `super` = `/dev/sda46` (8 GiB dynamic) — optionally a second ext4.
- Boot chain: A/B — `boot_a/b`(64M), `vendor_boot_a/b`(100M), `init_boot_a/b`(8M), **`dtb_a/b`(8M)**, `dtbo_a/b`(8M), `vbmeta*`, `misc`, `trustos_a/b`, `uboot_a/b`, `sml_a/b`, `pm_sys_a/b`, `hypervsior`, `ise`, `teecfg`, `spl`(sdb/sdc).
- Modem NV: `nr_*`, `prodnv`, `persist`, `calinv`, `l_agdsp` — keep intact for 5G.
- Wi-Fi/BT: WCN/SC2355 on SDIO (`mmc2:8800`).
- Firmware (from `/odm/firmware`): `wcnmodem.bin`, `gnssmodem.bin`, `wifi_board_config*.ini`, `bt_configure_*`.

## Why this can't just use mu300-linux
mu300 targets ZTE hotspots and its vendor 5.4 kernel is **eMMC-only (no UFS driver)**. CP3NV1 is **UFS**, so we build **mainline 6.18** (Enceka/linux-lts-e5) which has `CONFIG_SCSI_UFS_SPRD` + `sprd,ums9620-ufs`.

## Build model
- **GitHub Actions** (this repo, public) compiles the aarch64 kernel `Image` + modules + DTBs + a diagnostic initramfs, uploaded as an artifact. Donor kernel: `Enceka/linux-lts-e5` pinned at `020b970e351eee3887e6caaf2d653926e7086e44`.
- **Local (MagicBook, with the device's own stock dumps)** assembles a boot image from the CI artifact + stock `boot_a`/`dtb_a` header and flashes it via `adb`+root (no fastboot). Proprietary blobs never enter this public repo.

## Status
- [x] Hardware recon (UFS/NV/boot chain) done; full BROM backup verified on NAS.
- [x] CI scaffold (kernel build) — bring-up.
- [ ] CP3NV1 board DTS (`devices/cp3nv1/dts/`) — derived from stock `dtb_a`, mapped to mainline bindings.
- [ ] Diagnostic initramfs boot (read-only) → confirm UFS enumeration.
- [ ] Format `userdata` ext4 + install OpenWrt rootfs.
