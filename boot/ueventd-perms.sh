#!/bin/sh
# No-op placeholder for mu300 build-boot-image.py's --ueventd-perms.
# (mu300's real one applies Android SELinux labels to /dev nodes for its Modem chroot;
#  CP3NV1's diagnostic/OpenWrt rootfs does not need this. Kept empty so the builder runs.)
exit 0
