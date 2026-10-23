#!/bin/bash
# l2-make-rootfs.sh — the L2 image, built by C2's builder.
#
# IT IS NOT A FORK. There is ONE image builder in this project,
# scripts/c2-make-rootfs.sh, and this script is its L2 configuration: a few variables and a
# call. A second copy of the builder would be a second mmdebstrap, a second apt and a
# second mkfs.ext4 to read, measure and trust, and the two would drift.
#
# What L2 changes about the image:
#
#   CLAYOS_ROOTFS_PACKAGES      the learning profile, the hub and the family app are
#                               installed too: clayos-learn, clayos-learn-hub and
#                               clayos-family.
#   CLAYOS_ROOTFS_SELFTEST      the L2 self-test runs in the guest instead of L1's.
#   CLAYOS_ROOTFS_FIXTURES      the tools the L2 self-test needs: PackageKit's client
#                               (pkcon), the ACL tools (setfacl, getfacl) and the
#                               firewall tools (nft). These are NOT product
#                               dependencies of clayos-family in the sense of what a
#                               user needs: nft and acl ARE dependencies (the helper
#                               uses them), and pkcon is here so that the gate can
#                               MEASURE the PackageKit decision instead of assuming
#                               it.
#   CLAYOS_ROOTFS_EXTRA_BINARIES  l2-pamcheck, the program that asks PAM about an
#                               account the way a login on a console asks, and
#                               l2-pamsession, the program that opens a REAL logind
#                               session for an account through PAM. Both are
#                               COMPILED in the build container, which has a
#                               compiler, so that a compiler does not have to be in
#                               the image.
#   CLAYOS_ROOTFS_EXTRA_SCRIPTS  nothing extra: the L2 self-test carries its own
#                               test host.
#
# usage: l2-make-rootfs.sh <clone-dir> <staging-dir> <image>
set -euo pipefail
export LC_ALL=C

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

# The catalogue is a package of its OWN and clayos-learn Depends on it -- the same
# finding the L1 gate measured first ("clayos-learn : Depends: clayos-learn-apps
# but it is not installable"); the closure takes what it Depends on.
export CLAYOS_ROOTFS_PACKAGES="clayos-base clayos-desktop clayos-desktop-config clayos-learn clayos-learn-apps clayos-learn-hub clayos-family"
export CLAYOS_ROOTFS_SELFTEST="clayos-l2-selftest"
export CLAYOS_ROOTFS_FIXTURES="jq gettext acl nftables packagekit iproute2"
export CLAYOS_ROOTFS_EXTRA_BINARIES="l2-pamcheck l2-pamsession"
export CLAYOS_ROOTFS_EXTRA_SCRIPTS=""

exec "$here/c2-make-rootfs.sh" "$@"
