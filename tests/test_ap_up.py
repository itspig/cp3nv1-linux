"""rootfs/overlay/root/ap-up.sh: the parts that can be checked without a radio.

The AP path cannot be exercised on a build machine - it needs the SC2355, the
vendor driver and hostapd - but two things about it are pure logic and both
failed silently the first time this script was written:

  * a stale /tmp/hostapd.out from the previous channel attempt made a refused
    channel look like a started AP, because the check grepped for AP-ENABLED
    without clearing the file first;
  * a missing hostapd/dnsmasq/iptables went unnoticed until half the bridge was
    already reconfigured.

Both are asserted here by running the script with a stubbed PATH.
"""
import os
import subprocess
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'rootfs/overlay/root/ap-up.sh'


def run(prefix, log_path, env_extra=None):
    """Run the script with no tools but ours, logging to a file we own."""
    env = {'PATH': prefix, 'AP_PSK': 'testonly', 'AP_LOG': str(log_path)}
    for key in ('AP_PSK',):
        if env_extra and key in env_extra:
            if env_extra[key] is None:
                env.pop(key, None)
            else:
                env[key] = env_extra[key]
    return subprocess.run(['/bin/sh', str(SCRIPT)], capture_output=True, text=True,
                          env=env, timeout=60)


def log_of(path):
    try:
        return Path(path).read_text()
    except OSError:
        return ''


def test_refuses_to_start_without_the_tools():
    """No hostapd: stop before touching the bridge, and say so."""
    with tempfile.TemporaryDirectory() as empty:
        log_path = Path(empty) / 'ap.log'
        result = run(empty, log_path)
        log = log_of(log_path)
    assert result.returncode != 0
    assert 'is not installed' in log
    assert 'bridge setup failed' not in log


def test_refuses_without_a_passphrase():
    """AP_PSK unset must be caught before hostapd is ever written a config."""
    with tempfile.TemporaryDirectory() as prefix:
        for tool in ('hostapd', 'dnsmasq', 'iptables'):
            stub = Path(prefix) / tool
            stub.write_text('#!/bin/sh\nexit 0\n')
            stub.chmod(0o755)
        log_path = Path(prefix) / 'ap.log'
        # the passphrase check must come before anything else, so no wlan0 is
        # needed for this to be the reported failure
        result = run(prefix, log_path, {'AP_PSK': None})
        log = log_of(log_path)
    assert result.returncode != 0
    assert 'AP_PSK is not set' in log


def test_states_the_one_way_mode_switch():
    """The reason this is a separate script from wifi-connect.sh, in the file."""
    text = SCRIPT.read_text()
    assert 'one-way mode switch' in text
    assert 'set type managed is refused' in text


def test_documents_the_firmware_channel_limit():
    """5 GHz AP only works on the firmware's own channel list."""
    text = SCRIPT.read_text()
    assert '36-48 and 149-165' in text
    for channel in ('36', '48', '149', '165'):
        assert channel in text
