"""OpenWrt registration overlay: cp3cell proto, wcn-wifi, UCI, wifi-scripts patches."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OVERLAY = ROOT / 'rootfs/overlay'


def read(rel):
    return (OVERLAY / rel).read_text()


def test_cp3cell_waits_long_enough_for_slow_dial():
    text = read('lib/netifd/proto/cp3cell.sh')
    m = re.search(r'while \[ \$i -lt (\d+) \]', text)
    assert m and int(m.group(1)) * 5 >= 600, 'setup wait must cover slow dial (~5 min)'


def test_cp3cell_failure_keeps_interface_available():
    text = read('lib/netifd/proto/cp3cell.sh')
    assert 'proto_set_available "$config" 0' not in text


def test_cp3cell_adds_dynamic_wan6_extendprefix():
    text = read('lib/netifd/proto/cp3cell.sh')
    assert 'add_dynamic' in text and 'extendprefix' in text and 'dhcpv6' in text


def test_supervise_consumes_uci_apn_and_pdptype():
    text = read('root/5g-data.sh')
    assert 'uci -q get network.wan.apn' in text, 'LuCI APN must reach the dialer'
    assert 'uci -q get network.wan.pdptype' in text, 'LuCI PDP type must reach the dialer'


def test_supervise_publishes_carrier_dns_for_proto():
    text = read('root/5g-data.sh')
    assert '/tmp/cp3-dns' in text
    proto = read('lib/netifd/proto/cp3cell.sh')
    assert '/tmp/cp3-dns' in proto, 'proto must report carrier DNS, not lan DNS'


def test_supervise_does_not_renew_netifd_wan():
    # renew/ifup teardown flushes bearer addr+route -> re-dial loop (2026-12-13).
    lines = [l for l in read('root/5g-data.sh').splitlines() if not l.strip().startswith('#')]
    text = '\n'.join(lines)
    assert 'network.interface.wan renew' not in text
    assert 'ifup wan' not in text


def test_wcn_wifi_retries_and_checks_ap():
    text = read('root/wcn-wifi.sh')
    assert 'wifi up' in text
    assert re.search(r'for .* in 1 2 3|while.*-lt 3', text), 'wifi up must retry'
    assert 'type AP' in text, 'must verify AP mode before declaring done'


def test_wireless_uci_mac_consistent_and_ht40():
    text = read('etc/config/wireless')
    macs = re.findall(r"option macaddr '([^']+)'", text)
    assert len(macs) == 2 and macs[0] == macs[1]
    assert "option htmode 'HT40'" in text
    assert "option dtim_period '1'" in text


def test_network_uci_registration():
    text = read('etc/config/network')
    assert "option proto 'cp3cell'" in text
    assert "option device 'sipa_eth0'" in text
    assert "option ip6assign '64'" in text


def test_wifi_scripts_patches_present():
    ap = read('usr/share/ucode/wifi/ap.uc')
    assert "append_vars(config, [ 'ctrl_interface', 'ap_isolate', 'ignore_broadcast_ssid', 'dtim_period', 'wmm_enabled' ])" in ap
    hostapd = read('usr/share/ucode/wifi/hostapd.uc')
    assert 'rates stripped' in hostapd


def test_no_secrets_in_uci_configs():
    for name in ('wireless', 'network', 'dhcp', 'firewall'):
        text = read(f'etc/config/{name}')
        assert not re.search(r"option (key|password|secret)", text), name
