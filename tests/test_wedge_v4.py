"""Scenario tests for wedge-watch v4 (2026-12-14 reboot-blocked wedge).

v3 detected the wedge and ran reboot -f, but the machine never
rebooted.  These tests pin the v4 remedy chain (reboot -f -> sysrq-b
-> force-enable + sysrq-b, all bounded), the second AP-frozen trigger
with its idle-station false-positive guard, and the sipa-D exclusion.
Everything runs against a fake /proc and fake reboot/sysrq files; no
test may reboot anything.
"""
import os
import pathlib
import subprocess
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
OVERLAY = ROOT / 'rootfs' / 'overlay'
WEDGE = OVERLAY / 'root' / 'wedge-watch.sh'


def _fake(tmp, *, station=True, drop=5, d_procs=()):
    proc = tmp / 'proc'
    (proc / 'net').mkdir(parents=True)
    (proc / 'net' / 'dev').write_text(
        ' wlan0: 1000 100 0 0 0 0 0 0 2000 200 0 %d 0 0 0 0\n' % drop)
    arp = 'IP address HW type Flags HW address Mask Device\n'
    if station:
        arp += '192.168.7.101 0x1 0x2 aa:bb:cc:dd:ee:ff * wlan0\n'
    (proc / 'net' / 'arp').write_text(arp)
    (proc / 'loadavg').write_text('5.00 4.00 3.00 1/100 999\n')
    (proc / 'meminfo').write_text('MemTotal: 1000 kB\n')
    (proc / 'uptime').write_text('5000.00 4000.00\n')
    for pid, comm, state in d_procs:
        d = proc / str(pid)
        d.mkdir()
        (d / 'comm').write_text(comm + '\n')
        (d / 'stat').write_text(f'{pid} ({comm}) {state} 1 2 3\n')
        (d / 'wchan').write_text('rtnl_lock')
        (d / 'stack').write_text('[<0>] rtnl_lock+0x10\n')
    return proc


def _env(tmp, proc, **extra):
    reboot = tmp / 'reboot'
    if not reboot.exists():
        reboot.write_text('#!/bin/sh\necho fake-reboot "$@"\n')
        reboot.chmod(0o755)
    env = dict(os.environ)
    env.update(
        WEDGE_LIB_ONLY='1',
        WEDGE_PROC=str(proc),
        WEDGE_LOG=str(tmp / 'wedge.log'),
        WEDGE_CAPTURE=str(tmp / 'capture.log'),
        WEDGE_SYSRQ_CTL=str(tmp / 'sysrq-ctl'),
        WEDGE_SYSRQ_TRIGGER=str(tmp / 'sysrq-trigger'),
        WEDGE_REBOOT_CMD=str(reboot),
        WEDGE_REBOOT_WAIT='1',
    )
    env.update(extra)
    return env


def _run(tmp, proc, script, timeout=30, **extra):
    env = _env(tmp, proc, **extra)
    r = subprocess.run(['sh', '-c', f'. "{WEDGE}"\n' + script],
                       env=env, capture_output=True, text=True,
                       timeout=timeout)
    assert r.returncode == 0, r.stderr
    return r.stdout


def test_reboot_blocked_escalates_to_sysrq(tmp_path):
    """reboot -f runs but the box stays up: sysrq-b must follow."""
    proc = _fake(tmp_path)
    (tmp_path / 'sysrq-ctl').write_text('1\n')
    _run(tmp_path, proc, 'do_reboot\n')
    log = (tmp_path / 'wedge.log').read_text()
    assert log.index('reboot -f') < log.index('sysrq b')
    assert 'fake-reboot -f' in log
    assert (tmp_path / 'sysrq-trigger').read_text().strip() == 'b'


def test_sysrq_disabled_is_enabled_before_trigger(tmp_path):
    proc = _fake(tmp_path)
    (tmp_path / 'sysrq-ctl').write_text('0\n')
    _run(tmp_path, proc, 'do_reboot\n')
    assert (tmp_path / 'sysrq-ctl').read_text().strip() == '1'
    assert (tmp_path / 'sysrq-trigger').read_text().strip() == 'b'
    log = (tmp_path / 'wedge.log').read_text()
    assert 'enabling sysrq (ctl was 0)' in log


def test_hanging_reboot_does_not_block_escalation(tmp_path):
    """A reboot that blocks forever is killed; sysrq still fires."""
    proc = _fake(tmp_path)
    (tmp_path / 'sysrq-ctl').write_text('1\n')
    reboot = tmp_path / 'reboot'
    reboot.write_text('#!/bin/sh\nsleep 60\n')
    reboot.chmod(0o755)
    start = time.time()
    _run(tmp_path, proc, 'do_reboot\n', timeout=30)
    # 3 waits of 1 s plus overhead, nowhere near the 60 s hang.
    assert time.time() - start < 15
    assert (tmp_path / 'sysrq-trigger').read_text().strip() == 'b'


def _ap_script(tmp, drops):
    lines = []
    for drop in drops:
        lines.append(
            "printf ' wlan0: 1000 100 0 0 0 0 0 0 2000 200 0 %d 0 0 0 0\\n'"
            " > \"$WEDGE_PROC/net/dev\"" % drop)
        lines.append('ap_sample; echo "ap_bad=$AP_BAD"')
    return '\n'.join(lines) + '\n'


def test_ap_frozen_with_station_and_rising_drop_triggers(tmp_path):
    proc = _fake(tmp_path, station=True)
    out = _run(tmp_path, proc, _ap_script(tmp_path, [5, 35, 65, 95]))
    assert out.splitlines() == ['ap_bad=0', 'ap_bad=1',
                                'ap_bad=2', 'ap_bad=3']


def test_ap_frozen_without_station_does_not_trigger(tmp_path):
    proc = _fake(tmp_path, station=False)
    out = _run(tmp_path, proc, _ap_script(tmp_path, [5, 35, 65, 95]))
    assert set(out.splitlines()) == {'ap_bad=0'}


def test_ap_idle_station_flat_drop_does_not_trigger(tmp_path):
    """Associated but idle: counters frozen, nothing dropped."""
    proc = _fake(tmp_path, station=True)
    out = _run(tmp_path, proc, _ap_script(tmp_path, [5, 5, 5, 5]))
    assert set(out.splitlines()) == {'ap_bad=0'}


def test_ap_traffic_moving_resets(tmp_path):
    proc = _fake(tmp_path, station=True)
    script = _ap_script(tmp_path, [5, 35]) + (
        "printf ' wlan0: 2000 200 0 0 0 0 0 0 4000 400 0 65 0 0 0 0\\n'"
        " > \"$WEDGE_PROC/net/dev\"\n"
        'ap_sample; echo "ap_bad=$AP_BAD"\n')
    out = _run(tmp_path, proc, script)
    assert out.splitlines() == ['ap_bad=0', 'ap_bad=1', 'ap_bad=0']


def test_sipa_d_state_not_counted(tmp_path):
    proc = _fake(tmp_path, d_procs=[(100, 'sipa-thread', 'D'),
                                    (101, 'sipa-rx', 'D'),
                                    (102, 'sipa-tx', 'D'),
                                    (103, 'hostapd', 'S')])
    out = _run(tmp_path, proc, 'echo "dcount=$(dcount)"\n')
    assert 'dcount=0' in out


def test_main_loop_confirms_and_escalates(tmp_path):
    """Full loop: D=3/load=5 for 3 samples -> capture -> sysrq-b."""
    proc = _fake(tmp_path, d_procs=[(100, 'iw', 'D'),
                                    (101, 'hostapd', 'D'),
                                    (102, 'netifd', 'D')])
    (tmp_path / 'sysrq-ctl').write_text('1\n')
    env = _env(tmp_path, proc, WEDGE_LIB_ONLY='0', WEDGE_POLL='1',
               WEDGE_GRACE='0', WEDGE_CMD_TIMEOUT='5')
    try:
        subprocess.run(['sh', str(WEDGE)], env=env,
                       capture_output=True, text=True, timeout=15)
        raise AssertionError('wedge loop exited on its own')
    except subprocess.TimeoutExpired:
        pass
    log = (tmp_path / 'wedge.log').read_text()
    assert 'wedge-watch v4 start' in log
    assert 'WEDGE confirmed' in log
    assert (tmp_path / 'sysrq-trigger').read_text().strip() == 'b'
    assert 'wedge capture confirmed' in \
        (tmp_path / 'capture.log').read_text()


def test_no_rtnl_commands_and_bounded_helpers():
    s = WEDGE.read_text()
    for line in s.splitlines():
        stripped = line.strip()
        assert not stripped.startswith(('ip ', 'iw ', 'ip\t', 'iw\t')), line
    assert 'setsid' in s and 'kill -9 -' in s
    assert '/proc/sysrq-trigger' in s
    assert '/proc/sys/kernel/sysrq' in s
    assert 'wedge-watch v4 start' in s
