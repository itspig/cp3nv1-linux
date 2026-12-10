#!/bin/sh
# Build a busybox-based diagnostic initramfs cpio.gz.
# Requires busybox-static (provides /bin/busybox), cpio, gzip.
set -eu
: "${OUT:?set OUT to an output directory}"
WS=${GITHUB_WORKSPACE:-$(pwd)}
SRC="$WS/devices/cp3nv1/initramfs"
ROOT=$(mktemp -d)
mkdir -p "$ROOT/bin" "$ROOT/proc" "$ROOT/sys" "$ROOT/dev" "$ROOT/tmp"
cp /bin/busybox "$ROOT/bin/busybox"
cp "$SRC/init" "$ROOT/init"
chmod +x "$ROOT/init"
( cd "$ROOT" && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 ) > "$OUT/initramfs.cpio.gz"
echo "initramfs: $OUT/initramfs.cpio.gz ($(wc -c < "$OUT/initramfs.cpio.gz") bytes)"
