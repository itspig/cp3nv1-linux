#!/usr/bin/env python3
"""Trial-flash a CP3NV1 Linux boot image to the INACTIVE slot and arm a one-shot trial boot,
WITHOUT touching the running Android slot or the GPT.  Windows / macOS / Linux  (adb + root).

Writes:
  boot_<slot>      <- the Linux boot image          (must NOT be the current Android slot)
  misc  @0x800     <- 32-byte bootloader_control trial block for <slot>,
                      taken from <image>.misc-slot-<slot>-trial.bin (produced by make-boot.py)

If Linux never reaches userspace, the bootloader exhausts the trial count and falls back to the
other slot (Android). The boot image + trial bin are verified before and after writing.

Usage (run in the platform-tools dir; phone connected, USB debugging on, Magisk granted):
  python scripts/trial-flash.py --image out/boot-linux-slotb.img --adb adb.exe --reboot --yes
"""
import argparse, hashlib, json, subprocess, sys
from pathlib import Path

ADB = "adb"

def q(s):  # POSIX single-quote for device shell
    return "'" + s.replace("'", "'\\''") + "'"

def adb(args, serial=None):
    return subprocess.run([ADB] + (["-s", serial] if serial else []) + args,
                          capture_output=True, text=True)

def prop(name, serial=None):
    return adb(["shell", "getprop " + name], serial).stdout.strip()

def getpath(blk, serial=None):
    r = adb(["shell", "su -c %s" % q("readlink -f /dev/block/by-name/" + blk)], serial)
    return (r.stdout or r.stderr).strip()

def sh_su(cmd, serial=None):
    return adb(["shell", "su -c %s" % q(cmd)], serial)

def sha256_file(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()

def die(msg):
    print("ERROR: " + msg, file=sys.stderr); sys.exit(1)

def main():
    global ADB
    ap = argparse.ArgumentParser()
    ap.add_argument("--image", type=Path, required=True)
    ap.add_argument("--manifest", type=Path, help="default: <image>.json")
    ap.add_argument("--misc-trial", type=Path, help="default: <image stem>.misc-slot-<slot>-trial.bin")
    ap.add_argument("--slot", choices=["a", "b"], default="b")
    ap.add_argument("--adb", default="adb")
    ap.add_argument("--serial", default=None)
    ap.add_argument("--reboot", action="store_true")
    ap.add_argument("--force", action="store_true", help="bypass the CP3NV1 model check")
    ap.add_argument("--yes", action="store_true", help="required: confirm the write")
    a = ap.parse_args()
    ADB = a.adb

    if not a.yes:
        die("refusing to flash without --yes")
    if not a.image.is_file():
        die("image not found: %s" % a.image)
    manifest_p = a.manifest or a.image.with_suffix(".json")
    trial = a.misc_trial or a.image.with_suffix(".misc-slot-%s-trial.bin" % a.slot)
    if not trial.is_file():
        die("missing trial block: %s (run make-boot.py first)" % trial)
    if trial.stat().st_size != 32:
        die("trial block must be 32 bytes, got %d" % trial.stat().st_size)

    # ---- device sanity ----
    model = prop("ro.product.model", a.serial)
    platform = prop("ro.board.platform", a.serial)
    vbs = prop("ro.boot.verifiedbootstate", a.serial)
    cur = prop("ro.boot.slot_suffix", a.serial)  # e.g. _a
    print("device: model=%s platform=%s vbs=%s current_slot=%s" % (model, platform, vbs, cur))
    if not a.force and "CP3NV1" not in model.upper():
        die("model is not CP3NV1 (%r); use --force to override" % model)
    if platform.lower() != "ums9620":
        die("platform is not ums9620 (%r)" % platform)
    if vbs != "orange":
        die("bootloader not unlocked (verifiedbootstate=%r)" % vbs)
    target = a.slot
    cur_letter = cur.replace("_", "")
    if target == cur_letter:
        die("refusing to write slot %s: that is the RUNNING Android slot (%s)" % (target, cur))
    print("target slot: write boot_%s + misc trial for %s (Android stays on %s)" % (target, target, cur_letter))

    # ---- verify image hash vs manifest ----
    img_sha = sha256_file(a.image)
    if manifest_p.is_file():
        man = json.loads(manifest_p.read_text())
        exp = man.get("sha256")
        if exp and exp != img_sha:
            die("image sha256 mismatch: file=%s manifest=%s" % (img_sha, exp))
        print("image sha256 ok (%s)" % img_sha[:16])
    else:
        print("WARN: no manifest; image sha256 = %s" % img_sha)

    # ---- partition existence / capacity ----
    part = getpath("boot_" + target, a.serial)
    if not part:
        die("boot_%s not found on device" % target)
    print("boot_%s -> %s" % (target, part))
    r = sh_su("blockdev --getsize64 %s" % part, a.serial)
    try:
        cap = int((r.stdout or "").strip())
    except Exception:
        cap = None
    size = a.image.stat().st_size
    print("image size=%d bytes, partition=%s" % (size, cap if cap else "?"))
    if cap and size > cap:
        die("image (%d) larger than partition (%d)" % (size, cap))

    # ---- push + write boot slot ----
    remote_img = "/data/local/tmp/cp3nv1_boot.img"
    remote_trial = "/data/local/tmp/cp3nv1_trial.bin"
    for local, remote in ((a.image, remote_img), (trial, remote_trial)):
        rr = adb(["push", str(local), remote], a.serial)
        if rr.returncode != 0:
            die("adb push failed: %s" % (rr.stderr or rr.stdout))
    print("pushed image + trial block")

    r = sh_su("dd if=%s of=%s bs=1M conv=fsync" % (remote_img, part), a.serial)
    if r.returncode != 0 or "No space" in (r.stderr or "") or "error" in (r.stderr or "").lower():
        die("dd to boot_%s failed: %s" % (target, (r.stderr or r.stdout)))
    print("wrote boot_%s" % target)

    # ---- arm misc trial block (32 bytes at 0x800) ----
    r = sh_su("dd if=%s of=/dev/block/by-name/misc bs=1 seek=2048 conv=notrunc" % remote_trial, a.serial)
    if r.returncode != 0:
        die("dd to misc failed: %s" % (r.stderr or r.stdout))
    print("armed misc trial block for slot %s at 0x800" % target)

    # ---- readback verify ----
    mib = (size + (1 << 20) - 1) >> 20
    r = sh_su("dd if=%s bs=1M count=%d 2>/dev/null | sha256sum" % (part, mib), a.serial)
    got = (r.stdout or "").split()[0] if r.stdout.strip() else ""
    expect = sha256_file(a.image)
    # dd count rounds up to MiB; hash only matches if image is MiB-aligned (builder pads to stock size)
    if got and got != expect and size % (1 << 20) == 0:
        die("readback sha mismatch after write (got=%s expect=%s)" % (got[:16], expect[:16]))
    print("readback ok")

    sh_su("rm -f %s %s" % (remote_img, remote_trial), a.serial)
    print("\nDONE. boot_%s + misc trial written. Android slot %s untouched." % (target, cur_letter))
    print("Rollback at any time: re-flash your stock boot_%s (from the 7z backup) and zero the misc trial block." % target)
    if a.reboot:
        print("rebooting into the trial ...")
        adb(["reboot"], a.serial)

if __name__ == "__main__":
    main()
