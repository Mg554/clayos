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
#   CLAYOS_ROOTFS_EXTRA_LOCALES  ar_AE.UTF-8 is GENERATED so that Debian's third-party
#                                apps can BE Arabic when a user's language says so. It is
#                                never made the system default: update-locale still says
#                                C.UTF-8, and forcing LC_ALL=ar_* on every user is exactly
#                                the wrong thing (an English-speaking parent would get an
#                                Arabic desktop). The app follows the USER's language;
#                                L3's gate hands the app the language of the CHILD whose
#                                Family policy it reads, which is the user's own choice.
#
# usage: l3-make-rootfs.sh <clone-dir> <staging-dir> <image>
set -euo pipefail
export LC_ALL=C

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

our_packages="clayos-base clayos-desktop clayos-desktop-config clayos-learn clayos-learn-hub clayos-family clayos-learn-apps"
export CLAYOS_ROOTFS_PACKAGES="$our_packages"
export CLAYOS_ROOTFS_SELFTEST="clayos-l3-selftest"
export CLAYOS_ROOTFS_FIXTURES="jq gettext"
export CLAYOS_ROOTFS_EXTRA_LOCALES="ar_AE.UTF-8"

exec "$here/c2-make-rootfs.sh" "$@"
