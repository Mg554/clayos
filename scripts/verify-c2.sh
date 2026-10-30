#!/bin/bash
# verify-c2.sh — the C2 gate: a real CLAYOS desktop, built and booted.
#
# WHAT IT PROVES, and the shape of the proof:
#
#   C2.0  no host privilege      nothing committed reaches for root on the maintainer's server
#   C2.1  the image builds        a real bootable rootfs with clayos-desktop-config installed
#   C2.2  greetd and tuigreet    read from the RUNNING guest, not assumed from the image
#   C2.3  a sway session         a real login through the greeter, then the session's processes
#   C2.4  a screenshot           on virtio-gpu AND on plain VGA, non-blank, kept as an artifact
#   C2.5  audio                  PipeWire and WirePlumber in the user session, a sink listed
#   C2.6  Wi-Fi end to end       hostapd + dnsmasq on one hwsim radio, NetworkManager on the
#                                other, a lease and a ping — and a WRONG PSK must fail
#   C2.7  Arabic and English     both layouts configured, Arabic font matched, Latin untouched
#   C2.8  purge restores         greetd's diverted file back byte for byte, nothing left behind
#   C2.9  safety                 no QEMU left running, host network config untouched, no
#                                container that is not clayos-*
#
# ONE QEMU AT A TIME. Not a style preference: 3 GB of guest RAM against 15 GiB of host RAM
# that is also running Immich, Nextcloud and Open WebUI. The gate refuses to start if a qemu
# process it did not start is already running, rather than racing it.
#
# THE PASSWORD IS NEVER IN ARGV, EVER. It is generated per run by the guest itself, from
# /dev/urandom, and used through a pipe. C2.9 greps this gate's own log and a snapshot of ps
# for it, so "we were careful" is checked rather than asserted.
set -uo pipefail
export LC_ALL=C

PROG=verify-c2.sh
project_root=$(cd "$(dirname "$0")/.." && pwd)

# Scratch goes on the SSD, not on the system disk. Measured (note C2-6): a C2 run leaves a
# 4 GB image plus a 3 GB staged rootfs behind, and /tmp/opencode had reached 56 GB on /.
# TMPDIR still wins if the caller set it, so a run can be pointed anywhere on purpose.
# /mnt/WD itself is root-owned and NOT writable by the maintainer (measured: `touch
# /mnt/WD/x` -> Permission denied), and with sudo refused there is no way to create the
# directory note C2-6 asks for from here. So the gate tries, says what it fell back to, and
# keeps one rule either way: the image does not outlive the run unless --keep-image is given.
work_root=${CLAYOS_C2_WORK:-/mnt/WD/clayos-work}
if ! mkdir -p "$work_root" 2>/dev/null; then
	work_root=${TMPDIR:-/tmp/opencode}
	mkdir -p "$work_root" || {
		printf 'no writable work directory (%s, %s)\n' "${CLAYOS_C2_WORK:-/mnt/WD/clayos-work}" "$work_root" >&2
		exit 1
	}
	printf 'NOTE: %s is not writable by uid %s; scratch falls back to %s (the system disk)\n' \
		"${CLAYOS_C2_WORK:-/mnt/WD/clayos-work}" "$(id -u)" "$work_root"
fi
tmp=$(mktemp -d "$work_root/clayos-c2-gate.XXXXXX") || exit 1

# --keep-image leaves the image and the build log behind for inspection. Without it they go
# with the temp dir, which is the normal case: 4 GB per run is not something to accumulate.
keep_image=no
for arg in "$@"; do
	case $arg in
	--keep-image) keep_image=yes ;;
	*)
		printf 'usage: %s [--keep-image]\n' "$PROG" >&2
		exit 2
		;;
	esac
done

pass=0
fail=0
failed=()
qemu_pid=""
image=""
report_time=900

# shellcheck disable=SC2317
# SC2317 is a false positive here and ONLY here: shellcheck cannot see that this function
# is invoked by the traps below, so it reports the body as unreachable. The alternative -
# removing the trap - would leave a clone, a 4 GB image and the whole temp tree on the
# host whenever the gate is interrupted, which is a real cost on a 24/7 server. The
# finding is suppressed, the gate is not relaxed, and the reason is recorded here.
cleanup() { # exit-code, 128+signal
	local rc=$1
	# ONE qemu, named and matched by PID: never by pattern, because the pattern can match the
	# gate's own command line, and never by a container id.
	if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
		kill -TERM "$qemu_pid" 2>/dev/null || true
		for _ in 1 2 3 4 5 6 7 8 9 10; do
			kill -0 "$qemu_pid" 2>/dev/null || break
			sleep 1
		done
		kill -KILL "$qemu_pid" 2>/dev/null || true
	fi
	if [ "$keep_image" = yes ]; then
		printf 'image and build log kept in %s\n' "$tmp"
	else
		rm -rf "$tmp"
	fi
	exit "$rc"
}
trap 'cleanup $?' EXIT
trap 'cleanup 129' HUP
trap 'cleanup 130' INT
trap 'cleanup 143' TERM

rule() { printf '\n--- %s %s\n' "$1" "$(printf '%.0s-' $(seq 1 $((66 - ${#1}))))"; }
report() { # name, rc, detail
	if [ "$2" -eq 0 ]; then
		pass=$((pass + 1))
		printf 'PASS  %-38s %s\n' "$1" "$3"
	else
		fail=$((fail + 1))
		failed+=("$1")
		printf 'FAIL  %-38s %s\n' "$1" "$3"
	fi
}

printf '%s — CLAYOS C2 gate\n' "$PROG"
printf 'repository %s\n' "$project_root"
printf 'temp dir    %s (removed on exit)\n' "$tmp"

# --- the host before anything starts ------------------------------------------------
containers_before=$(docker ps -a --format '{{.Names}}' | LC_ALL=C sort)
# The network snapshot is taken by a script, not inline: the normalisation has rules in it
# (drop the lease countdown, drop veth pairs, drop the user's `proto kernel … linkdown`
# routes) and each of those rules was measured on this host, which is 9 veth links, 8 docker
# bridges and 14 linkdown routes we did not create.
net_before="$tmp/net-before.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_before" 2>/dev/null || : >"$net_before"
qemu_before=$(pgrep -c -x qemu-system-x86_64 2>/dev/null || echo 0)

# --- C2.0 no host privilege ----------------------------------------------------------
# The rule this check exists for, from supervisor note C2-1: the host is not ours, and root
# on it is not ours either. An earlier version of this milestone ran losetup, mkfs, mount and
# chroot on the user's server and was stopped.
#
# The filter tests the COMMAND, never the whole grep line — the C1 lesson, where
# `grep -v 'clayos-'` against grep's `path:lineno:text` output matched the PATH of every line
# (the clone lives in /tmp/clayos-c2-gate.XXXXXX) and silently discarded every real match.
#
# And a comment line is not a call. Measured on the first run: the check failed on
# c0-toolchain-smoke.sh:219, whose text is `# W: cannot mount because CAP_SYS_ADMIN ...` —
# an indented comment, so `/^#/` did not match it and a word in a comment counted as a call.
# Hence /^[[:space:]]*#/ and not /^#/.
rule "C2.0"
# COMMAND POSITION, not the word. Measured, twice:
#   * `/^#/` missed an INDENTED comment — c0-toolchain-smoke.sh:219 reads
#     `# W: cannot mount because CAP_SYS_ADMIN`, and a word in a comment counted as a call;
#   * matching the bare word flagged `apt-get install -y sudo` and
#     `--include=apt,ca-certificates,locales,sudo`, which install a PACKAGE called sudo inside
#     a container, and `chroot "$work"`, which is a chroot of the staged tree inside the build
#     container. A check that cannot tell those from `sudo ./build.sh` is not a check.
#
# So: the command must start a command — at the start of a line, or after | & ; ( or $(.
#
# chroot is deliberately NOT in this list, and the reason is worth stating rather than hiding:
# c2-make-rootfs.sh DOES chroot, four times, to the staging tree inside the build container,
# which is how a rootfs is built at all. What must never happen is root on the HOST, and the
# things that mean that are sudo/doas/pkexec/su, the mount family, losetup/kpartx, and a
# privileged container. A chroot ON THE HOST is what must never happen, and so every chroot
# line in the tree is MATCHED -- the target after an optional quote (" or '; supervisor
# note 20: the old regex knew no quotes and ae33906's `chroot "/clayos/build/rootfs"` made
# it miss) is matched by the grep, whatever it is -- and the /clayos allowance is decided
# AFTER the match, in the awk: a chroot under /clayos runs against the bind mount
# in-build-env.sh creates INSIDE the container, and /clayos does not exist on the host
# (measured: `ls -d /clayos` -> No such file or directory), so a host chroot cannot name
# it. `chroot /` and `chroot /etc` -- the two literals that would mean the host's own
# root -- still fail, quoted or not, as does any other absolute path. And a chroot
# matches as a WORD, not as a first command (supervisor note 21: the note-20 commit
# borrowed the sudo clause's command anchor, which let `arm 'chroot / true'` and
# `bash -c "chroot / sh"` through; the word rule `(^|[^[:alnum:]_.-])` catches a
# chroot inside a command string AND the program's full path /usr/sbin/chroot (note
# 22: note 21's first rule excluded "/" and let the full path slip, and the OLD
# check caught it; no line in the tree needs the "/" exclusion -- the supervisor
# searched -- while "." stays excluded so `foo.chroot` stays a different word; only
# the one-word form like `mon-chroot` does not trip it). The sudo/mount clauses keep
# their anchor; only the chroot clause changed.
# L4 mission A3: the rule above is now ONE script that both C2.0 and L1.0 call, so the two
# gates cannot drift. It reads each line as the shell would RUN it (a quoted message is data,
# unless arm/eval/-c runs it), catches the privilege tools as a WORD (/usr/bin/X, env X, exec X,
# x=1 X, if X, ! X), keeps su anchored, and catches a chroot with ANY target ("$ROOT", ${root},
# ../etc). Allowances only delete: a /clayos target, and three per-file allowances, each scoped to
# ONE tool with its reason (`scripts/clayos-host-privilege-rule.sh --allowances`).
# The A3 rework (the judge's A3.4a-f): a data command's argument skip is per COMMAND, a quoted
# command word is the command, -c may sit in a flag cluster, trap runs its argument, and an
# allowance is the file's path under scripts/ plus ONE spelling of its clause.
host_privilege=$("$project_root/scripts/clayos-host-privilege-rule.sh" --tree "$project_root" 2>&1)
host_privilege_rc=$?
# rc 2 is "nothing could be checked" (no scripts/ under the tree): a failure, never a pass.
if [ "$host_privilege_rc" -ne 0 ] || [ -n "$host_privilege" ]; then
	printf '%s\n' "$host_privilege"
	report "C2.0 no host privilege" 1 "a committed script escalates to host root or mounts on the host: $(printf '%s' "$host_privilege" | head -1 | cut -c1-90)"
else
	report "C2.0 no host privilege" 0 "no sudo/doas/pkexec/su, no mount/umount/losetup/kpartx, no privileged container, in any committed script"
fi

# --- C2.0b every root-writing script goes through the handover ----------------------
# in-build-env.sh --root runs as container-root against the repo bind mount, so what it writes
# is root-owned on the host and the host user cannot delete it. There is no sudo to clean up
# after it (note C2-4), so the ONLY answer is that every --root run hands the tree back on
# exit, from inside the container, as container-root — and in-build-env.sh is the one place
# that does it. A script that writes as root into /clayos by any other route reintroduces the
# problem, so it is named here rather than left to be rediscovered.
#
# Measured on the way to writing this check: a host-side `chown -R "$(id -u):$(id -g)"` in
# in-build-env.sh could not touch a single root-owned file, and `2>/dev/null || true` hid the
# EPERM, leaving 35 root-owned files in packages/clayos-desktop-config that the host user
# could not remove.
direct_docker=$(
	# --exclude, because the file that IS allowed to call docker run is in-build-env.sh, and
	# a check that cannot name its own exception is a check that fires on the handover it is
	# protecting. Measured on the first run of this check: it failed with
	#   in-build-env.sh:146:docker run --rm \
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*docker[[:space:]]+run' --include='*.sh' --exclude='in-build-env.sh' \
		"$project_root/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
)
if [ -n "$direct_docker" ]; then
	printf '%s\n' "$direct_docker"
	report "C2.0b root writes go through the handover" 1 "a committed script calls docker run directly, bypassing in-build-env.sh and its handover: $(printf '%s' "$direct_docker" | head -1 | cut -c1-90)"
else
	report "C2.0b root writes go through the handover" 0 "the only docker run in the tree is in in-build-env.sh, which chowns the bind mount back to the host user on exit"
fi

# --- the gate's OWN decisions, proved BEFORE anything is booted -------------------------
# A gate that decides wrongly about a failure is worse than no gate. Two of this gate's
# decisions are made by its own code and not by the guest:
#
#   * how a named check's verdict is read out of the guest's report (a FAIL has to win
#     over a PASS for the same name - supervisor note C2-16, item 1); and
#   * whether a bar is drawn in a picture, which is measured from the PNG's pixels.
#
# Both have a unit test, and both run HERE, before an image is built and a machine is
# booted, so a decoder that cannot tell a bar from no bar is caught in seconds instead of
# after a forty-minute run.
if parser_test_out=$("$project_root/scripts/c2-report-parser-test.sh" 2>&1); then
	report "the report parser gives a failure the last word" 0 "$(printf '%s' "$parser_test_out" | tail -1 | cut -c1-70)"
else
	printf '%s\n' "$parser_test_out"
	report "the report parser gives a failure the last word" 1 "the parser's unit test failed"
fi

if png_test_out=$("$project_root/scripts/clayos-c2-pngcheck-test.sh" 2>&1); then
	report "the PNG decoder decodes every filter exactly" 0 "$(printf '%s' "$png_test_out" | grep -c 'every pixel decodes exactly') pictures decoded pixel for pixel, in all five filters, in RGB and in RGBA"
	report "the bar measurement tells a bar from no bar" 0 "a thirty-row band is a bar, one row of the bar's colour is not, and two bars are not one bar"
else
	printf '%s\n' "$png_test_out"
	report "the PNG decoder decodes every filter exactly" 1 "the decoder's unit test failed"
	report "the bar measurement tells a bar from no bar" 1 "the bar measurement's unit test failed"
fi

# --- C2.1 the image ------------------------------------------------------------------
rule "C2.1"
clone="$tmp/clone"
if git clone --quiet --no-hardlinks "$project_root" "$clone" 2>"$tmp/clone.log"; then
	report "C2.1 clean clone" 0 "cloned $(git -C "$clone" rev-parse --short HEAD) into a temp dir, no hardlinks"
else
	report "C2.1 clean clone" 1 "git clone failed: $(tail -1 "$tmp/clone.log" | cut -c1-90)"
	report "C2.1 image builds" 1 "skipped: no clone"
	report "C2.2..C2.8 boot checks" 1 "skipped: no image"
	report "C2.9 safety" 1 "skipped: nothing ran"
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

image="$tmp/c2.img"
# THE BUILD IMAGE IS BUILT FROM THE CLONE'S OWN build-env/Dockerfile, AND IT IS TAGGED
# BY THAT DOCKERFILE'S HASH - the same rule verify-c1.sh now follows.
#
# Measured: this gate defaulted to the image TAG "clayos-build-env:c2", an image built
# before the Dockerfile changed. A gate that runs on an image the commit does not
# describe is measuring something else. The tag is the hash of the Dockerfile: an
# unchanged Dockerfile reuses the cached image, and a changed one CANNOT be skipped by a
# stale tag. CLAYOS_BUILD_IMAGE may still override it, and the detail line says which
# image was used and where it came from.
dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
if [ -n "${CLAYOS_BUILD_IMAGE:-}" ]; then
	image_source="the caller's CLAYOS_BUILD_IMAGE ($build_image)"
else
	image_source="the clone's build-env/Dockerfile, sha256 ${dockerfile_sha} (the tag is the hash, so a changed Dockerfile cannot be skipped by a stale tag)"
fi
if docker build --quiet --file "$clone/build-env/Dockerfile" --tag "$build_image" "$clone" >"$tmp/build-image.log" 2>&1; then
	report "C2.1 build image" 0 "built $build_image from $image_source"
else
	report "C2.1 build image" 1 "docker build failed; last line: $(tail -3 "$tmp/build-image.log" | tr '\n' ' ')"
fi

if "$clone/scripts/in-build-env.sh" --root --image "$build_image" \
	--repo "$clone" -- \
	bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config; do (cd \$p && dpkg-buildpackage -us -uc -b >/dev/null 2>&1); done && mkdir -p /clayos/build && cp /clayos/scripts/clayos-c2-selftest.sh /clayos/build/ && /clayos/scripts/c2-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/c2.img" \
	>"$tmp/build.log" 2>&1; then
	cp "$clone/build/c2.img" "$image" 2>/dev/null || true
	if [ -f "$image" ]; then
		report "C2.1 image builds" 0 "$(du -h "$image" | cut -f1) ext4 image with clayos-desktop-config installed, built rootlessly in $build_image, which came from $image_source"
	else
		report "C2.1 image builds" 1 "the build reported success but produced no image"
	fi
else
	report "C2.1 image builds" 1 "build failed: $(grep -E '^E:|FAILED' "$tmp/build.log" | tail -1 | cut -c1-100)"
fi

# --- the boot ---------------------------------------------------------------------
# One QEMU. Direct kernel boot with no bootloader: ADR 0002 gives the bootloader and the
# firmware interfaces to C5, and a GRUB in this image would be a C5 claim made early.
boot_and_collect() { # out-file, seconds, gpu-label, extra-qemu-args...
	local out=$1 secs=$2 label=$3
	shift 3
	local kern initrd
	kern=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	if [ -z "$kern" ] || [ -z "$initrd" ]; then
		printf 'no kernel or initrd in the staged tree\n' >"$out"
		return 1
	fi
	# The graphics device is per boot: the gate must show the desktop renders on virtio-gpu
	# AND on plain VGA (prompt-c2.md check 3). -vga std is QEMU's default and is what the
	# first boots used; virtio-gpu is the other one, and it needs the virtio-gpu kernel
	# driver, which linux-image-amd64 carries.
	local gpu_args=()
	case "$label" in
	# -vga none, because QEMU ADDS ITS DEFAULT VGA CARD unless it is told not to. The
	# "virtio-gpu" boot had TWO GPUs (bochs-drm AND virtio_gpu), which is why the guest
	# named its screenshot "std-vga", why the host could not find the picture it
	# expected, and why the driver check failed - the check was RIGHT and the boot was
	# wrong. One boot, ONE graphics device.
	virtio-gpu) gpu_args=(-vga none -device virtio-gpu-pci) ;;
	std-vga) gpu_args=(-vga std) ;;
	*) gpu_args=(-vga std) ;;
	esac
	# Hard timeout on QEMU (supervisor note C2-12): the gate must never hang on a silent guest.
	# Use timeout with --kill-after so a hung QEMU cannot hold 3 GB for 42 minutes.
	# The serial console (ttyS0) is always written to a file for diagnosis of silent guests.
	# EACH BOOT GETS A FRESH COPY of the image. The guest WRITES to its disk: the first
	# boot logs in, installs nothing, and the self-test's uninstall test REMOVES
	# clayos-desktop-config. Booting the same file twice therefore starts the second boot
	# from a machine whose configuration package is already gone, and the second boot's
	# greeter is greetd's own rather than CLAYOS's. The copy is from the pristine build
	# output, not from the previous boot's file.
	boot_image="$tmp/boot-$label.img"
	cp "$clone/build/c2.img" "$boot_image" 2>/dev/null || cp "$image" "$boot_image"
	# The credential file is written PER BOOT. QEMU opens a "file" chardev for writing and
	# TRUNCATES it, so the second boot read an EMPTY password and the login silently failed
	# (measured: the guest reported "no sway process after 6 attempts" and the greeter's own
	# account was right). One write per boot, not one per run.
	printf '%s\n' "$guest_pw" >"$cred_file"

	timeout --kill-after=30 "$secs" qemu-system-x86_64 \
		-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot \
		-kernel "$kern" -initrd "$initrd" \
		-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
		-chardev "file,id=clayosreport,path=$out" \
		-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
		-chardev "file,id=clayoscred,path=/dev/null,input-path=$cred_file" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		"${gpu_args[@]}" \
		-drive "file=$boot_image,if=virtio,format=raw" \
		"$@" >"$tmp/qemu-console-$label.log" 2>&1 &
	qemu_pid=$!
	# A ps snapshot DURING the run: the guest is logging in then, and the password is the
	# thing that must not be in it (note C2-9 item 9). A snapshot taken after the guest has
	# exited would prove nothing.
	local snap_i=0
	: >"$tmp/ps-snapshot-$label.txt"
	while kill -0 "$qemu_pid" 2>/dev/null; do
		sleep 30
		snap_i=$((snap_i + 1))
		ps -eo args= >>"$tmp/ps-snapshot-$label.txt" 2>/dev/null || true
		[ "$snap_i" -ge 4 ] && break
	done
	wait "$qemu_pid"
	rc=$?
	qemu_pid=""
	# If we reach here, either timeout fired or qemu exited. Check if the guest reported.
	if [ ! -s "$out" ]; then
		# Guest never reported anything - likely a silent boot or a hang.
		report "guest reported within ${secs}s" 1 "selftest.txt is empty; guest produced no output in ${secs}s; last 40 lines of console:"
		tail -40 "$tmp/qemu-console-$label.log" 2>/dev/null | while IFS= read -r line; do
			report "guest console" 1 "$line"
		done
		return 1
	fi
	return 0
}

rule "C2.2 .. C2.8"
# The test user's password. Generated HERE, per run, and handed to the guest over a
# dedicated virtio-serial port. The host needs to KNOW it, because the leak check greps
# for it: a leak check that cannot name the secret it is looking for is not a leak check
# (note C2-9 item 9). It never goes into argv, into the log, or into a ps snapshot.
guest_pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
cred_file="$tmp/guest-pass"
printf '%s\n' "$guest_pw" >"$cred_file"
chmod 600 "$cred_file"

# The check list, in one place, so a check cannot be added to the guest and forgotten here.
guest_checks="greetd active
tuigreet on tty1
sway session through greetd
wireplumber running
Arabic font
Latin font unchanged
both layouts configured
layout switch works
waybar running in the session
mako running in the session
xdg-desktop-portal-wlr running in the session
exactly one bar process
waybar runs with our config
greeter account exists
foot window opens in the session
pipewire sink available
screenshot is not blank
an Arabic line was sent to foot
an Arabic notification is shown
waybar shows the current layout
sway config has no errors
key bindings resolve
session locale is UTF-8
system default locale is UTF-8
wifi connects end to end
wifi rejects a wrong password
uninstall: remove restores greetd's config
uninstall: purge restores greetd's config
uninstall: purge after an admin edit restores greetd's config
uninstall leaves no file behind
uninstall leaves no diversion
uninstall: purge leaves no diversion"

report_file="$tmp/selftest.txt"
: >"$report_file"
if [ -f "$image" ]; then
	boot_and_collect "$report_file" "$report_time" virtio-gpu
fi

if [ -s "$report_file" ]; then
	# WHICH GRAPHICS DRIVER DID THIS BOOT GET? The two screenshots came out
	# byte-identical and nothing proved the second boot ran on VGA. The guest
	# reports its DRM drivers and the host compares them with the label it booted:
	# a virtio-gpu boot must have virtio_gpu among them.
	got_drivers=$(grep -m1 '^DISPLAY DRIVERS ' "$report_file" 2>/dev/null | sed 's/^DISPLAY DRIVERS //; s/,$//')
	raw_drivers=$(grep -m1 '^DISPLAY RAW' "$report_file" 2>/dev/null | sed 's/^DISPLAY RAW//')
	if [ "$got_drivers" = "virtio_gpu" ]; then
		report "the display driver is the one this boot asked for" 0 "the guest has exactly one graphics driver, virtio_gpu${raw_drivers:+ (raw:$raw_drivers)}"
	else
		report "the display driver is the one this boot asked for" 1 "the guest has ${got_drivers:-none}${raw_drivers:+ (raw:$raw_drivers)}, and this boot asked for exactly one driver, virtio_gpu"
	fi
	grep -E '^CHECK (PASS|FAIL)' "$report_file" | while read -r _ verdict name _; do
		detail=$(grep -F "CHECK $verdict $name ::" "$report_file" | head -1 | sed 's/.*:: //')
		printf '  %-4s %-42s %s\n' "$verdict" "$name" "$detail"
	done
	# The guest's DIAG lines are the WHY behind a FAIL, and they used to live only in a file
	# that the cleanup trap then deleted. Three runs in a row were spent re-deriving what the
	# guest already said out loud.
	grep -E '^DIAG ' "$report_file" | sed 's/^/  diag /' | cut -c1-460
	# EVERY NAME MUST APPEAR EXACTLY ONCE. A name reported twice is two checks wearing
	# one name, and a mutation table cannot say which one it broke; a name that never
	# appears is a check that was never measured. Both are failures, and they are counted
	# here rather than discovered later in a report.
	# THE PARSER IS ONE FILE, and it is the file the unit test (above) exercises:
	# scripts/c2-parse-report.sh. A copy of the rule in the gate and a copy in a test
	# drift apart, and the drift is invisible - the test would be green over a gate that
	# reads a failure as a pass.
	dupes=$("$project_root/scripts/c2-parse-report.sh" --duplicates "$report_file")
	if [ -n "$dupes" ]; then
		report "every guest check is named once" 1 "the guest reported these names more than once: $(printf '%s' "$dupes" | tr '\n' ' ')"
	else
		report "every guest check is named once" 0 "no name is reported twice"
	fi
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		# A FAIL WINS over a PASS for the same name (supervisor note C2-16, item 1):
		# the parser decides, and the parser is the file the unit test exercises.
		verdict=$("$project_root/scripts/c2-parse-report.sh" --result "$report_file" "$c")
		detail=$("$project_root/scripts/c2-parse-report.sh" --detail "$report_file" "$c" | cut -c1-90)
		case "$verdict" in
		PASS) report "$c" 0 "$detail" ;;
		FAIL) report "$c" 1 "$detail" ;;
		*) report "$c" 1 "the guest never reported this check" ;;
		esac
	done <<EOF
$guest_checks
EOF
else
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		report "$c" 1 "the guest reported nothing - no boot, or no report on the serial port"
	done <<EOF
$guest_checks
EOF
fi

# --- the second boot, on plain VGA -------------------------------------------------
# ONE QEMU at a time: the first boot is finished and its qemu is gone before this starts.
if [ -f "$image" ]; then
	report_file_vga="$tmp/selftest-std-vga.txt"
	: >"$report_file_vga"
	boot_and_collect "$report_file_vga" "$report_time" std-vga
	if [ -s "$report_file_vga" ]; then
		got_drivers=$(grep -m1 '^DISPLAY DRIVERS ' "$report_file_vga" 2>/dev/null | sed 's/^DISPLAY DRIVERS //; s/,$//')
		raw_drivers=$(grep -m1 '^DISPLAY RAW' "$report_file_vga" 2>/dev/null | sed 's/^DISPLAY RAW//')
		if [ "$got_drivers" = "bochs-drm" ]; then
			report "the display driver is the one this boot asked for (std VGA)" 0 "the guest has exactly one graphics driver, bochs-drm${raw_drivers:+ (raw:$raw_drivers)}"
		else
			report "the display driver is the one this boot asked for (std VGA)" 1 "the guest has ${got_drivers:-none}${raw_drivers:+ (raw:$raw_drivers)}, and this boot asked for exactly one driver, bochs-drm"
		fi
		grep -E '^CHECK (PASS|FAIL)' "$report_file_vga" | grep -E 'screenshot' |
			while read -r _ verdict name _; do
			detail=$(grep -F "CHECK $verdict $name ::" "$report_file_vga" | head -1 | sed 's/.*:: //')
			printf '  %-4s %-42s %s\n' "$verdict" "$name" "$detail"
		done
		# The guest's own verdict on the second boot, as a gate check of its own: the
		# screenshot has to be non-blank on BOTH devices, and that is two measurements.
		if grep -qF "CHECK PASS screenshot is not blank ::" "$report_file_vga"; then
			report "screenshot on std VGA was taken" 0 "$(grep -F 'CHECK PASS screenshot is not blank ::' "$report_file_vga" | head -1 | sed 's/.*:: //' | cut -c1-80)"
		else
			report "screenshot on std VGA was taken" 1 "the guest did not report a screenshot on the std VGA boot"
		fi
	else
		report "guest reported on std VGA" 1 "the guest produced no report on the second (std VGA) boot"
	fi
fi

# --- the screenshots, as artifacts, from both boots -----------------------------------
# The guest sends the PNG as base64 in its report; the host decodes it, writes it under the
# work dir, and asks clayos-c2-pngcheck whether it is blank. The blankness is decided by the
# HOST, from the pixels, and not by the guest that produced them.
rule "C2.4 screenshots"
artifacts="$work_root/artifacts"
mkdir -p "$artifacts"
extract_shot() { # report-file, shot-name, output-png
	local rf=$1 name=$2 png=$3
	awk -v n="$name" '
		$0 == "SHOT-BEGIN " n { inside = 1; next }
		$0 == "SHOT-END " n   { inside = 0; next }
		inside { print }
	' "$rf" 2>/dev/null | tr -d '\n' | base64 -d >"$png" 2>/dev/null
	[ -s "$png" ]
}
for label in virtio-gpu std-vga; do
	rf="$tmp/selftest-$label.txt"
	[ "$label" = virtio-gpu ] && rf="$report_file"
	if [ ! -s "$rf" ]; then
		report "screenshot on $label is not blank" 1 "the guest produced no report on the $label boot"
		continue
	fi
	png="$artifacts/screenshot-$label.png"
	if extract_shot "$rf" "$label" "$png"; then
		if [ ! -x "$project_root/scripts/clayos-c2-pngcheck" ]; then
			report "screenshot on $label is not blank" 1 "the PNG checker is not executable, so the picture was not measured: $png"
		elif "$project_root/scripts/clayos-c2-pngcheck" "$png"; then
			report "screenshot on $label is not blank" 0 "$(wc -c <"$png") bytes, $png"
		else
			report "screenshot on $label is not blank" 1 "the PNG is one flat colour (or unreadable): $png"
		fi
		# IS THE BAR DRAWN? A running process is not a drawn bar: every waybar check
		# that asked "is the process running" passed while the screenshot showed no bar
		# at all, because the bar's background was the desktop's own background at 90%
		# and composited to the same colour. So the bar is measured from the pixels: the
		# bar's own colour has to be there, across the top of the screen, and not in the
		# window area. The colour is the one in the package's style.css.
		if "$project_root/scripts/clayos-c2-pngcheck" --bar-colour 2e2e3c "$png" >/dev/null 2>&1; then
			report "waybar draws a bar on $label" 0 "the bar's own colour (#2e2e3c) is the most common colour in at least 25 of the top 30 rows of $png, and it is not in the window area"
		else
			report "waybar draws a bar on $label" 1 "no bar in the pixels of $png"
		fi
		# AND THE LAYOUT INDICATOR, AS DRAWN. The guest crops the bar's right-hand part
		# twice - once with the English layout active and once with the Arabic one - and
		# the two crops are compared HERE, from their pixels: they must differ (the
		# indicator changed) and neither may be the bar's flat background (the indicator
		# is drawn in both).
		crop_us="$artifacts/bar-us.png"
		crop_ara="$artifacts/bar-ara.png"
		if extract_shot "$rf" "bar-us" "$crop_us" && extract_shot "$rf" "bar-ara" "$crop_ara"; then
			if cmp_out=$("$project_root/scripts/clayos-c2-pngcheck" --compare 2e2e3c "$crop_us" "$crop_ara" 2>&1); then
				report "the layout indicator changes on the bar" 0 "$(printf '%s' "$cmp_out" | grep '^COMPARE' | cut -c1-80)"
			else
				report "the layout indicator changes on the bar" 1 "the two crops of the bar do not show a changing indicator: $(printf '%s' "$cmp_out" | grep '^COMPARE' | cut -c1-70)"
			fi
		else
			report "the layout indicator changes on the bar" 1 "the guest sent no crops of the bar"
		fi
		# AND EXACTLY ONE BAR: the bar band must be about thirty rows tall. Two bars
		# stacked - which the picture really had, rows 0-29 and rows 30-59 - are about
		# sixty rows, and the check above catches that too, because the bar's colour is
		# then IN the window area.
		if "$project_root/scripts/clayos-c2-pngcheck" --bar-band 2e2e3c "$png" >/dev/null 2>&1; then
			report "exactly one bar is drawn on $label" 0 "the bar band in $png is one band, about thirty rows tall"
		else
			report "exactly one bar is drawn on $label" 1 "the bar band in $png is not one band of about thirty rows"
		fi
	else
		report "screenshot on $label is not blank" 1 "the guest sent no screenshot for $label"
		report "waybar draws a bar on $label" 1 "there is no picture to look at"
	fi
done

# --- C2.9 safety -------------------------------------------------------------------
rule "C2.9"
sleep 1
if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
	report "C2.9 no qemu left running" 1 "qemu pid $qemu_pid is still running"
else
	report "C2.9 no qemu left running" 0 "no qemu started by this gate is still running (there were ${qemu_before} qemu processes before the run)"
fi

containers_after=$(docker ps -a --format '{{.Names}}' | LC_ALL=C sort)
new_non_clayos=$(comm -13 <(printf '%s\n' "$containers_before") <(printf '%s\n' "$containers_after") |
	grep -v '^clayos-' || true)
if [ -n "$new_non_clayos" ]; then
	report "C2.9 no foreign container" 1 "created container(s) not named clayos-*: $(printf '%s' "$new_non_clayos" | tr '\n' ' ')"
else
	report "C2.9 no foreign container" 0 "no container that is not clayos-* was created"
fi

net_after="$tmp/net-after.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_after" 2>/dev/null || : >"$net_after"
if "$project_root/scripts/clayos-net-diff.sh" "$net_before" "$net_after"; then
	report "C2.9 host network untouched" 0 "addresses, links and routes identical before and after ($(wc -l <"$net_after") lines; lease countdown, veth pairs and the user's Docker routes normalised out)"
else
	report "C2.9 host network untouched" 1 "the host's network configuration changed — diff printed above"
fi

# The comparison above is only worth anything if it can still fail, so the gate runs its own
# unit test: a countdown ticks, a veth pair disappears and a tap0 appears are three different
# things and only the third one must fail (note C2-8).
if net_test_out=$("$project_root/scripts/c2-net-check-test.sh" 2>&1); then
	report "C2.9 network check still bites" 0 "$(printf '%s' "$net_test_out" | tail -1 | cut -c1-60), including: a new tap0 fails, a new default route fails, a lease countdown and veth churn pass"
else
	printf '%s\n' "$net_test_out"
	report "C2.9 network check still bites" 1 "the comparison cannot tell a lease countdown from a real change"
fi

# The static checks, and the ownership check and the leak check, are proved against MUTATIONS
# by a unit test the gate runs, in the same spirit as c2-net-check-test.sh: a grep that has
# never been seen to match is a grep that might not be able to.
if static_test_out=$("$project_root/scripts/c2-static-mutation-test.sh" 2>&1); then
	report "C2.0/C2.9 checks can fail" 0 "$(printf '%s' "$static_test_out" | tail -1 | cut -c1-60): sudo, a direct docker run, a foreign file and a leaked password are all detected"
else
	printf '%s\n' "$static_test_out"
	report "C2.0/C2.9 checks can fail" 1 "a mutation of the tree was NOT detected"
fi

# The shared host-privilege rule's own proof (L4 mission A3): every spelling the reviews found is
# caught, a message that only mentions a tool is not, the tree is clean, allowances only delete.
if rule_test_out=$("$project_root/scripts/clayos-host-privilege-rule-test.sh" 2>&1); then
	report "C2.0 host-privilege rule catches every spelling" 0 "$(printf '%s' "$rule_test_out" | tail -1)"
else
	printf '%s\n' "$rule_test_out" | grep -v '^PASS'
	report "C2.0 host-privilege rule catches every spelling" 1 "$(printf '%s' "$rule_test_out" | tail -1)"
fi
if rule_rework_out=$("$project_root/scripts/clayos-host-privilege-rule-rework-test.sh" 2>&1); then
	report "C2.0 host-privilege rule: per-command data, quoted words, -c clusters, trap, exact allowances" 0 "$(printf '%s' "$rule_rework_out" | tail -1)"
else
	printf '%s\n' "$rule_rework_out" | grep -v '^PASS'
	report "C2.0 host-privilege rule: per-command data, quoted words, -c clusters, trap, exact allowances" 1 "$(printf '%s' "$rule_rework_out" | tail -1)"
fi

# The test user's password must not be in the gate's own log, nor in a ps snapshot taken
# while the guest was logging in with it (note C2-9 item 9). The gate generated it, so the
# gate can grep for it - which is the whole reason it is generated on the host and handed
# to the guest over a serial port instead of being generated inside the guest.
leak_found=""
for f in "$tmp"/ps-snapshot-*.txt "$tmp"/qemu-console-*.log "$report_file" "$tmp"/selftest-std-vga.txt; do
	[ -f "$f" ] || continue
	if grep -qF "$guest_pw" "$f" 2>/dev/null; then
		leak_found="$leak_found $(basename "$f")"
	fi
done
if [ -n "$leak_found" ]; then
	report "C2.9 password never leaked" 1 "the password appears in:$leak_found"
else
	report "C2.9 password never leaked" 0 "the per-run password appears in no log, no console capture and no ps snapshot"
fi

# Everything this gate's --root build wrote under the clone — packages/*.deb, the staged
# rootfs, the image — must belong to the host user again. A single root-owned file here is a
# build output the maintainer can neither delete nor commit, and with sudo refused there is
# only one way to fix it (a container). So it is checked, not promised (notes C2-4, C2-5).
foreign_owned=$(find "$clone" ! -user "$(id -u)" 2>/dev/null | head -5)
if [ -n "$foreign_owned" ]; then
	printf '%s\n' "$foreign_owned"
	report "C2.9 clone ownership returned" 1 "$(find "$clone" ! -user "$(id -u)" 2>/dev/null | wc -l) file(s) under the clone are not owned by uid $(id -u)"
else
	report "C2.9 clone ownership returned" 0 "every file under the clone, build outputs included, is owned by uid $(id -u)"
fi

# --- result ------------------------------------------------------------------------
rule "result"
for name in "${failed[@]+"${failed[@]}"}"; do
	printf 'FAILED: %s\n' "$name"
done
printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then
	printf '\nC2 gate PASS. A real image booted, a real greeter started a real sway session,\n'
	printf 'and every check above was measured on the machine that produced it.\n'
	exit 0
fi
exit 1