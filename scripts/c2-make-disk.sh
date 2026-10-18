#!/bin/bash
# c2-make-disk.sh — turn a staged rootfs into a bootable disk image.
#
# RUNS ON THE HOST WITH SUDO, and only here. The build container has no CAP_SYS_ADMIN, so a
# loop mount inside it fails outright — measured — and this half of the job genuinely needs
# privilege. It installs NOTHING on the host: losetup, mkfs, mount and grub-install all act
# on the image file under build/, and the chroots are chroots of that image.
#
# WHAT IT PRODUCES, and why a disk and not an ISO: an ISO is C5's deliverable, and C2 needs a
# machine it can mutate, reboot and log into. GRUB in MBR mode is the shortest honest path to
# that. Firmware-interface coverage — UEFI and legacy BIOS, Secure Boot via shim-signed — is
# ADR 0002's C5 gate check under OVMF and SeaBIOS, not this script's job, and claiming it here
# would be a gate saying something it did not measure.
set -euo pipefail
export LC_ALL=C

stage=${1:?usage: sudo c2-make-disk.sh <staging-dir> <image> <root-password>}
image=${2:?usage: sudo c2-make-disk.sh <staging-dir> <image> <root-password>}
size_mb=${CLAYOS_IMAGE_MB:-6144}

mnt=$(mktemp -d /tmp/clayos-c2-disk.XXXXXX)
cleanup() {
	umount -R "$mnt" 2>/dev/null || true
	for d in ${loop:-}; do losetup -d "$d" 2>/dev/null || true; done
	rmdir "$mnt" 2>/dev/null || true
}
trap cleanup EXIT

printf '== c2-make-disk: the disk\n'
rm -f "$image"
truncate -s "${size_mb}M" "$image"
sfdisk "$image" >/dev/null <<'DISK'
label: dos
unit: sectors

start=2048, size=4096, type=83, bootable
start=6144, type=83
DISK

loop=$(losetup --find --show --partscan "$image")
part="${loop}p2"
printf 'loop %s, root %s\n' "$loop" "$part"

mkfs.ext4 -q -F -L clayos "$part"
mount "$part" "$mnt"

# rsync and not cp -a: it is the only one of the two that does not try to copy /proc and /dev
# and silently lose a device node when it does.
rsync -aHAX --delete --one-file-system --exclude=/proc --exclude=/sys --exclude=/dev --exclude=/run \
	"$stage"/ "$mnt"/

for d in proc sys dev run; do
	mkdir -p "$mnt/$d"
	mount --rbind "/$d" "$mnt/$d"
	mount --make-rslave "$mnt/$d" 2>/dev/null || true
done

printf '== c2-make-disk: GRUB, and the initramfs inside the image\n'
chroot "$mnt" grub-install --target=i386-pc --recheck "$loop"
chroot "$mnt" update-initramfs -u -k all
chroot "$mnt" update-grub

printf '== c2-make-disk: done\n'
ls -l "$image"
du -h "$image"