#!/bin/bash
# l3-make-rootfs.sh — the L3 image, built by C2's builder.
#
# IT IS NOT A FORK. There is ONE image builder in this project,
# scripts/c2-make-rootfs.sh, and this script is its L3 configuration. A second copy of the
# builder would be a second mmdebstrap, a second apt and a second mkfs.ext4 to read,
# measure and trust, and the two would drift.
#
# What L3 changes about the image:
#
#   CLAYOS_ROOTFS_PACKAGES       the learning profile, the hub, the Family app AND the
#                                curated learning apps (clayos-learn-apps) are installed.
#                                The Recommends of clayos-learn-apps (thonny, marble, kiwix)
#                                come with it, so the gate measures what a real install gets.
#   CLAYOS_ROOTFS_SELFTEST       the L3 self-test runs in the guest instead of C2's.
#   CLAYOS_ROOTFS_FIXTURES       jq (to read sway's window tree), gettext (the Arabic
#                                coverage measure) and curl... curl is NOT wanted here:
#                                the network check runs the request as the CHILD with
#                                python3, which is in the image anyway. gettext stays.
#                                gir1.2-atspi-2.0 is the Python binding the Arabic-UI
#                                check reads the accessibility tree with; the bus itself
#                                (at-spi2-core) is already part of the product. r5:
#                                "Namespace Atspi not available".
# usage: l3-make-rootfs.sh <clone-dir> <staging-dir> <image>
set -euo pipefail
export LC_ALL=C

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

our_packages="clayos-base clayos-desktop clayos-desktop-config clayos-learn clayos-learn-hub clayos-family clayos-learn-apps"
export CLAYOS_ROOTFS_PACKAGES="$our_packages"
export CLAYOS_ROOTFS_SELFTEST="clayos-l3-selftest"
export CLAYOS_ROOTFS_FIXTURES="jq gettext gir1.2-atspi-2.0"

exec "$here/c2-make-rootfs.sh" "$@"
