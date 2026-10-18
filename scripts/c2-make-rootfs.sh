#!/bin/bash
# c2-make-rootfs.sh — stage a trixie rootfs with clayos-desktop installed.
#
# RUNS INSIDE THE BUILD CONTAINER, as the host user. It needs no privilege beyond that, and
# that is not an accident: the container does not carry CAP_SYS_ADMIN, so `mount` fails there
# ("mount: permission denied" on /proc) and anything needing a loop mount cannot be done
# inside it at all. Measured. So the split is by what each half can actually do:
#
#   this script   mmdebstrap, and apt INSIDE the staged tree — no mounts of its own
#   c2-make-disk.sh  partition, loop-mount, GRUB — privileged, run on the host with sudo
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

clone=${1:?usage: c2-make-rootfs.sh <clone-dir> <staging-dir>}
stage=${2:?usage: c2-make-rootfs.sh <clone-dir> <staging-dir>}

printf '== c2-make-rootfs: mmdebstrap, tar mode (no privilege needed)\n'
rm -rf "$stage"
mkdir -p "$stage"

mmdebstrap \
	--mode=unshare \
	--variant=essential \
	--components=main,contrib,non-free,non-free-firmware \
	trixie "$stage" \
	"deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware" \
	"deb http://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware"

chroot_run() {
	chroot "$stage" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
		PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"
}

printf '== c2-make-rootfs: kernel, bootloader, CLAYOS packages\n'
cp /etc/resolv.conf "$stage/etc/resolv.conf"
chroot_run apt-get update -qq
chroot_run apt-get install -y --no-install-recommends \
	linux-image-amd64 \
	grub-pc-bin \
	grub-common \
	initramfs-tools

# clayos-base and clayos-desktop from the CLONE's freshly built .debs, by apt's normal path.
# Nothing here installs a package from a maintainer script.
chroot_run apt-get install -y \
	"$clone"/packages/clayos-base_*.deb \
	"$clone"/packages/clayos-desktop_*.deb

printf '== c2-make-rootfs: initramfs, and a user with no password\n'
chroot_run update-initramfs -u -k all

# A machine with no user is not a desktop. The PASSWORD IS NEVER SET HERE: the gate's
# self-test generates one per run inside the guest, so no password is ever committed, ever
# printed, and never on a command line.
printf 'clayos:x:1000:1000:CLAYOS desktop user:/home/clayos:/bin/bash\n' >>"$stage/etc/passwd"
printf 'clayos:x:1000:\n' >>"$stage/etc/group"
mkdir -p "$stage/home/clayos"
chown 1000:1000 "$stage/home/clayos"

printf '== c2-make-rootfs: done, %s files staged\n' "$(find "$stage" | wc -l)"
du -sh "$stage"