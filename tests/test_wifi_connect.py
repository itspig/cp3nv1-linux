"""rootfs/overlay/root/wifi-connect.sh: the decisions that are not radio work.

The association itself needs the SC2355, but three things around it are plain
logic and each of them was a real trap while bringing this up:

  * wpad already owns wlan0 through /var/run/wpa_supplicant/global, and
    `wpa_cli -g global interface_add wlan0 ...` answers FAIL while it does.
    Two supplicants on one interface delete each other's keys, so the script
    must refuse rather than fight;
  * the firmware refuses SAE (the SME lives inside it, no authenticate
    command), so the driver's key_mgmt capabilities are worth reporting before
    a ten-minute association timeout;
  * a missing wlan0 means the modules are not loaded, which is a different
    failure from a wrong passphrase and should read differently.

Stubs on PATH stand in for the device's tools.
"""
import subprocess
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'rootfs/overlay/root/wifi-connect.sh'


def make_tools(prefix, tools):
    """Write stub executables; each runs the shell snippet given as its body."""
    for name, body in tools.items():
        stub = Path(prefix) / name
        stub.write_text('#!/bin/sh\n' + body + '\n')
        stub.chmod(0o755)


SYSTEM_PATH = '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'


def run(prefix, env_extra=None):
    log_path = Path(prefix) / 'wifi.log'
    # stubs first, but the system tools stay reachable: the script greps,
    # sleeps and cuts, and a PATH of stubs alone makes those fail invisibly
    env = {'PATH': prefix + ':' + SYSTEM_PATH, 'WIFI_LOG': str(log_path)}
    env.update(env_extra or {})
    result = subprocess.run(['/bin/sh', str(SCRIPT)], capture_output=True,
                            text=True, env=env, timeout=90)
    return result, log_path.read_text() if log_path.exists() else ''


def test_refuses_when_wpad_already_drives_wlan0():
    """Two supplicants on one interface delete each other's keys.

    /sys/class/net/wlan0 cannot be faked here, so the script is run against a
    copy whose interface path is redirected at a file this test creates.
    """
    with tempfile.TemporaryDirectory() as prefix:
        fake_if = Path(prefix) / 'wlan0'
        fake_if.mkdir()
        copy = Path(prefix) / 'wifi-connect.sh'
        text = SCRIPT.read_text().replace('/sys/class/net/$IF', str(fake_if))
        copy.write_text(text)
        conf = Path(prefix) / 'wpa.conf'
        conf.write_text('')
        text = copy.read_text().replace(
            'CONF=/etc/wpa_supplicant/wpa_supplicant.conf',
            'CONF=' + str(conf)).replace(
            '/var/run/wpa_supplicant', str(Path(prefix) / 'ctrl'))
        copy.write_text(text)
        make_tools(prefix, {
            'wpa_supplicant': 'exit 0',
            # `wpa_cli -g .../global interface` lists wlan0: wpad owns it
            'wpa_cli': 'case "$*" in *global*interface*) echo wlan0 ;; esac\nexit 0',
        })
        log_path = Path(prefix) / 'wifi.log'
        result = subprocess.run(['/bin/sh', str(copy)], capture_output=True,
                                text=True, timeout=30,
                                env={'PATH': prefix + ':' + SYSTEM_PATH,
                                     'WIFI_LOG': str(log_path)})
        log = log_path.read_text() if log_path.exists() else ''
    assert result.returncode != 0
    assert 'wpad already drives wlan0' in log, log
    assert 'starting a private wpa_supplicant' not in log


def test_reports_a_missing_interface_before_anything_else():
    """The order matters: no wlan0 means the modules are not loaded yet."""
    with tempfile.TemporaryDirectory() as prefix:
        make_tools(prefix, {'wpa_supplicant': 'exit 0', 'wpa_cli': 'exit 0'})
        result, log = run(prefix)
    assert result.returncode != 0
    assert 'no wlan0' in log, log
    assert 'starting a private wpa_supplicant' not in log


def test_talks_to_its_own_control_socket_not_wpads():
    """Every wpa_cli call targets -p /var/run/wpa_supplicant -i $IF."""
    text = SCRIPT.read_text()
    calls = [line for line in text.splitlines()
             if 'wpa_cli' in line and 'wpa_cli(' not in line
             and not line.lstrip().startswith('#')]
    assert calls
    own = [line for line in calls if '-p $CTRL -i $IF' in line]
    # the one exception is the -g global probe in wpad_owns_wlan0()
    others = [line for line in calls
              if '-p $CTRL -i $IF' not in line and '-g $CTRL/global' not in line]
    assert not others, others
    assert len(own) >= 5, own


def test_reports_sae_capability_before_waiting():
    """WPA3 cannot work on this firmware; say so before a long timeout."""
    text = SCRIPT.read_text()
    assert 'get_capability key_mgmt' in text
    assert 'WPA3-only networks will fail' in text


def test_does_not_kill_wpad():
    """stop_ours must only target the instance this script started."""
    text = SCRIPT.read_text()
    start = text.index('stop_ours() {')
    end = text.index('}', text.index('sleep 1', start))
    body = text[start:end]
    assert 'wpa_supplicant.*-i $IF' in body
    assert 'killall' not in text
    assert 'terminate' in body
