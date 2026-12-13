import pathlib
R=pathlib.Path(__file__).parent.parent/"rootfs/overlay"
def read(p): return (R/p).read_text()
def test_ap_watch_no_timeout_applet(): assert "timeout 30 wifi" not in read("root/ap-watch.sh")
def test_ap_watch_sentinel_not_traffic():
 s=read("root/ap-watch.sh"); assert "base_tx" in s and 'reloads=0' in s
def test_agent_watch_wan_gate_and_backoff():
 s=read("root/agent-watch.sh"); assert "wan_up" in s and "BACKOFF" in s
def test_5g_card_and_connect():
 s=read("root/5g-data.sh"); assert "SPACTCARD=;" not in s and "grep -q CONNECT" not in s
def test_chg_limit_reads_uci(): assert "cp3.charge.limit" in read("root/chg-limit.sh")
def test_thermal_hysteresis():
 s=read("root/thermal-guard.sh"); assert "thermal-shed" in s and "hostapd-wlan0.pid" not in s
def test_wedge_persistence(): assert '"$bad" -ge 3' in read("root/wedge-watch.sh")
def test_manual_ap_paths_guarded():
 for p in ["root/ap-auto.sh","root/ap-guard.sh"]: assert "netifd owns" in read(p)
def test_batt_init_in_overlay(): assert (R/"etc/init.d/batt").exists()
