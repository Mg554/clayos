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

# WHICH CLAYOS PACKAGES GO INTO THE IMAGE, and WHICH SELF-TEST RUNS IN IT.
#
# This script is the ONE image builder, and it is shared: C2's gate and L1's gate both
# build their image here, so there is one mmdebstrap, one apt and one mkfs.ext4 to read,
# measure and trust. It is NOT forked per milestone — a second copy of this file would
# be a second thing that can be wrong.
#
# The two variables below are the whole difference between the two milestones:
#
#   CLAYOS_ROOTFS_PACKAGES  the packages to build and install, by their directory name
#                           under packages/. The default is C2's three.
#   CLAYOS_ROOTFS_SELFTEST  the self-test script in scripts/ to install into the image,
#                           without the .sh suffix. The default is C2's.
#   CLAYOS_ROOTFS_FIXTURES  the extra TOOLS the self-test needs in the guest. The default
#                           is C2's list; L1's is its own, so L1's image does not carry an
#                           access point it will never use.
#   CLAYOS_ROOTFS_EXTRA_SCRIPTS  extra helper scripts from scripts/ to install into
#                           /usr/local/sbin in the guest. The default is empty.
#   CLAYOS_ROOTFS_EXTRA_BINARIES  extra helpers that have to be COMPILED, from
#                           scripts/<name>.c into /usr/local/sbin/<name> in the
#                           guest. They are built HERE, in the build container,
#                           which has a compiler, so that a compiler does not
#                           have to be in the image. The default is empty.
#
# Everything else - the kernel, the locale, the greeter, the PAM check, the image itself -
# is the same for both, and that is the point.
rootfs_packages=${CLAYOS_ROOTFS_PACKAGES:-clayos-base clayos-desktop clayos-desktop-config}
selftest=${CLAYOS_ROOTFS_SELFTEST:-clayos-c2-selftest}
rootfs_fixtures=${CLAYOS_ROOTFS_FIXTURES:-jq hostapd dnsmasq iproute2 iputils-ping iw libnotify-bin}
extra_scripts=${CLAYOS_ROOTFS_EXTRA_SCRIPTS:-}
# Helpers that have to be COMPILED, for a milestone that needs one in the
# guest. The default is empty, so C2's image is exactly what it was.
extra_binaries=${CLAYOS_ROOTFS_EXTRA_BINARIES:-}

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

# THE CHROOT'S /dev/pts, AND apt's USE OF A PSEUDO-TERMINAL.
#
# mmdebstrap's chroot mode does NOT mount a devpts, so the chroot's
# /dev/pts is an EMPTY DIRECTORY: there is no ptmx in it and no
# pseudo-terminal can be opened inside it. Measured, inside such a
# chroot:
#
#     OSError: out of pty devices
#
# apt opens a pseudo-terminal for its LOG, and so it fails:
#
#     E: Can not write log (Is /dev/pts mounted?) - posix_openpt (19: No such device)
#
# and the whole build fails, during "Preconfiguring packages", with a
# message that says nothing about the tree. It is not a defect of the
# tree: the same packages install the moment apt is told not to use a
# pseudo-terminal.
#
# So apt is told: Dpkg::Use-Pty=false. dpkg then runs the maintainer
# scripts with their standard input and output on pipes, which is what
# they get in a build anyway.
#
# WHY NOT MOUNT A devpts INSTEAD: the container does not carry
# CAP_SYS_ADMIN, so `mount` fails there -- which is the whole reason
# this project has no privileged half (see the note at the top of this
# file). A ptmx CHARACTER DEVICE in the chroot's /dev/pts is not
# enough either: measured, a chroot with a ptmx and no devpts still
# cannot open a pseudo-terminal, because the kernel allocates the
# pseudo-terminals in the devpts INSTANCE and there is none.
chroot_run() {
	chroot "$work" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
		PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"
}

# apt, in the chroot, without the pseudo-terminal it cannot have.
chroot_apt() {
	chroot_run apt-get -o Dpkg::Use-Pty=false "$@"
}

printf '== c2-make-rootfs: kernel, bootloader, CLAYOS packages\n'
cp /etc/resolv.conf "$work/etc/resolv.conf"
chroot_apt update -qq
# grub2-common, not grub-common, is what ships /usr/sbin/grub-install in trixie. Measured by
# downloading each candidate and listing its contents: grub-common, grub-pc-bin and grub-pc
# all lack it, and grub2-common has it at usr/sbin/grub-install. Installing only the first two
# produced a tree that could run grub-mkconfig and not grub-install.
chroot_apt install -y --no-install-recommends \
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
#
# WHICH PACKAGES is CLAYOS_ROOTFS_PACKAGES, and the list is built from the files that are
# actually there: a package named in the list with no .deb beside it is a BUILD ERROR here,
# not a package that is quietly missing from the image.
mkdir -p "$work/tmp/clayos-pkgs"
debs=""
for p in $rootfs_packages; do
	found=""
	for f in "$clone"/packages/"${p}"_*.deb; do
		[ -f "$f" ] || continue
		found=1
		cp "$f" "$work/tmp/clayos-pkgs/"
		debs="$debs ./$(basename "$f")"
	done
	if [ -z "$found" ]; then
		printf 'ERROR: no .deb for %s in %s/packages — the image would be missing it\n' \
			"$p" "$clone" >&2
		exit 1
	fi
done
# shellcheck disable=SC2086
# The word splitting is wanted here: $debs is a LIST of ./file.deb arguments for apt.
chroot "$work" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
	PATH=/usr/sbin:/usr/bin:/sbin:/bin \
	sh -c "cd /tmp/clayos-pkgs && apt-get -o Dpkg::Use-Pty=false install -y $debs"

# TEST FIXTURES for the gate's self-test. None of these is a clayos-* package dependency:
# they are in the IMAGE because the self-test runs inside the guest and needs them.
#   jq       - parses sway's JSON (supervisor hint C2-11)
#   hostapd  - the AP for the end-to-end Wi-Fi test (prompt-c2.md check 5)
#   dnsmasq  - the DHCP server for the same test
#   iproute2 - `ip netns`, `ip addr`: the network namespace the AP lives in
#   iputils-ping - pinging the AP
#
# WHICH FIXTURES is CLAYOS_ROOTFS_FIXTURES, so a milestone that needs its own tools does
# not carry the other milestone's.
# shellcheck disable=SC2086
# The word splitting is wanted here: this is a LIST of package names for apt.
chroot "$work" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
	PATH=/usr/sbin:/usr/bin:/sbin:/bin \
	apt-get -o Dpkg::Use-Pty=false install -y --no-install-recommends $rootfs_fixtures

# THE RECOMMENDS ARE NOT OPTIONAL. clayos-desktop RECOMMENDS wpasupplicant, and
# NetworkManager's Wi-Fi support is a D-Bus plugin that talks to wpa_supplicant: without it
# NetworkManager marks every wireless device UNAVAILABLE and nmcli says
#
#     Device 'wlan1' was not recognized as a Wi-Fi device, check NetworkManager Wi-Fi plugin.
#
# The clayos packages are installed with a PLAIN `apt-get install`, so their Recommends are
# installed the way a user would get them. The gate's own test tools keep
# --no-install-recommends, because they are not what a user gets.
#
# The assertion below is what keeps that true. It can fail, and it has: the image was built
# with --no-install-recommends for the clayos packages and this check did not exist, and the
# Wi-Fi test could not run at all.
if [ ! -x "$work/usr/sbin/wpa_supplicant" ]; then
	printf 'ERROR: wpa_supplicant is not installed in the image, so NetworkManager has no\n' >&2
	printf '       Wi-Fi support and every wireless device is UNAVAILABLE. The clayos packages\n' >&2
	printf '       must be installed WITH their Recommends.\n' >&2
	exit 1
fi
printf '   wpa_supplicant is installed (the Wi-Fi plugin of NetworkManager needs it)\n'

# The .debs the self-test needs for the uninstall test (prompt-c2.md check 7):
#   clayos-desktop-config's own .deb, so it can be installed again after a remove; and
#   greetd's .deb, so the restored config can be compared with greetd's OWN copy rather
#   than with a copy this build made (which could be wrong in the same way).
#
# EVERY package in the image gets its own .deb copied in, under its own name, because a
# self-test that removes a package needs to be able to put it back.
mkdir -p "$work/usr/share/clayos"
for p in $rootfs_packages; do
	cp "$clone"/packages/"${p}"_*.deb "$work/usr/share/clayos/${p}.deb"
done
greetd_deb=$(find "$work/var/cache/apt/archives" -maxdepth 1 -name 'greetd_*.deb' 2>/dev/null | sort | head -1)
if [ -z "$greetd_deb" ]; then
	chroot "$work" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C \
		PATH=/usr/sbin:/usr/bin:/sbin:/bin \
		sh -c 'cd /tmp && apt-get download greetd >/dev/null 2>&1 && mv greetd_*.deb /usr/share/clayos/greetd.deb' || true
else
	cp "$greetd_deb" "$work/usr/share/clayos/greetd.deb"
fi
ls -l "$work/usr/share/clayos/" 2>/dev/null || true

printf '== c2-make-rootfs: initramfs, and a user with no password\n'
chroot_run update-initramfs -u -k all

# --- the locale, the Debian way --------------------------------------------------------
# The screenshot in the artifacts said it all:
#     warning: foot: 'C' is not a UTF-8 locale, falling back to 'C.UTF-8'
# The session had no locale at all, and a TUI that falls back to C.UTF-8 prints a warning
# and can still be argued with, but a desktop that greets its user in the C locale is not
# the bilingual desktop the brief asks for.
#
# THE DEBIAN WAY: the `locales` package (already in the image) provides update-locale and
# locale-gen, and update-locale writes /etc/default/locale AND /etc/locale.conf. systemd
# reads /etc/locale.conf into the system manager's environment, and a user session inherits
# that environment through pam_systemd. So one update-locale sets the locale for the login
# screen, the session and everything in it.
#
# C.UTF-8 and not en_US.UTF-8: C.UTF-8 is built into glibc, needs no locale to be
# generated, and sorts in the C order, which is what a terminal wants. The Arabic keyboard
# LAYOUT is a separate thing (the xkb_layout in 50-clayos.conf) and does not need an ar_*
# locale to be selected.
# THE CALL THAT WRITES THE FILE. The `update-locale` invocation below is what
# actually writes /etc/default/locale and /etc/locale.conf; the note-4-5
# rework (b28c861) removed it while keeping this comment block, and the L3
# gate then measured the truth: the logged builder line was "the locale is "
# with NOTHING, /etc/default/locale did not exist, and the guest-side
# default-locale check could only read an absent file. C.UTF-8 generates no
# locale behind the user's back (update-locale does not run locale-gen), and
# the mutation no-locale (which rewrites exactly this line) is anchored on
# it, so an empty builder here would make that whole mutation impossible.
chroot_run update-locale LANG=C.UTF-8 LC_ALL=C.UTF-8
# PAM's own file, for the logins that do not go through systemd.
printf 'LANG=C.UTF-8\nLC_ALL=C.UTF-8\n' >"$work/etc/environment"
printf '   the locale is %s\n' "$(sed -n 's/^LANG=//p' "$work/etc/default/locale" 2>/dev/null | head -1)"

# --- greetd's configuration must resolve, before an image is built ---------------------
# This check exists because of what it prevents, and the bug it exists for was INVISIBLE from
# outside. clayos-desktop-config put the greeter in [initial_session] and left [default_session]
# with no `user` line. greetd(1) says the default session IS the greeter, and greetd(5) says its
# user "Defaults to \"greeter\"" -- so greetd ran the greeter as an account that does not exist
# on a Debian system and said, in the guest's own journal:
#     greetd[414]: error: configured default session user 'greeter' not found
#     greetd.service: Deactivated successfully.
#     greetd.service: Start request repeated too quickly.
# systemd restarted it five times and then stopped. From the host that looks like a service
# that is UP: the unit is green most of the time, and the only symptom is that no login screen
# appears. Four boots and eighty minutes went into that.
#
# So the lesson is not "check the greeter user". A configuration file naming an account is an
# assertion about the machine, and nothing was asserting it. Here, where it costs a second:
#
#   1. every account named in the config must exist in the staged /etc/passwd;
#   2. [default_session] must name an account EXPLICITLY, because greetd's built-in default for
#      it is the literal string "greeter" and a missing line is not an error — it is a user
#      that does not exist.
printf '== c2-make-rootfs: the greetd configuration resolves\n'
greetd_conf=$work/etc/greetd/config.toml
[ -e "$greetd_conf" ] || greetd_conf=$work/etc/greetd/config.toml.clayos
if [ ! -e "$greetd_conf" ]; then
	printf 'ERROR: no greetd configuration in the staged tree\n' >&2
	exit 1
fi
missing_accounts=""
# shellcheck disable=SC2013
# The loop is over a list of account names read out of one file; the word splitting is
# what is wanted, and there is no subshell to worry about here.
for acct in $(grep -oE '^[[:space:]]*user[[:space:]]*=[[:space:]]*"[^"]+"' "$greetd_conf" 2>/dev/null |
	sed -E 's/.*"([^"]+)"/\1/'); do
	if grep -qE "^${acct}:" "$work/etc/passwd"; then
		printf '   %-16s exists (uid %s)\n' "$acct" "$(grep -m1 -E "^${acct}:" "$work/etc/passwd" | cut -d: -f3)"
	else
		missing_accounts="$missing_accounts $acct"
	fi
done
if [ -n "$missing_accounts" ]; then
	printf 'ERROR: %s names account(s) that do not exist in the image:%s\n' \
		"${greetd_conf##*/}" "$missing_accounts" >&2
	printf '       greetd will start, fail to setuid, exit 0 and be restarted until systemd gives up.\n' >&2
	exit 1
fi
default_user=$(awk -F'"' '/^\[default_session\]/{s=1;next} /^\[/{s=0} s && /user[[:space:]]*=/{print $2; exit}' "$greetd_conf")
if [ -z "$default_user" ]; then
	printf 'ERROR: [default_session] in %s names no user, and greetd defaults that to "greeter",\n' "${greetd_conf##*/}" >&2
	printf '       an account Debian does not create. The greeter would restart-loop forever.\n' >&2
	exit 1
fi
printf '   [default_session] runs the greeter as %s\n' "$default_user"

# And greetd's PAM stack must PARSE, which is a different kind of assertion: greetd's own
# /etc/pam.d/greetd and /etc/pam.d/greetd-greeter both begin with `@include login`, and
# /etc/pam.d/login is shipped by the login package. An image without it boots, greetd starts,
# and then the guest's journal says:
#     PAM _pam_load_conf_file: unable to open config for /etc/pam.d/login
#     error: authentication error: abort error: pam_start: ABORT
#     unable to start greeter: session start failed: authentication error
# and greetd exits 1 until systemd's start limit stops it. Same shape as the account bug, one
# layer further in, and only findable by booting.
#
# So every `@include X` in every PAM service file in the image must resolve to a file that is
# in the image. It costs a second here and it is the difference between a build failure with a
# name in it and a boot that fails in the same way it failed four times before.
printf '== c2-make-rootfs: every PAM @include resolves\n'
dangling_includes=""
for pamfile in "$work"/etc/pam.d/*; do
	[ -f "$pamfile" ] || continue
	while read -r inc; do
		[ -n "$inc" ] || continue
		if [ ! -f "$work/etc/pam.d/$inc" ]; then
			dangling_includes="$dangling_includes ${pamfile##*/}->$inc"
		fi
	done < <(sed -nE 's/^[[:space:]]*@include[[:space:]]+([^[:space:]]+).*/\1/p' "$pamfile")
done
if [ -n "$dangling_includes" ]; then
	printf 'ERROR: PAM @include(s) that resolve to nothing:%s\n' "$dangling_includes" >&2
	printf '       whatever PAM service includes them will abort. Find the package that ships the\n' >&2
	printf '       included file (for /etc/pam.d/login that is the login package) and depend on it.\n' >&2
	exit 1
fi
printf '   all @include lines under /etc/pam.d resolve\n'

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
#
# THE COPY-OUT BELOW IS NOT HERE ANY MORE. It used to run at this point, which meant $stage
# was a snapshot of everything written SO FAR: the gate's self-test unit, its enable symlink
# and the greetd VT drop-in were all written afterwards, straight into $work, so they reached
# the image and never reached the staged tree. Measured on a gate run's own artifacts:
#
#   $ ls -l <tmp>/clone/build/rootfs/etc/systemd/system/multi-user.target.wants/ | grep selftest
#   (nothing)
#   $ ls -l <tmp>/clone/build/rootfs/etc/systemd/system/display-manager.service
#   display-manager.service -> /usr/lib/systemd/system/greetd.service
#
# A staged tree that is not the image is worse than no staged tree: it is an artifact that
# looks authoritative and is wrong. The copy-out is now the last write before mkfs, so the
# two are the same tree by construction.

# --- the gate's own self-test, and the greeter's VT ----------------------------
# It lives in the image, not in the product: it is gate tooling, and the guest is the only
# place from which "greetd is active and tuigreet is on tty1" can be read.
#
# BEFORE mkfs, not after. This is the second half of why the unit "was never created": these
# writes happened below `mkfs.ext4 -d "$work"`, which reads the tree ONCE and is finished
# before this block started. A file written after the image exists is not in the image, and
# the only symptom is a service that never runs. Everything that belongs in the image is
# written above this line.
install -D -m 0755 "$clone/scripts/$selftest.sh" "$work/usr/local/sbin/$selftest"
# The typer goes in with it: the self-test cannot log in without it, and a gate that fails
# because a helper was forgotten is a gate that teaches the wrong lesson.
install -D -m 0755 "$clone/scripts/clayos-c2-type" "$work/usr/local/sbin/clayos-c2-type"
# Extra helper scripts, for a milestone that needs one of its own in the guest. The
# default is empty, so C2's image is exactly what it was.
for s in $extra_scripts; do
	install -D -m 0755 "$clone/scripts/$s" "$work/usr/local/sbin/$s"
done
# A helper that has to be COMPILED, built HERE and not in the guest.
#
# The L2 gate needs a program that asks PAM about an account the way a
# login on a console asks: the origin of a pam_access rule is the PAM
# ITEM PAM_TTY, and the only way to set that item is to ask PAM, so the
# check has to be a program and not a shell command.
#
# It is built HERE, in the BUILD CONTAINER, which has a compiler, and the
# binary goes into the guest. The alternative -- a compiler in the guest
# image -- would put a build environment on every user's machine to
# measure one thing.
#
# The variable is empty by default, so C2's image is exactly what it was.
for b in $extra_binaries; do
	source_c="$clone/scripts/$b.c"
	binary_name="$b"
	if [ ! -f "$source_c" ]; then
		printf 'ERROR: the extra binary %s has no source at %s\n' "$b" "$source_c" >&2
		exit 1
	fi
	cc -O2 -o "$work/usr/local/sbin/$binary_name" "$source_c" -lpam
	printf '   built the extra helper %s\n' "$binary_name"
done
mkdir -p "$work/usr/lib/systemd/system"
cat >"$work/usr/lib/systemd/system/$selftest.service" <<UNIT
[Unit]
Description=CLAYOS self-test ($selftest)
# After the display manager, and on its own terminal: the test logs in through greetd on tty1,
# so it must not be sitting on tty1 itself.
After=greetd.service systemd-user-sessions.service
Conflicts=getty@tty2.service

[Service]
Type=oneshot
StandardOutput=journal
TTYPath=/dev/tty2
ExecStart=/usr/local/sbin/$selftest
# AND THEN THE MACHINE TURNS ITSELF OFF. The guest wrote its report, so there is
# nothing left to do, and every boot that waited for a timeout instead of an exit paid for
# the whole timeout: the gate's boots are 900 s each and the mutation's boots were 1800 s
# each, which is most of the machine time this milestone spent.
#
# The report is written to the serial port as it goes, one write per line, so it is
# complete before the poweroff starts. Measured: the boot now ends about twenty seconds
# after the self-test's last line, instead of when the timeout fires.
ExecStartPost=/usr/bin/systemctl poweroff

[Install]
WantedBy=multi-user.target
UNIT

# --- enable the greeter, and say which VT it takes ------------------------------
# systemctl enable cannot be used here (no systemd in a chroot, and never in a maintainer
# script on someone's machine), so the links are written into the tree. What they are is not
# a guess: greetd 0.10.3-4's own unit, read out of its .deb, ends with
#     [Install]
#     Alias=display-manager.service
# and has NO WantedBy=. So `systemctl enable greetd.service` creates exactly ONE link,
# /etc/systemd/system/display-manager.service, and display-manager.service is what
# getty.target pulls in. A link in multi-user.target.wants/greetd.service — which is what the
# first version of this script wrote — starts greetd on a machine whose console getty has
# already claimed the VT, which is a login screen that loses the VT.
mkdir -p "$work/etc/systemd/system/multi-user.target.wants"
ln -sf "/usr/lib/systemd/system/${selftest}.service" \
	"$work/etc/systemd/system/multi-user.target.wants/$selftest.service"
ln -sf /usr/lib/systemd/system/greetd.service "$work/etc/systemd/system/display-manager.service"

# greetd's unit conflicts with getty@tty7.service, which is upstream's own VT. Our config
# puts the greeter on vt 1, and systemd's getty generator spawns getty@tty1 on any machine
# whose console is tty1 — which is most of them. Conflicts= is a list merged across drop-ins,
# so this is where it has to be said, and it belongs to the IMAGE, not to
# clayos-desktop-config: it says which VT this image's greeter uses, and it has to be undone
# with the image.
mkdir -p "$work/etc/systemd/system/greetd.service.d"
cat >"$work/etc/systemd/system/greetd.service.d/10-vt1.conf" <<'DROPIN'
[Unit]
Conflicts=getty@tty1.service
DROPIN

# --- the image, rootless ------------------------------------------------------
# Everything that belongs in the image is written above this line, and the staged tree is
# copied out here, AFTER the last write and BEFORE mkfs, so that the tree and the image are
# the same tree.
tar -C "$work" -cf - --xattrs --acls --one-file-system . | tar -C "$stage" -xf -

# `mkfs.ext4 -d <dir> <file> <size>` populates the filesystem FROM A DIRECTORY: no mount, no
# loop device, no partition table, no privilege on the host. Whole-disk ext4, so QEMU sees it
# as /dev/vda and the kernel is told root=/dev/vda.
printf '== c2-make-rootfs: the image\n'
image=${3:?}
# THE IMAGE IS THE SIZE OF WHAT IT CARRIES (one rule, in
# scripts/clayos-image-size.sh): the measured tree times 1.2 plus 256 MB,
# unless the caller forces CLAYOS_IMAGE_MB. The line below is the run showing
# its own arithmetic -- measured and chosen, not a remembered default.
tmb=$(du -sm "$work" | cut -f1)
mb=$("$clone/scripts/clayos-image-size.sh" "$work")
if [ -n "${CLAYOS_IMAGE_MB:-}" ]; then how="forced by CLAYOS_IMAGE_MB"; else how="the rule: tree * 1.2 + 256"; fi
printf '   measured tree %s MB, image %s MB (%s)\n' "$tmb" "$mb" "$how"
rm -f "$image"
mkfs.ext4 -q -F -L clayos -d "$work" "$image" "${mb}M"
# The guest needs to write to /: ext4 is mounted read-only for everyone but root by default,
# which is correct, and the gate's checks run as root in the guest except the desktop ones.

# Hand the tree back to the host user, ON A TRAP and not only at the end. That is not tidiness.
# A run that fails part-way leaves root-owned files behind; the next `rm -rf` of that tree then
# fails as the host user, the clone silently does not happen, and the build re-runs against the
# PREVIOUS tree. That happened twice before this trap existed, both times failing somewhere
# with nothing to do with the real cause.
#
# in-build-env.sh --root now also hands the whole bind mount back when the container exits, as
# container-root (note C2-5 §2: a host-side chown cannot touch a root-owned file, and the
# `|| true` that hid the EPERM made that look like it worked). This trap is the earlier fix and
# is kept because it hands back $stage and the IMAGE specifically, at the earliest moment they
# exist.
handover() {
	[ -n "${CLAYOS_HOST_UID:-}" ] || return 0
	# shellcheck disable=SC2153
	# CLAYOS_HOST_GID is exported by in-build-env.sh, not by this script.
	chown -R "$CLAYOS_HOST_UID:$CLAYOS_HOST_GID" "$stage" 2>/dev/null || true
	# The IMAGE too. Measured twice: the first build left a 4 GB root-owned image because
	# only $stage was handed back, and the fix itself did nothing because inside a shell
	# FUNCTION ${3:-} is the function's third argument, not the script's. The variable is
	# the only thing that means what it looks like here.
	chown "$CLAYOS_HOST_UID:$CLAYOS_HOST_GID" "$image" 2>/dev/null || true
}
trap handover EXIT
handover

printf '== c2-make-rootfs: done, %s files staged\n' "$(find "$stage" | wc -l)"
ls -l "$image"
du -sh "$stage"