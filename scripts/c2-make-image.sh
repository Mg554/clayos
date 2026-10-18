#!/bin/bash
# c2-make-image.sh — build a bootable trixie amd64 disk image with clayos-desktop installed.
#
# RUNS INSIDE THE BUILD CONTAINER (see in-build-env.sh). It is the project's toolchain, not
# the host: mmdebstrap, dpkg, grub-install and qemu-img all come from the container, so the
# maintainer's server never grows a package for this.
#
# ARGUMENTS: <clone-dir> <output-image>
#   <clone-dir> is a clean clone whose packages/ has already been built with dpkg-buildpackage.
#   <output-image> is the raw disk to create.
#
# WHAT IT BUILDS, and the two decisions that are not obvious:
#
#   * A PARTITIONED RAW DISK with GRUB for BIOS, not an ISO and not a live-build. live-build
#     produces an ISO, and an ISO is the C5 deliverable; C2 needs a disk the guest can be
#     mutated on and rebooted from, and GRUB in MBR mode is the shortest honest path to a
#     machine that actually boots and logs in. Firmware-interface coverage (UEFI + legacy,
#     Secure Boot) is ADR 0002's C5 gate check, with OVMF and SeaBIOS — not this script's.
#
#   * The kernel is installed and an initramfs is generated BEFORE the tree is copied onto
#     the disk. Chrooting into the mounted image to run update-initramfs works too, but it
#     needs the image mounted at the path the kernel knows, and a failure there is a failure
#     three steps from its cause. Building in the staging tree first means the thing that
#     fails is the thing that was run.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C

clone=${1:?usage: c2-make-image.sh <clone-dir> <output-image>}
image=${2:?usage: c2-make-image.sh <clone-dir> <output-image>}

rootfs=/clayos-build/rootfs
mnt=/clayos-build/mnt
size_mb=${CLAYOS_IMAGE_MB:-6144}

printf '== c2-make-image: staging a trixie rootfs with mmdebstrap\n'
rm -rf "$rootfs" "$mnt" "${image}"
mkdir -p /clayos-build

# main + contrib + non-free + non-free-firmware. ADR 0002: CLAYOS enables all four, and the
# firmware in non-free-firmware is the reason clayos-base Depends on it.
mmdebstrap \
	--variant=essential \
	--components=main,contrib,non-free,non-free-firmware \
	--include=ca-certificates,systemd-sysv,apt-utils,locales,sudo \
	trixie "$rootfs" \
	"deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware" \
	"deb http://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware"

# The archive is mounted inside the container's own mount namespace; unmount it before the
# chroot so /proc, /sys and /dev can be mounted there without fighting it.
umount -l "$rootfs/dev/pts" 2>/dev/null || true
umount -l "$rootfs/proc/bus" 2>/dev/null || true
umount "$rootfs" 2>/dev/null || true

chroot_run() {
	chroot "$rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"
}

printf '== c2-make-image: kernel, bootloader and the CLAYOS packages\n'
cp /etc/resolv.conf "$rootfs/etc/resolv.conf"
mount -t proc proc "$rootfs/proc"
mount --bind /dev "$rootfs/dev"
mount --bind /dev/pts "$rootfs/dev/pts"
mount -t sysfs sys "$rootfs/sys"

# linux-image-amd64 is the kernel; there is no CLAYOS kernel and there is not going to be
# one. grub-pc installs to the MBR of a BIOS machine. live-boot is what turns the image off
# at the end of the self-test instead of waiting for a human.
chroot_run apt-get update -qq
chroot_run apt-get install -y --no-install-recommends \
	linux-image-amd64 \
	grub-pc \
	grub-common \
	live-boot \
	initramfs-tools

# clayos-desktop and everything it pulls, from the CLONE's freshly built .debs. `apt-get
# install` on local files is apt's normal path — nothing here installs anything from a
# maintainer script, which is a rule the C1 notes earned the hard way.
chroot_run apt-get install -y "$clone"/packages/clayos-base_*.deb "$clone"/packages/clayos-desktop_*.deb

# A machine with no getty password and no user is not a desktop. This creates the user; its
# PASSWORD IS NEVER SET HERE. The gate's self-test generates one per run inside the guest, so
# no password is ever committed, ever printed, and never on a command line.
printf 'clayos:x:1000:1000:CLAYOS desktop user:/home/clayos:/bin/bash\n' >>"$rootfs/etc/passwd"
printf 'clayos:x:1000:\n' >>"$rootfs/etc/group"
chroot_run mkdir -p /home/clayos
chroot_run chown 1000:1000 /home/clayos

printf '== c2-make-image: initramfs and GRUB in the staging tree\n'
chroot_run update-initramfs -u -k all
chroot_run grub-install --recheck /dev/null 2>/dev/null || true

printf '== c2-make-image: the disk\n'
truncate -s "${size_mb}M" "$image"
sfdisk "$image" >/dev/null <<'DISK'
label: dos
unit: sectors

start=2048, size=4096, type=83, bootable
start=6144, type=83
DISK

loop=$(losetup --find --show --partscan "$image")
printf 'loop device %s\n' "$loop"
part="${loop}p2"

mkfs.ext4 -q -F -L clayos "$part"
mkdir -p "$mnt"
mount "$part" "$mnt"

# rsync, not cp -a: it is the only one of the two that does not try to copy the /proc and
# /dev we just mounted, and it does not silently lose a device node when it does.
rsync -aHAX --delete --one-file-system --exclude=/proc --exclude=/sys --exclude=/dev --exclude=/run \
	"$rootfs"/ "$mnt"/

mkdir -p "$mnt"/proc "$mnt"/sys "$mnt"/dev "$mnt"/run
chroot "$mnt" grub-install --target=i386-pc --recheck "$loop"
chroot "$mnt" update-grub

umount "$mnt"
losetup -d "$loop"
umount -l "$rootfs/proc" 2>/dev/null || true
umount -l "$rootfs/dev/pts" 2>/dev/null || true
umount -l "$rootfs/dev" 2>/dev/null || true
umount -l "$rootfs/sys" 2>/dev/null || true

printf '== c2-make-image: done\n'
ls -l "$image"