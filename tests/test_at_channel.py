"""AT channel locking/pairing + wedge capture scenario tests (2026-12-14).

Two writers shared atd.cmd/atd.log unlocked: cp3status fired 3 commands
back-to-back and grepped the cumulative log tail (stale/foreign replies),
and its SFUN sequence could land mid-dial. at-lib.sh serializes with a
mkdir lock (flock applet unconfirmed on the image) and pairs each reply
to its own fresh log window with an echo check. These tests run the real
shell lib against a fake atd2; wedge capture runs against a fake /proc.
"""
import os
import pathlib
import subprocess
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
OVERLAY = ROOT / "rootfs/overlay"
AT_LIB = OVERLAY / "root/at-lib.sh"


class FakeAtd(threading.Thread):
    """Watches atd.cmd like atd2: appends echo + reply lines to atd.log.

    rules: substring -> (delay_s, [reply lines]) or None for silence.
    echo_cmd overrides the echoed command (foreign-echo scenario).
    """

    def __init__(self, cmd_file, log_file, rules, echo_cmd=None):
        super().__init__(daemon=True)
        self.cmd_file, self.log_file, self.rules = cmd_file, log_file, rules
        self.echo_cmd = echo_cmd
        self.stop_flag = False
        self.seen = []

    def run(self):
        last = None
        while not self.stop_flag:
            try:
                st = self.cmd_file.stat()
                cur = (self.cmd_file.read_text().strip(), st.st_mtime_ns)
            except FileNotFoundError:
                cur = ("", 0)
            if cur[0] and cur != last:
                last = cur
                cmd = cur[0]
                self.seen.append(cmd)
                for key, rule in self.rules.items():
                    if key in cmd:
                        if rule is None:
                            break
                        delay, lines = rule
                        time.sleep(delay)
                        with open(self.log_file, "a") as f:
                            f.write(f"[999] >> {self.echo_cmd or cmd}\n")
                            for line in lines:
                                f.write(line + "\n")
                            f.write("OK\n")
                        break
            time.sleep(0.02)


def sh_env(tmp):
    env = dict(os.environ)
    env.update(ATD_CMD=str(tmp / "atd.cmd"), ATD_LOG=str(tmp / "atd.log"),
               AT_LOCK=str(tmp / "atd.lock.d"))
    return env


def run_sh(tmp, body, timeout=30):
    script = f'. "{AT_LIB}"\n{body}\n'
    return subprocess.run(["sh", "-c", script], env=sh_env(tmp),
                          capture_output=True, text=True, timeout=timeout)


def setup_tmp(tmp, stale=""):
    (tmp / "atd.cmd").write_text("")
    (tmp / "atd.log").write_text(stale)
    return tmp


def test_query_returns_fresh_reply_not_stale(tmp_path):
    setup_tmp(tmp_path, stale="[1] >> AT+CESQ\n+CESQ: 99,99,255,255,255,255,255,255,255\nOK\n")
    fake = FakeAtd(tmp_path / "atd.cmd", tmp_path / "atd.log",
                   {"CESQ": (0.2, ["+CESQ: 63,99,255,255,255,255,42,30,20"])})
    fake.start()
    try:
        r = run_sh(tmp_path, "at_query 'AT+CESQ' '+CESQ:' 3 5")
    finally:
        fake.stop_flag = True
    assert r.returncode == 0, r.stderr
    assert ",42,30,20" in r.stdout and "99,99" not in r.stdout


def test_query_silence_returns_empty_not_stale(tmp_path):
    setup_tmp(tmp_path, stale="+CESQ: 99,99,255,255,255,255,255,255,255\nOK\n")
    fake = FakeAtd(tmp_path / "atd.cmd", tmp_path / "atd.log", {"CESQ": None})
    fake.start()
    try:
        r = run_sh(tmp_path, "at_query 'AT+CESQ' '+CESQ:' 2 5; echo rc=$?")
    finally:
        fake.stop_flag = True
    assert "+CESQ" not in r.stdout  # stale line must not leak through


def test_query_foreign_echo_rejected(tmp_path):
    setup_tmp(tmp_path)
    fake = FakeAtd(tmp_path / "atd.cmd", tmp_path / "atd.log",
                   {"CESQ": (0.2, ["+CESQ: 63,99,255,255,255,255,42,30,20"])},
                   echo_cmd="AT+CGACT=1,1")
    fake.start()
    try:
        r = run_sh(tmp_path, "at_query 'AT+CESQ' '+CESQ:' 3 5; echo rc=$?")
    finally:
        fake.stop_flag = True
    assert "+CESQ" not in r.stdout and "rc=1" in r.stdout


def test_lock_timeout_writes_nothing(tmp_path):
    setup_tmp(tmp_path)
    lock = tmp_path / "atd.lock.d"
    lock.mkdir()
    (lock / "owner").write_text(str(os.getpid()))  # alive owner (this test)
    (lock / "born").write_text(str(int(time.time())))
    t0 = time.time()
    r = run_sh(tmp_path, "at_txn 'AT+CESQ' 2 1; echo rc=$?")
    assert time.time() - t0 < 4
    assert "rc=1" in r.stdout
    assert (tmp_path / "atd.cmd").read_text() == ""  # nothing queued


def test_dead_owner_lock_stolen(tmp_path):
    setup_tmp(tmp_path)
    dead = 999999
    if pathlib.Path(f"/proc/{dead}").exists():
        return
    lock = tmp_path / "atd.lock.d"
    lock.mkdir()
    (lock / "owner").write_text(str(dead))
    (lock / "born").write_text(str(int(time.time())))
    fake = FakeAtd(tmp_path / "atd.cmd", tmp_path / "atd.log",
                   {"CESQ": (0.1, ["+CESQ: 1,2,3,4,5,6,7,8,9"])})
    fake.start()
    try:
        r = run_sh(tmp_path, "at_query 'AT+CESQ' '+CESQ:' 3 5")
    finally:
        fake.stop_flag = True
    assert "+CESQ: 1,2,3" in r.stdout
    assert not lock.exists()  # released after txn


def test_concurrent_writers_serialized(tmp_path):
    setup_tmp(tmp_path)
    fake = FakeAtd(tmp_path / "atd.cmd", tmp_path / "atd.log", {
        "CESQ": (1.2, ["+CESQ: 63,99,255,255,255,255,42,30,20"]),
        "COPS": (1.2, ["+COPS: 0,0,\"CHINA MOBILE\",11"]),
    })
    fake.start()
    procs = [
        subprocess.Popen(["sh", "-c", f'. "{AT_LIB}"; at_query \'AT+CESQ\' \'+CESQ:\' 5 10'],
                         env=sh_env(tmp_path), stdout=subprocess.PIPE, text=True),
        subprocess.Popen(["sh", "-c", f'. "{AT_LIB}"; at_query \'AT+COPS?\' \'+COPS:\' 5 10'],
                         env=sh_env(tmp_path), stdout=subprocess.PIPE, text=True),
    ]
    try:
        outs = [p.communicate(timeout=30)[0] for p in procs]
    finally:
        fake.stop_flag = True
    assert "+CESQ:" in outs[0] and "+COPS:" in outs[1]
    # Log windows must not interleave: each echo is followed by its reply
    # and OK before the next echo appears.
    lines = (tmp_path / "atd.log").read_text().splitlines()
    echoes = [i for i, l in enumerate(lines) if ">>" in l]
    assert len(echoes) == 2
    first_block = lines[echoes[0]:echoes[1]]
    assert any(l == "OK" for l in first_block)


def test_outer_lock_reentrant_and_held(tmp_path):
    setup_tmp(tmp_path)
    fake = FakeAtd(tmp_path / "atd.cmd", tmp_path / "atd.log",
                   {"CESQ": (0.1, ["+CESQ: 1,2,3,4,5,6,7,8,9"])})
    fake.start()
    try:
        r = run_sh(tmp_path, """
at_lock_acquire 5 || exit 9
out=$(at_query 'AT+CESQ' '+CESQ:' 3 0)
echo "reply=$out"
[ -d "$AT_LOCK" ] && echo still-held
at_lock_release
[ -d "$AT_LOCK" ] || echo released
""")
    finally:
        fake.stop_flag = True
    assert "reply=+CESQ:" in r.stdout
    assert "still-held" in r.stdout and "released" in r.stdout


def test_no_direct_atd_writes_outside_lib():
    cp3 = (OVERLAY / "usr/libexec/rpcd/cp3status").read_text()
    assert "> /root/atd.cmd" not in cp3
    assert "grep '+CESQ:' /root/atd.log" not in cp3
    assert "at_query" in cp3 and "setsid sh -c" in cp3
    data = (OVERLAY / "root/5g-data.sh").read_text()
    assert "pdp_up_locked" in data and "at-lib.sh" in data
    # radio_reset and pdp_up hold the lock across their sequences
    assert data.count("at_lock_acquire 60") >= 2
    lib = AT_LIB.read_text()
    assert "mkdir \"$AT_LOCK\"" in lib and "flock" not in lib.replace(
        "The flock applet is NOT", "")


def _fake_proc(tmp, lock_stat=False):
    proc = tmp / "proc"
    def mkproc(pid, comm, state, wchan="rtnl_lock", stack="[<0>] rtnl_lock+0x10"):
        d = proc / str(pid)
        (d / "task" / str(pid)).mkdir(parents=True)
        (d / "comm").write_text(comm + "\n")
        (d / "stat").write_text(f"{pid} ({comm}) {state} 1 2 3\n")
        (d / "wchan").write_text(wchan)
        (d / "stack").write_text(stack + "\n")
        t = d / "task" / str(pid)
        (t / "comm").write_text(comm + "\n")
        (t / "stat").write_text(f"{pid} ({comm}) {state} 1 2 3\n")
        (t / "wchan").write_text(wchan)
        (t / "stack").write_text(stack + "\n")
        return d
    hostapd = mkproc(100, "hostapd", "S")
    worker = hostapd / "task" / "101"
    worker.mkdir()
    (worker / "comm").write_text("hostapd-worker\n")
    (worker / "stat").write_text("101 (hostapd-worker) D 1 2 3\n")
    (worker / "wchan").write_text("wcn_tx_wait")
    (worker / "stack").write_text("[<0>] wcn_tx+0x20\n")
    mkproc(200, "iw", "D")
    mkproc(300, "sipa-thread", "D")
    mkproc(400, "sleep", "S")
    (proc / "net").mkdir()
    (proc / "net/dev").write_text(" wlan0: 123 4 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n")
    (proc / "loadavg").write_text("3.50 3.00 2.00 1/100 999\n")
    (proc / "meminfo").write_text("MemTotal: 1000 kB\nMemFree: 100 kB\n")
    if lock_stat:
        (proc / "lock_stat").write_text("rtnl_mutex: 10 20 30\n")
    bindir = tmp / "bin"
    bindir.mkdir()
    dmesg = bindir / "dmesg"
    dmesg.write_text("#!/bin/sh\necho 'wcn: beacon tx frozen'\n")
    dmesg.chmod(0o755)
    return proc, bindir


def _run_capture(tmp, proc, bindir):
    env = dict(os.environ)
    env.update(WEDGE_LIB_ONLY="1", WEDGE_PROC=str(proc),
               WEDGE_CAPTURE=str(tmp / "capture.log"),
               WEDGE_LOG=str(tmp / "wedge.log"),
               PATH=f"{bindir}:{env['PATH']}")
    script = f'. "{OVERLAY}/root/wedge-watch.sh"\necho "dcount=$(dcount)"\ncapture early 700 3\n'
    r = subprocess.run(["sh", "-c", script], env=env,
                       capture_output=True, text=True, timeout=30)
    assert r.returncode == 0, r.stderr
    return r.stdout, (tmp / "capture.log").read_text()


def test_wedge_capture_early_snapshot(tmp_path):
    proc, bindir = _fake_proc(tmp_path)
    out, cap = _run_capture(tmp_path, proc, bindir)
    assert "dcount=1" in out  # iw only; sipa-* excluded, hostapd is S
    assert "wedge capture early" in cap
    assert "lock_stat: unavailable" in cap
    assert "hostapd state=S wchan=rtnl_lock" in cap
    assert "hostapd-worker" in cap and "wcn_tx" in cap  # thread stack
    assert "iw state=D" in cap
    assert "wlan0:" in cap and "beacon tx frozen" in cap
    assert "sleep state" not in cap  # non-suspect S process skipped


def test_wedge_capture_lock_stat_when_present(tmp_path):
    proc, bindir = _fake_proc(tmp_path, lock_stat=True)
    _, cap = _run_capture(tmp_path, proc, bindir)
    assert "lock_stat (rtnl)" in cap and "rtnl_mutex:" in cap


def test_wedge_early_capture_wired():
    s = (OVERLAY / "root/wedge-watch.sh").read_text()
    assert 'capture_bounded early' in s and '"$bad" -eq 1' in s
    assert 'capture_bounded confirmed' in s
    # capture must never take RTNL itself
    for line in s.splitlines():
        stripped = line.strip()
        assert not stripped.startswith(("ip ", "iw ", "ip\t", "iw\t")), line
