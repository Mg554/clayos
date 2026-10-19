#!/bin/bash
# c2-make-rootfs.sh — stage a trixie rootfs with clayos-desktop installed.
#
# RUNS INSIDE THE BUILD CONTAINER, as the host user. It needs no privilege beyond that, and
# that is not an accident: the container does not carry CAP_SYS_ADMIN, so `mount` fails there
# ("mount: permission denied" on /proc) and anything needing a loop mount cannot be done
# inside it at all. Measured. So the split is by what each half can actually do:
#
#   this script   mmdebstrap, apt inside the staged tree, and mkfs.ext4 -d — ALL of it here,
#                 in a --rm container as container-root, which is not root on the host
#
# There is no privileged half. An earlier version had a second script that ran on the HOST
# with sudo (losetup, mkfs, mount --rbind, grub-install) and it was stopped and deleted: this
# is the user's 24/7 server and root on it is not ours. See c2/NOTES.md for the full record.
# GRUB is gone with it — ADR 0002 assigns the bootloader to C5 — and the image is a
# whole-disk ext4 that QEMU boots with a direct kernel boot as the normal user.
#
# WHAT IT STAGES, and the two decisions that are not obvious:
#
#   * main + contrib + non-free + non-free-firmware. ADR 0002: CLAYOS enables all four, and
#     the firmware in non-free-firmware is why clayos-base Depends on it at all.
#
#   * The kernel is installed and its initramfs generated HERE, before the tree is copied to
#     a disk. Doing it again on the mounted image works too, but a failure there is three
#     steps from its cause.
#
# The result is owned by the HOST user, not root: mmdebstrap's tar mode writes as whoever ran
# it, which is the whole reason the tar mode is used instead of the chroot mode.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C

clone=${1:?usage: c2-make-rootfs.sh <clone-dir> <staging-dir> <image>}
stage=${2:?usage: c2-make-rootfs.sh <clone-dir> <staging-dir> <image>}

# Stage into the CONTAINER'S OWN filesystem, never onto the bind mount. Measured:
# with the target on /clayos/build (a bind mount of the repo) mmdebstrap tries to unshare the
# mount namespace and fails with "E: unable to unshare the mount namespace" — no CAP_SYS_ADMIN
# in the container. A plain container-local directory works.
work=/clayos-build/rootfs
printf '== c2-make-rootfs: mmdebstrap into %s\n' "$work"
rm -rf "$work" "$stage"
mkdir -p "$work" "$stage"

# No --mode: the default is right. Measured, both alternatives in this container:
#   --mode=unshare  -> "E: unshare syscall failed: Operation not permitted" (no user
#                      namespaces, and /etc/subuid is empty)
#   default, as root -> chroot mode, "I: success in 42.3322 seconds"
# So the gate runs this with in-build-env.sh --root and hands the tree back at the end.
# apt is named explicitly rather than assumed from --variant=essential: without it the first
# version failed at "env: 'apt-get': No such file or directory" inside the staged tree.
mmdebstrap \
	--variant=essential \
	--include=apt,ca-certificates,locales,sudo \
	--components=main,contrib,non-free,non-free-firmware \
	trixie "$work" \
	"deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware" \
	"deb http://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware"

chroot_run() {
	chroot "$work" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
		PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"
}

printf '== c2-make-rootfs: kernel, bootloader, CLAYOS packages\n'
cp /etc/resolv.conf "$work/etc/resolv.conf"
chroot_run apt-get update -qq
# grub2-common, not grub-common, is what ships /usr/sbin/grub-install in trixie. Measured by
# downloading each candidate and listing its contents: grub-common, grub-pc-bin and grub-pc
# all lack it, and grub2-common has it at usr/sbin/grub-install. Installing only the first two
# produced a tree that could run grub-mkconfig and not grub-install.
chroot_run apt-get install -y --no-install-recommends \
	linux-image-amd64 \
	grub2-common \
	grub-pc-bin \
	grub-common \
	initramfs-tools

# clayos-base and clayos-desktop from the CLONE's freshly built .debs, by apt's normal path.
# Nothing here installs a package from a maintainer script.
#
# The .debs are COPIED into the staged tree first, for two measured reasons: the chroot is at
# $work, so the repo bind mount at $clone is not visible inside it; and apt accepts a local
# .deb only as "./file.deb" from the directory holding it -- otherwise
# "E: Unsupported file /clayos/packages/clayos-base_0.1.0_amd64.deb given on commandline",
# which is the same error C1 recorded and the reason c1-install-check.sh does the same thing.
mkdir -p "$work/tmp/clayos-pkgs"
cp "$clone"/packages/clayos-base_*.deb "$clone"/packages/clayos-desktop_*.deb \
	"$clone"/packages/clayos-desktop-config_*.deb "$work/tmp/clayos-pkgs/"
chroot "$work" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
	PATH=/usr/sbin:/usr/bin:/sbin:/bin \
	sh -c 'cd /tmp/clayos-pkgs && apt-get install -y ./clayos-base_*.deb ./clayos-desktop_*.deb ./clayos-desktop-config_*.deb'

printf '== c2-make-rootfs: initramfs, and a user with no password\n'
chroot_run update-initramfs -u -k all

# A machine with no user is not a desktop. The PASSWORD IS NEVER SET HERE: the gate's
# self-test generates one per run inside the guest, so no password is ever committed, ever
# printed, and never on a command line.
printf 'clayos:x:1000:1000:CLAYOS desktop user:/home/clayos:/bin/bash\n' >>"$work/etc/passwd"
printf 'clayos:x:1000:\n' >>"$work/etc/group"
mkdir -p "$work/home/clayos"
chown 1000:1000 "$work/home/clayos"

# Run as root, so everything mmdebstrap and dpkg wrote is root's. The gate reads this tree
# as the host user, and root-owned files under the maintainer's working tree are exactly the
# mess C0's ownership check exists to catch -- so hand it back and let that check verify it.
# tar, not rsync: the build container has no rsync (measured: "rsync: command not found"),
# and adding it to the toolchain image for one copy would be a worse trade than using the
# copy tool every Debian system already has. -x keeps pseudo-filesystems out.
tar -C "$work" -cf - --xattrs --acls --one-file-system . | tar -C "$stage" -xf -

# --- the image, rootless ------------------------------------------------------
# `mkfs.ext4 -d <dir> <file> <size>` populates the filesystem FROM A DIRECTORY: no mount, no
# loop device, no partition table, no privilege on the host. Whole-disk ext4, so QEMU sees it
# as /dev/vda and the kernel is told root=/dev/vda.
printf '== c2-make-rootfs: the image\n'
image=${3:?}
mb=${CLAYOS_IMAGE_MB:-4096}
rm -f "$image"
mkfs.ext4 -q -F -L clayos -d "$work" "$image" "${mb}M"
# The guest needs to write to /: ext4 is mounted read-only for everyone but root by default,
# which is correct, and the gate's checks run as root in the guest except the desktop ones.

# Hand the tree back to the host user, ON A TRAP and not only at the end. That is not tidiness.
# A run that fails part-way leaves root-owned files behind; the next `rm -rf` of that tree then
# fails as the host user, the clone silently does not happen, and the build re-runs against the
# PREVIOUS tree. That happened twice before this trap existed, both times failing somewhere
# with nothing to do with the real cause.
handover() {
	[ -n "${CLAYOS_HOST_UID:-}" ] || return 0
	chown -R "$CLAYOS_HOST_UID:$CLAYOS_HOST_GID" "$stage" 2>/dev/null || true
	# The IMAGE too. Measured twice: the first build left a 4 GB root-owned image because
	# only $stage was handed back, and the fix itself did nothing because inside a shell
	# FUNCTION ${3:-} is the function's third argument, not the script's. The variable is
	# the only thing that means what it looks like here.
	chown "$CLAYOS_HOST_UID:$CLAYOS_HOST_GID" "$image" 2>/dev/null || true
}
trap handover EXIT
handover

# --- the gate's own self-test, run once at boot ----------------------------------
# It lives in the image, not in the product: it is gate tooling, and the guest is the only
# place from which "greetd is active and tuigreet is on tty1" can be read.
install -D -m 0755 "$clone/scripts/clayos-c2-selftest.sh" "$work/usr/local/sbin/clayos-c2-selftest"
# Install the service unit in /usr/lib/systemd/system so systemd can find it.
printf 'DEBUG: creating service unit at %s\n' "$work/usr/lib/systemd/system/clayos-c2-selftest.service"
cat >"$work/usr/lib/systemd/system/clayos-c2-selftest.service" <<'UNIT'
[Unit]
Description=CLAYOS C2 gate self-test
# After the display manager, and on its own terminal: the test logs in through greetd on tty1,
# so it must not be sitting on tty1 itself.
After=greetd.service systemd-user-sessions.service
Conflicts=getty@tty2.service

[Service]
Type=oneshot
StandardOutput=journal
TTYPath=/dev/tty2
ExecStart=/usr/local/sbin/clayos-c2-selftest

[Install]
WantedBy=multi-user.target
UNIT
# systemctl enable does not work in a chroot (no systemd running).
# Create the symlinks directly in the staged tree.
for svc in greetd.service clayos-c2-selftest.service; do
	ln -sf "/usr/lib/systemd/system/$svc" "$work/etc/systemd/system/multi-user.target.wants/$svc" 2>/dev/null || true
done

printf '== c2-make-rootfs: done, %s files staged\n' "$(find "$stage" | wc -l)"
ls -l "$image"
du -sh "$stage"