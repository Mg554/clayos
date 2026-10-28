#!/bin/bash
# l3-no-recommends-proof.sh — the note-18 three arms, BEFORE any boot: thonny is
# a Recommends again and a --no-install-recommends machine must stay sane.
#
#   arm A  clayos-learn-apps installs with --no-install-recommends: thonny is
#          NOT installed, the diversion EXISTS anyway (dpkg-divert is
#          registered by name; the diverted file need not be there), the
#          desktop id the package ships has TryExec=/usr/bin/thonny, and
#          /usr/bin/thonny does not exist.
#   arm B  thonny is installed afterwards: dpkg writes thonny's own desktop
#          file at the DIVERTED name (.clayos-orig), ours stays the desktop id.
#   arm C  clayos-learn-apps is purged: thonny's original desktop file is back
#          at its own name with Exec=/usr/bin/thonny, and no diversion for it
#          remains.
#
# The arms run inside the staged pre-boot rootfs (the bench), so the package
# state at the end is restored by a final normal install.
#
# usage: l3-no-recommends-proof.sh <main-repo> <bench-with-build-rootfs>
set -uo pipefail
export LC_ALL=C

repo=${1:?usage: l3-no-recommends-proof.sh <main-repo> <bench-with-build-rootfs>}
bench=${2:?usage: l3-no-recommends-proof.sh <main-repo> <bench-with-build-rootfs>}
[ -d "$repo/packages/clayos-learn-apps" ] || { printf 'no clayos-learn-apps in %s\n' "$repo"; exit 1; }
[ -d "$bench/build/rootfs/usr/bin" ] || { printf 'no staged rootfs under %s\n' "$bench"; exit 1; }

dockerfile_sha=$(sha256sum "$repo/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}

checks=0
fails=0
proof() { # name, rc
	checks=$((checks + 1))
	if [ "$2" -eq 0 ]; then
		printf '  OK    %s\n' "$1"
	else
		printf '  FAIL  %s\n' "$1"
		fails=$((fails + 1))
	fi
}
arm() { "$bench/scripts/in-build-env.sh" --root --image "$build_image" --repo "$bench" -- bash -c "$1"; }

# --- build the package WITHOUT dirtying the repo, then stage the .deb -------
# The source copy is made HOST-side (so no repo is dirtied and nothing
# container-root lands in a git tree); the build container binds the staging
# dir, and the .deb it writes there stays host-user-owned.
rm -rf /tmp/opencode/l3nr
mkdir -p /tmp/opencode/l3nr
cp -a "$repo/packages/clayos-learn-apps" /tmp/opencode/l3nr/build || exit 1
# shellcheck disable=SC2016
# reason: runs inside the build container, so "$..." must NOT expand on the host - deliberate (supervisor note 23)
"$bench/scripts/in-build-env.sh" --image "$build_image" --repo /tmp/opencode/l3nr -- bash -c \
	'cd /clayos/build && dpkg-buildpackage -us -uc -b >/tmp/nrbuild.log 2>&1; rc=$?; [ $rc -eq 0 ] || { echo BUILD-RC=$rc; tail -4 /tmp/nrbuild.log; exit $rc; }' \
	|| { printf 'the package did not build; see /tmp/opencode/l3nr for the tree\n'; exit 1; }
debs=(/tmp/opencode/l3nr/clayos-learn-apps_*.deb)
deb_host=${debs[0]:-}
[ -f "$deb_host" ] || { printf 'no .deb produced\n'; exit 1; }
cp "$deb_host" "$bench/build/rootfs/tmp/clayos-learn-apps.deb" || exit 1
arm 'ls -l /clayos/build/rootfs/tmp/clayos-learn-apps.deb'
proof "the built .deb is staged in the rootfs" $?

# --- reset: purge the package and thonny, so the arms start on nothing -------
arm 'chroot "/clayos/build/rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get update >/tmp/apt-update.log 2>&1; test $? -eq 0'
proof "reset: the rootfs's apt lists are current" $?
# (three attempts: a purge straight after the previous container's apt can
# trip dpkg's lock, and the proof's own evidence quotes this run)
# shellcheck disable=SC2016
# reason: runs inside the build container, so "$..." must NOT expand on the host - deliberate (supervisor note 23)
arm 'rc=9; for i in 1 2 3; do chroot "/clayos/build/rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get purge -y -q -q clayos-learn-apps thonny >/tmp/purge-reset.log 2>&1 && rc=0 && break; sleep 5; done; test $rc -eq 0 || tail -6 /tmp/purge-reset.log'
proof "reset: clayos-learn-apps and thonny purged" $?
arm 'chroot "/clayos/build/rootfs" /bin/sh -c "test ! -e /usr/share/applications/org.thonny.Thonny.desktop && test ! -e /usr/bin/thonny && test ! -e /usr/share/applications/org.thonny.Thonny.desktop.clayos-orig"'
proof "reset: no thonny, no desktop id, no .clayos-orig left" $?

# --- arm A: the no-recommends install ---------------------------------------
# shellcheck disable=SC2016
# reason: runs inside the build container, so "$..." must NOT expand on the host - deliberate (supervisor note 23)
arm 'chroot "/clayos/build/rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get install -y -q -q --no-install-recommends /tmp/clayos-learn-apps.deb >/tmp/arm-a.log 2>&1; rc=$?; test $rc -eq 0 || tail -6 /tmp/arm-a.log'
proof "arm A: clayos-learn-apps installs with --no-install-recommends" $?
arm 'chroot "/clayos/build/rootfs" /bin/sh -c "dpkg -s clayos-learn-apps >/dev/null 2>&1 && ! dpkg -s thonny >/dev/null 2>&1"'
proof "arm A: the package is installed (dpkg -s rc0), thonny is not (dpkg -s rc1)" $?
arm 'chroot "/clayos/build/rootfs" /usr/bin/env LC_ALL=C /usr/bin/dpkg-divert --list | grep -Fxq "diversion of /usr/share/applications/org.thonny.Thonny.desktop to /usr/share/applications/org.thonny.Thonny.desktop.clayos-orig by clayos-learn-apps"'
proof "arm A: dpkg-divert registered the diversion, file absent or not" $?
arm 'chroot "/clayos/build/rootfs" /bin/grep -q "^TryExec=/usr/bin/thonny$" /usr/share/applications/org.thonny.Thonny.desktop && chroot "/clayos/build/rootfs" /bin/readlink /usr/share/applications/org.thonny.Thonny.desktop | grep -qx "org.thonny.Thonny.desktop.clayos"'
proof "arm A: the desktop id is ours (a symlink) with TryExec=/usr/bin/thonny" $?

# --- arm B: thonny installs afterwards --------------------------------------
# shellcheck disable=SC2016
# reason: runs inside the build container, so "$..." must NOT expand on the host - deliberate (supervisor note 23)
arm 'chroot "/clayos/build/rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get install -y -q -q thonny >/tmp/arm-b.log 2>&1; rc=$?; test $rc -eq 0 || tail -6 /tmp/arm-b.log'
proof "arm B: thonny installs into the diverted tree" $?
arm 'chroot "/clayos/build/rootfs" /usr/bin/grep -q "^Exec=/usr/bin/thonny %F$" /usr/share/applications/org.thonny.Thonny.desktop.clayos-orig && chroot "/clayos/build/rootfs" /bin/readlink /usr/share/applications/org.thonny.Thonny.desktop | grep -qx "org.thonny.Thonny.desktop.clayos"'
proof "arm B: thonny's OWN desktop file landed at the diverted name; ours is still the desktop id" $?
arm 'chroot "/clayos/build/rootfs" /bin/ls -l /usr/share/applications/ | grep "org.thonny.Thonny.desktop" | tr -s " "'
proof "arm B: the two names, as ls reports them" $?

# --- arm C: the purge --------------------------------------------------------
arm 'chroot "/clayos/build/rootfs" /usr/bin/dpkg --purge --force-depends clayos-learn-apps >/tmp/arm-c.log 2>&1; test $? -eq 0'
proof "arm C: clayos-learn-apps purges" $?
arm 'chroot "/clayos/build/rootfs" /bin/sh -c "test ! -L /usr/share/applications/org.thonny.Thonny.desktop && grep -q \"^Exec=/usr/bin/thonny %F\$\" /usr/share/applications/org.thonny.Thonny.desktop"'
proof "arm C: thonny's original desktop file is back at its own name (not a symlink), Exec=/usr/bin/thonny %F" $?
arm 'chroot "/clayos/build/rootfs" /bin/sh -c "test ! -e /usr/share/applications/org.thonny.Thonny.desktop.clayos-orig && ! LC_ALL=C /usr/bin/dpkg-divert --list | grep -q \"org.thonny.Thonny.desktop\""'
proof "arm C: no diversion named thonny remains" $?

# --- restore the bench to product state -------------------------------------
# shellcheck disable=SC2016
# reason: runs inside the build container, so "$..." must NOT expand on the host - deliberate (supervisor note 23)
arm 'chroot "/clayos/build/rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get install -y -q -q /tmp/clayos-learn-apps.deb >/tmp/restore.log 2>&1; rc=$?; test $rc -eq 0 || tail -6 /tmp/restore.log'
proof "restore: clayos-learn-apps installed again (thonny comes with Recommends)" $?
arm 'chroot "/clayos/build/rootfs" /bin/sh -c "test -e /usr/bin/thonny && readlink /usr/share/applications/org.thonny.Thonny.desktop | grep -qx org.thonny.Thonny.desktop.clayos"'
proof "restore: the bench is product-shaped again (thonny in, diversion in)" $?
arm 'rm -f /clayos/build/rootfs/tmp/clayos-learn-apps.deb'
proof "the staged .deb copy is removed" $?
rm -rf /tmp/opencode/l3nr

printf 'proof summary: %d check(s), %d failed\n' "$checks" "$fails"
[ "$fails" -eq 0 ]
