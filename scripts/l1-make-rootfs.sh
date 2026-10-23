#!/bin/bash
# l1-make-rootfs.sh — the L1 image, built by C2's builder.
#
# IT IS NOT A FORK. There is ONE image builder in this project,
# scripts/c2-make-rootfs.sh, and this script is its L1 configuration: four variables and
# a call. A second copy of the builder would be a second mmdebstrap, a second apt and a
# second mkfs.ext4 to read, measure and trust, and the two would drift.
#
# What L1 changes about the image:
#
#   CLAYOS_ROOTFS_PACKAGES      the learning profile and the hub are installed too:
#                               clayos-learn and clayos-learn-hub.
#   CLAYOS_ROOTFS_SELFTEST      the L1 self-test runs in the guest instead of C2's.
#   CLAYOS_ROOTFS_FIXTURES      jq (to read sway's window tree) and gettext (for
#                               msgfmt, which measures the Arabic catalogue). L1's image
#                               does NOT carry C2's access point, hostapd and dnsmasq: it
#                               has no Wi-Fi test to run.
#   CLAYOS_ROOTFS_EXTRA_SCRIPTS  the helper that reads the hub's own layout dump.
#
# usage: l1-make-rootfs.sh <clone-dir> <staging-dir> <image>
set -euo pipefail
export LC_ALL=C

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

#   CLAYOS_ROOTFS_PACKAGES      the learning profile, the hub and the app catalogue are
#                               installed too: clayos-learn, clayos-learn-apps and
#                               clayos-learn-hub. The catalogue is a package of its OWN
#                               and clayos-learn Depends on it -- measured: "clayos-learn
#                               : Depends: clayos-learn-apps but it is not installable"
#                               failed L1.1 while the build skipped the package the
#                               dependency names; the closure takes what it Depends on,
#                               not a hand-picked shorter list.
export CLAYOS_ROOTFS_PACKAGES="clayos-base clayos-desktop clayos-desktop-config clayos-learn clayos-learn-apps clayos-learn-hub clayos-family"
export CLAYOS_ROOTFS_SELFTEST="clayos-l1-selftest"
export CLAYOS_ROOTFS_FIXTURES="jq gettext"
export CLAYOS_ROOTFS_EXTRA_SCRIPTS="l1-dump-check.py"

# THE IMAGE IS THE SIZE OF WHAT IT CARRIES, measured: the staged tree with the app
# catalogue in it is 5.4 GB (GCompris's data alone is hundreds of MB), and c2's 4096 MB
# default died in mkfs.ext4 with "__populate_fs: Could not allocate block ... 200toonie
# _desc_ru.ogg". 8192 MB with calc at the time of the failure (5470 MB tree; ext4 needs the
# tree plus its journal, inodes and a margin for the guest's own writes).
export CLAYOS_IMAGE_MB=8192

exec "$here/c2-make-rootfs.sh" "$@"
