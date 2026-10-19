#!/bin/bash
# clayos-net-diff.sh — did the network change in a way that means something?
#
#   clayos-net-diff.sh <before-snapshot> <after-snapshot>
#
# Exits 0 when the two normalised snapshots (clayos-net-snapshot.sh) are identical, 1 when
# they are not, printing the first 20 lines of the unified diff either way when they differ.
#
# The whole point is that it stays ABLE to fail:
#
#   * an address or route that appeared (a tap0, a tun0, a virbr0, a new default route) is a
#     difference, so it fails. The gate creates no network at all -- QEMU here has no -netdev,
#     no -nic and no user-mode networking to tap -- so any difference here is the gate
#     having changed the host, or the host having changed under it, and both deserve to be
#     reported rather than averaged away;
#   * the lease countdown, veth pairs and the user's Docker bridge routes are already gone
#     from the snapshot, so they cannot cause a failure. That is the difference between
#     "cannot fail" and "fails only for the right reasons".
#
# The unit test is scripts/c2-net-check-test.sh, and the GATE RUNS IT: a comparison that has
# only ever been seen to fail for a countdown is not known to work.
set -uo pipefail
export LC_ALL=C

before=${1:?usage: clayos-net-diff.sh <before> <after>}
after=${2:?usage: clayos-net-diff.sh <before> <after>}

if [ ! -r "$before" ] || [ ! -r "$after" ]; then
	printf 'cannot read %s or %s\n' "$before" "$after" >&2
	exit 2
fi

if diff -u "$before" "$after" >/dev/null 2>&1; then
	exit 0
fi

printf 'the host network differs between the two snapshots:\n'
diff -u "$before" "$after" 2>&1 | head -20
exit 1