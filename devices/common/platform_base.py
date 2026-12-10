#!/usr/bin/env python3
"""Stage the CP3NV1 (Coolpad Daguan 3, UMS9620) PLATFORM BASE on the mainline donor.

Faithful port of the platform steps of sprd-linux-devs/e5-linux devices/m8/prepare-kernel.py
(MIT scripts; kernel code GPL-2.0). The M8/changxing60/T551M family proved that on the
qogirn6pro legacy DT these pieces are required for UFS/USB/serial to probe at all:
clocks (SPRD_UMS9620_CLK), pinctrl (QOGIRN6PRO), the IPA power domain (dwc3 carries
power-domains!), the UMP9620 regulator family spelling, thermal, cpufreq/SIP services,
efuse, the DRM dpu1 guard, and the Type-C CC policy.

Skipped vs m8 (board-specific or later-phase): display/audio/GPU/Wi-Fi stacks,
charger board profile, fuel-gauge, emmc/sd/eic, boot-optimization, power-probe.
Run BEFORE devices/common/usb.py (which layers the dwc3 role glue on top).
"""
import hashlib
import json
import runpy
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
V = HERE / 'platform' / 'vendor'


def apply(kernel):
    kernel = Path(kernel)
    source = V / 'm8/port'

    # 1. copy the whole verified M8 port set (UMS9620 platform sources)
    for manifest_path in (source / 'sources.json', source / 'realme-sources.json',
                          source / 'charger-sources.json'):
        manifest = json.loads(manifest_path.read_text())
        for name, digest in manifest['files'].items():
            data = (source / name).read_bytes()
            if hashlib.sha256(data).hexdigest() != digest:
                raise ValueError('Source integrity mismatch: ' + name)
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
            raise ValueError('Unexpected kernel anchor: ' + name)
        path.write_text(text.replace(old, new))

    # 2. clocks
    append('drivers/clk/sprd/Makefile', 'ums9620-clk.o',
           'obj-$(CONFIG_SPRD_UMS9620_CLK) += ums9620-clk.o')
    append('drivers/clk/sprd/Kconfig', 'config SPRD_UMS9620_CLK',
           'config SPRD_UMS9620_CLK\n\tbool "Unisoc UMS9620 clocks"\n\tdepends on ARM64 && SPRD_COMMON_CLK')
    path = kernel / 'drivers/clk/sprd/ums9620-clk.c'
    text = path.read_text()
    # E5's clock core keeps legacy ibias tables and frequency tables distinct.
    text = text.replace('SPRD_PLL_HW(', 'SPRD_PLL_FTABLE_HW(')
    text = text.replace('SPRD_PLL_FW_NAME(', 'SPRD_PLL_FTABLE_FW_NAME(')
    # Vendor div.c subtracts its fixed offset; upstream div.c adds it.
    text = runpy.run_path(str(V / 'common/clock-offsets.py'))['translate_legacy_offsets'](text)
    # The donor SC setters use regmap_update_bits, with offset zero here;
    # those operations are identical to this core's regular composite ops.
    text = text.replace('SPRD_SC_COMP_CLK_DATA(', 'SPRD_COMP_CLK_DATA(')
    path.write_text(text)
    # The shared 6.18 reset provider protects RMW with a lock, unlike the donor.
    runpy.run_path(str(V / 'm8/clock-isolation.py'))['apply'](kernel)
    replace('drivers/clk/sprd/ums9620-clk.c',
            '\t\treset->rcdev.of_node = pdev->dev.of_node;',
            '\t\tspin_lock_init(&reset->lock);\n\t\treset->rcdev.of_node = pdev->dev.of_node;')

    # 3. power domain (dwc3 DT node carries power-domains; without this it defers forever)
    append('drivers/pmdomain/Makefile', 'sprd/', 'obj-y += sprd/')
    append('drivers/pmdomain/Kconfig', 'config SPRD_UMS9620_IPA_PD',
           'config SPRD_UMS9620_IPA_PD\n\tbool "Unisoc UMS9620 IPA power domain"\n\tdepends on ARCH_SPRD && PM\n\tselect PM_GENERIC_DOMAINS\n\tselect MFD_SYSCON')

    # 4. USB PHY Makefile/Kconfig (same entries devices/common/usb.py adds; idempotent)
    append('drivers/usb/phy/Makefile', 'phy-sprd-ums9620-ssphy.o',
           'obj-$(CONFIG_USB_SPRD_UMS9620_SSPHY) += phy-sprd-ums9620-ssphy.o')
    append('drivers/usb/phy/Kconfig', 'config USB_SPRD_UMS9620_SSPHY',
           'config USB_SPRD_UMS9620_SSPHY\n\tbool "Unisoc UMS9620 USB PHY"\n\tdepends on ARCH_SPRD\n\tselect USB_PHY\n\tselect MFD_SYSCON')

    # 5. DT compatibles (qogirn6pro legacy bindings; idempotent with usb.py)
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

    # 6. thermal
    append('drivers/thermal/Makefile', 'sprd_thermal_r5p0.o',
           'obj-$(CONFIG_SPRD_THERMAL_R5P0) += sprd_thermal_r5p0.o')
    append('drivers/thermal/Kconfig', 'config SPRD_THERMAL_R5P0',
           'config SPRD_THERMAL_R5P0\n\ttristate "Unisoc thermal r5p0"\n\tdepends on ARCH_SPRD && HAS_IOMEM && NVMEM && THERMAL_OF')

    # 7. regulator family spelling (M8 vendor DT uses the family name)
    replace('drivers/regulator/ump9620-regulator.c',
            '\t{ .compatible = "sprd,ump9620-regulator" },',
            '\t{ .compatible = "sprd,ump9620-regulator" },\n'
            '\t{ .compatible = "sprd,ump962x-regulator" },')

    # 8. pinctrl
    append('drivers/pinctrl/sprd/Kconfig', 'config PINCTRL_SPRD_QOGIRN6PRO',
           'config PINCTRL_SPRD_QOGIRN6PRO\n\ttristate "Unisoc QogirN6Pro pinctrl"\n\tdepends on OF && ARCH_SPRD\n\tselect PINCTRL_SPRD')
    append('drivers/pinctrl/sprd/Makefile', 'pinctrl-sprd-qogirn6pro.o',
           'obj-$(CONFIG_PINCTRL_SPRD_QOGIRN6PRO) += pinctrl-sprd-qogirn6pro.o')
    replace('drivers/pinctrl/sprd/pinctrl-sprd-qogirn6pro.c',
            'sprd_pinctrl_core_probe(pdev,', 'sprd_pinctrl_core_probe_ext(pdev,')
    replace('drivers/pinctrl/sprd/pinctrl-sprd-qogirn6pro.c',
            'PINCTRL_REG_MISC_OFFSET);', 'PINCTRL_REG_MISC_OFFSET, true);')

    # 9. pwm
    replace('drivers/pwm/pwm-sprd.c',
            '\t{ .compatible = "sprd,ums9620-pwm", .data = &ums9620_pwm_data },',
            '\t{ .compatible = "sprd,ums9620-pwm", .data = &ums9620_pwm_data },\n'
            '\t{ .compatible = "sprd,qogirn6pro-pwm", .data = &ums9620_pwm_data },')

    # 10. cpufreq: install the driver + ABI, then merge the M8 board data
    runpy.run_path(str(V / 't551m/cpufreq.py'))['apply'](kernel)
    for name in ('sprd-cpufreq-v2-driver.c', 'sprd-cpufreq-v2.h'):
        data = (source / 'drivers/cpufreq' / name).read_text()
        if name.endswith('.c'):
            shared = (V / 't551m/cpufreq' / name).read_text()
            start = shared.index('/* Keep userspace requests distinct')
            end = shared.index('static struct freq_attr *sprd_cpufreq_attr[]', start)
            data = data.replace('static struct freq_attr *sprd_cpufreq_attr[]',
                                shared[start:end] + 'static struct freq_attr *sprd_cpufreq_attr[]')
            data = data.replace('&scaling_voltage_domain, NULL,',
                                '&scaling_voltage_domain, &scaling_requested_min_freq,\n'
                                '\t&scaling_requested_max_freq, NULL,')
        (kernel / 'drivers/cpufreq' / name).write_text(data)

    # 11. virtual thermal
    (kernel / 'drivers/thermal/sprd_virtual_thermal.c').write_bytes(
        (V / 'm8/sprd_virtual_thermal.c').read_bytes())
    append('drivers/thermal/Makefile', 'sprd_virtual_thermal.o',
           'obj-$(CONFIG_SPRD_THERMAL_R5P0) += sprd_virtual_thermal.o')

    # 12. arch_topology export
    replace('drivers/base/arch_topology.c',
            '\nDEFINE_PER_CPU(unsigned long, hw_pressure);',
            '\nEXPORT_SYMBOL_GPL(topology_set_freq_scale);\n\nDEFINE_PER_CPU(unsigned long, hw_pressure);')

    # 13. DRM dpu1 guard (skip qogirn6pro-dpu1 ports when DPU1 is not enabled)
    path = kernel / 'drivers/unisoc_platform/sprd_disp/sprd_drm.c'
    text = path.read_text()
    anchor = 'if (!of_device_is_available(port->parent)) {'
    replacement = ('if (!of_device_is_available(port->parent) ||\n'
                   '\t\t    (!IS_ENABLED(CONFIG_DRM_SPRD_DPU1) &&\n'
                   '\t\t     of_device_is_compatible(port->parent, "sprd,qogirn6pro-dpu1"))) {')
    if replacement not in text:
        if text.count(anchor) < 2:
            raise ValueError('Missing DRM port iteration anchors')
        path.write_text(text.replace(anchor, replacement, 2))

    # 14. WCN: legacy GNSS metadata + quiet logging default
    path = kernel / 'drivers/unisoc_platform/sprdwcn/platform/wcn_boot.c'
    text = path.read_text()
    if 'M8 legacy GNSS metadata' not in text:
        start = text.index('\tret = of_property_read_u32(np, "sprd,gnss-cp-start-addr"')
        end = text.index('\tmarlin_dev->wakeup_ap =', start)
        text = text[:start] + '''\t/* M8 legacy GNSS metadata: chip-specific defaults already exist. */
\tGNSS_CP_START_ADDR = get_gnss_cp_start_addr();
\tGNSS_FIRMWARE_MAX_SIZE = get_gnss_firmware_max_size();
\tGNSS_DUMP_PACKET_SIZE = PACKET_SIZE;
\t/* No vendor register dump layout advertised: omit that optional dump. */
\tGNSS_DUMP_REG_NUMBER = 0;
\tof_property_read_u32(np, "sprd,gnss-cp-start-addr", &GNSS_CP_START_ADDR);
\tof_property_read_u32(np, "sprd,gnss-firmware-max-size", &GNSS_FIRMWARE_MAX_SIZE);
\tof_property_read_u32(np, "sprd,gnss-dump-packet-size", &GNSS_DUMP_PACKET_SIZE);
\tof_property_read_u32(np, "sprd,gnss-dump-reg-number", &GNSS_DUMP_REG_NUMBER);

''' + text[end:]
        path.write_text(text)
    path = kernel / 'drivers/unisoc_platform/sprdwcn/platform/sysfs.c'
    text = path.read_text()
    marker = 'Default firmware debug log off'
    if marker not in text:
        anchor = '\t\tsysfs_info.armlog_status = 1;\n#endif'
        if text.count(anchor) != 1:
            raise ValueError('Unexpected WCN logging default')
        path.write_text(text.replace(anchor, anchor +
            '\n\t/* ' + marker + '; opt in through sysfs. */\n\tsysfs_info.armlog_status = 0;'))

    # 15. efuse variant
    path = kernel / 'drivers/nvmem/sprd-efuse.c'
    text = path.read_text()
    if '"sprd,qogirn6pro-efuse"' not in text:
        replace('drivers/nvmem/sprd-efuse.c',
                'static const struct of_device_id sprd_efuse_of_match[] = {',
                'static const struct sprd_efuse_variant_data qogirn6pro_data = {\n'
                '\t.blk_nums = 51, .blk_offset = 53, .blk_double = true,\n};\n\n'
                'static const struct of_device_id sprd_efuse_of_match[] = {\n'
                '\t{ .compatible = "sprd,qogirn6pro-efuse", .data = &qogirn6pro_data },')

    # 16. never flash foreign touch-controller firmware
    path = kernel / 'drivers/input/touchscreen/tlsc6x/tlsc6x_main.c'
    text = path.read_text().replace('\ttlsc6x_do_update_ifneed();',
                                    '\t/* Preserve the factory touch firmware. */')
    path.write_text(text)

    # 17. Type-C CC policy (legacy UMP9620 topology; feeds the dwc3 role glue's extcon).
    #     Optional: the donor's sc27xx_typec.c differs from the m8-patched version (its IRQ
    #     state-sample anchor is absent), so this is a best-effort enhancement. The vanilla
    #     driver (CONFIG_USB_SC27XX_TYPEC=y) already registers the extcon the role glue needs;
    #     this step only adds the role-policy sysfs/mutex refinements (host-mode work).
    try:
        runpy.run_path(str(V / 'm8/typec-policy.py'))['apply'](kernel)
    except ValueError as exc:
        print('WARN: typec CC policy not applied (%s); vanilla sc27xx_typec extcon is used' % exc)


if __name__ == '__main__':
    apply(sys.argv[1])
