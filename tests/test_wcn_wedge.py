"""Static TDD assertions for the WCN wedge root-cause patches.

The wedge (wifi reload / D-state accumulation, 2026-12-13) was three
layers: teardown synchronously waiting firmware under rtnl, an
unbounded cmd_lock, and assert recovery racing vif teardown/free.
These tests pin the four patches that address each layer so a future
patch refresh cannot silently drop them.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WCN = ROOT / 'devices' / 'common' / 'wcn'


def patch(name):
    return (WCN / name).read_text()


def test_all_four_patches_registered_in_order():
    wcn_py = (WCN / 'wcn.py').read_text()
    names = ['wcn-teardown-async.patch',
             'wcn-cmdlock-interruptible.patch',
             'wcn-vif-lifetime.patch',
             'wcn-restart-serialize.patch']
    positions = [wcn_py.index(n) for n in names]
    assert positions == sorted(positions)
    # appended after the original 21, never interleaved
    assert wcn_py.index('wcn-skip-addba.patch') < positions[0]
    for n in names:
        assert (WCN / n).exists()


def test_teardown_no_flush_no_assert_short_close():
    p = patch('wcn-teardown-async.patch')
    assert '-	flush_work(&priv->work);' in p
    assert 'sc2355_send_cmd_recv_rsp(priv, msg, NULL, NULL, 500)' in p
    assert '-			sc2355_assert_cmd(priv, cmd_id, CMD_RSP_TIMEOUT_ERROR);' in p
    # uninit must clear state even when close fails
    assert 'close failed, clearing state' in p
    assert '-		return -EIO;' in p


def test_cmdlock_bounded_and_interruptible():
    p = patch('wcn-cmdlock-interruptible.patch')
    assert '-	mutex_lock(&cmd->cmd_lock);' in p
    assert 'mutex_trylock(&cmd->cmd_lock)' in p
    assert 'CMD_LOCK_WAIT_MS' in p
    assert 'signal_pending(current)' in p
    assert 'return -EBUSY;' in p
    assert 'return -EINTR;' in p


def test_vif_ref_timeout_never_frees():
    p = patch('wcn-vif-lifetime.patch')
    assert 'static int iface_deinit_vif' in p
    assert 'return -EBUSY;' in p
    assert 'leaking vif' in p
    # free only on successful deinit
    assert 'if (!iface_deinit_vif(vif))\n+\t\tkfree(vif);' in p
    assert 'if (!iface_deinit_vif(vif))\n+\t\tfree_netdev(ndev);' in p
    # wait outlasts the bounded cmd_lock wait
    assert 'msecs_to_jiffies(16000)' in p


def test_restart_serialized_and_vif_snapshot():
    p = patch('wcn-restart-serialize.patch')
    assert 'struct mutex restart_lock;' in p
    assert 'mutex_lock(&hif->restart_lock);' in p
    assert 'sprd_hif_restart_fw_locked' in p
    assert 'mutex_init(&hif->restart_lock);' in p
    # reopen snapshot under list_lock with refs, no unlocked walk
    assert '-	list_for_each_entry_safe(vif, tmp_vif, &priv->vif_list, vif_node) {' in p
    assert 'vif->ref++;' in p
    assert 'sprd_put_vif(vif);' in p

def test_no_ap_sta_iftype_flip():
    p = patch('wcn-no-iftype-flip.patch')
    assert 'wcn-no-iftype-flip.patch' in (WCN / 'wcn.py').read_text()
    assert 'old_type == NL80211_IFTYPE_AP' in p
    assert 'return -EBUSY;' in p
    assert 'cfg80211_unhold_bss' in p


def test_circuit_breaker_window_exceeds_restart_cycle():
    p = patch('wcn-assert-circuit-breaker.patch')
    assert 'WCN_RESTART_MIN_GAP_MS\t120000' in p
    assert chr(9)+'20000'+chr(9) not in p
    # downstream patch context regenerated against the new window
    assert '120000' in patch('wcn-restart-serialize.patch')


def test_hardening_registered_last():
    wcn_py = (WCN / 'wcn.py').read_text()
    assert wcn_py.index('wcn-ap-peer-stats.patch') < \
        wcn_py.index('wcn-hardening.patch')
    assert (WCN / 'wcn-hardening.patch').exists()


def test_restart_lock_bounded_wait():
    p = patch('wcn-hardening.patch')
    assert 'mutex_trylock(&hif->restart_lock)' in p
    assert 'WCN_RESTART_LOCK_WAIT_MS\t90000' in p
    assert '-\tmutex_lock(&hif->restart_lock);' in p


def test_blocked_cmd_fails_not_fake_success():
    p = patch('wcn-hardening.patch')
    assert 'blocked cmd after close' in p
    assert 'ret = -EBUSY;' in p
    assert 'ret = cmdevt_lock_cmd(cmd, hif);' in p
    assert 'cmd_blocked_count' in p


def test_ghost_peer_cleanup_and_dump_filter():
    p = patch('wcn-hardening.patch')
    assert 'sprd_hif_clear_peers' in p
    assert 'sprd_hif_clear_peers(hif, -1, NULL)' in p
    assert 'assoc_jiffies' in p
    assert 'peer_cleared_count' in p


def test_vif_ref_drain_and_underflow():
    p = patch('wcn-hardening.patch')
    assert 'msecs_to_jiffies(40000)' in p
    assert 'ref underflow' in p


def test_beacon_half_open_guard():
    p = patch('wcn-hardening.patch')
    assert 'vif not open' in p
    assert 'beacon not applied' in p


def test_halfopen_xmit_registered_after_hardening():
    wcn_py = (WCN / 'wcn.py').read_text()
    assert wcn_py.index('wcn-hardening.patch') < \
        wcn_py.index('wcn-halfopen-xmit.patch')
    assert (WCN / 'wcn-halfopen-xmit.patch').exists()


def test_halfopen_xmit_silent_counted_drop():
    p = patch('wcn-halfopen-xmit.patch')
    # error 697 printk gone, drop counted for wedge-watch v4
    assert 'printk_ratelimited("%s, %d, error! should not send' in p
    assert '+' + chr(9)*2 + 'ndev->stats.tx_dropped++;' in p
    added = [l for l in p.splitlines() if l.startswith('+')]
    assert not any('should not send' in l for l in added)


def test_iface_open_fails_visibly_on_init_fw_error():
    p = patch('wcn-halfopen-xmit.patch')
    assert 'init_fw failed %d, failing open' in p
    assert 'sprd_iface_set_power(hif, false);'  in p
    assert 'return ret;' in p
    assert 'if (!ret && vif->wdev.iftype == NL80211_IFTYPE_AP)' in p


def test_stale_open_bit_reopened_not_fake_opened():
    p = patch('wcn-halfopen-xmit.patch')
    assert 'stale OPEN with mode NONE, reopening' in p
    assert 'already opened' in p
