# Roadmap & decisions

## Why not fork dikeckaan/mu300-linux?
mu300 is a **headless ZTE 5G hotspot** (F50/MU300/U30 Air) on a **vendor 5.4 / eMMC** kernel whose
`device.config` has **no UFS driver**. CP3NV1 is a **UFS phone** and we run **mainline 6.18**. Forking mu300
would drag in hotspot-only userland (LED/NFC/battery-gauge), a ZTE board DTS (`ums9620_2h10_feimao`), and still
not boot UFS. So we treat mu300 as the **ancestor ideas** and vendor its MIT `boot/` toolchain, but base the
build on the **e5/T551M lineage** (mainline 6.18, phone & UFS aware). Not a licensing issue — MIT both.

## After Headless A: can we add screen + OpenWrt plugins like linux_device_t551m?
Yes — this is exactly B-tier, and T551M is the template. Split into "drivers/framework (reuse)" vs
"board parameters (redo from CP3NV1 stock dtb_a)":

- **Screen**: DRM/DSI panel + DPU already supported in Enceka 6.18 (UMS9620 family). Need the panel model,
  DSI lanes, init sequence, backlight controller — all from Coolpad `dtb_a`. Risk: unknown panel IC may need a
  panel driver port; naked-eye-3D is proprietary (treat as normal LCD).
- **Touch**: reuse mainline touch drivers (Goodix/FocalTech/Novatek/TLSC6x...); need the Coolpad touch IC +
  I2C address + INT/RST GPIO from `dtb_a`.
- **Battery/charger**: reuse bq2560x / fuel-gauge drivers as T551M does; need Coolpad's charger IC + registers
  + battery curve from `dtb_a`.
- **OpenWrt plugins**: T551M/e5 userland (LuCI Aurora dashboard, infoscreen, charge-mode, multi-channel AT,
  USB mgmt, e5-next-boot) is largely device-agnostic (reads sysfs/AT). **Reusable/adaptable** once sysfs/AT
  points exist.

Estimate: driver framework mostly exists; the work is DTS + small board hooks + plugin config → ~1–2 person-months.
