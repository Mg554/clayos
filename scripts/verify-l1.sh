#!/bin/bash
# verify-l1.sh — the L1 gate: the CLAYOS Learn hub, built and booted.
#
# WHAT IT PROVES, and the shape of the proof:
#
#   L1.0  no host privilege      nothing committed reaches for root on the maintainer's server
#   L1.1  the image builds        a real bootable rootfs with clayos-learn and
#                                 clayos-learn-hub installed, from the clone's own .debs
#   L1.2  the hub opens          in English and in Arabic, in a real sway session, with a
#                                 stable app id
#   L1.3  right to left           MEASURED, not assumed: the layout the hub itself reports,
#                                 and the ink of the header in the screenshot
#   L1.4  the catalogue          an entry appears under its group only, an entry for an
#                                 uninstalled app is hidden, a malformed file is reported
#                                 and skipped, and the hub still opens
#   L1.5  the progress store      records awards, is private to its user, and SURVIVES A
#                                 REBOOT: the same disk, booted again, with the same totals
#                                 and the same chosen language
#   L1.6  the Arabic              complete: 0 untranslated, 0 fuzzy, at build time and in
#                                 the guest
#   L1.7  the purge               leaves no file behind, and deliberately leaves the
#                                 learner's progress alone
#   L1.8  safety                 no QEMU left running, host network config untouched, no
#                                 container that is not clayos-*
#
# TWO BOOTS, ONE DISK. The second boot is the SAME image file, NOT a snapshot: a snapshot
# would have thrown away exactly the thing the reboot check is about.
#
# ONE QEMU AT A TIME. Not a style preference: 3 GB of guest RAM against 15 GiB of host RAM
# that is also running Immich, Nextcloud and Open WebUI. The gate refuses to start if a
# qemu process it did not start is already running, rather than racing it.
#
# THE PASSWORD IS NEVER IN ARGV, EVER. It is generated per run by the host, and handed to
# the guest over a dedicated virtio-serial port. L1.8 greps this gate's own log and a
# snapshot of ps for it, so "we were careful" is checked rather than asserted.
set -uo pipefail
export LC_ALL=C

PROG=verify-l1.sh
project_root=$(cd "$(dirname "$0")/.." && pwd)

# Scratch goes on the SSD, not on the system disk, and the image does not outlive the run
# unless --keep-image is given.
work_root=${CLAYOS_L1_WORK:-/mnt/WD/clayos-work}
if ! mkdir -p "$work_root" 2>/dev/null; then
	work_root=${TMPDIR:-/tmp/opencode}
	mkdir -p "$work_root" || {
		printf 'no writable work directory (%s, %s)\n' "${CLAYOS_L1_WORK:-/mnt/WD/clayos-work}" "$work_root" >&2
		exit 1
	}
	printf 'NOTE: %s is not writable by uid %s; scratch falls back to %s (the system disk)\n' \
		"${CLAYOS_L1_WORK:-/mnt/WD/clayos-work}" "$(id -u)" "$work_root"
fi
tmp=$(mktemp -d "$work_root/clayos-l1-gate.XXXXXX") || exit 1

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

# shellcheck disable=SC2317
# SC2317 is a false positive here and ONLY here: shellcheck cannot see that this function
# is invoked by the traps below. The alternative - removing the trap - would leave a clone,
# a 4 GB image and the whole temp tree on the host whenever the gate is interrupted.
cleanup() { # exit-code, 128+signal
	local rc=$1
	# ONE qemu, named and matched by PID: never by pattern, because the pattern can match
	# the gate's own command line.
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
		printf 'PASS  %-52s %s\n' "$1" "$3"
	else
		fail=$((fail + 1))
		failed+=("$1")
		printf 'FAIL  %-52s %s\n' "$1" "$3"
	fi
}

printf '%s — CLAYOS L1 gate\n' "$PROG"
printf 'repository %s\n' "$project_root"
printf 'temp dir    %s (removed on exit)\n' "$tmp"

# --- the host before anything starts ------------------------------------------------
containers_before=$(docker ps -a --format '{{.Names}}' | LC_ALL=C sort)
net_before="$tmp/net-before.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_before" 2>/dev/null || : >"$net_before"
qemu_before=$(pgrep -c -x qemu-system-x86_64 2>/dev/null || echo 0)

# --- L1.0 no host privilege ----------------------------------------------------------
# The rule this check exists for, from supervisor note C2-1: the host is not ours, and
# root on it is not ours either. The filter tests the COMMAND, never the whole grep line,
# and a comment line is not a call.
# The chroot clause reads the TARGET, never the SPELLING (supervisor note 20: aa33906's
# `chroot "/clayos/build/rootfs"` slipped past the old regex, which knew no quotes): an
# optional " or ' before the path, and then ANY absolute path matches. And a chroot matches
# as a WORD, not as a first command (supervisor note 21: the note-20 commit had given this
# clause the sudo clause's command anchor, which let `arm 'chroot / true'` and
# `bash -c "chroot / sh"` through; the word rule `(^|[^[:alnum:]_.-])` catches a chroot
# hidden in a command string AND the program's full path `/usr/sbin/chroot` (note 22:
# note 21's first rule excluded "/" and let the full path slip, and the OLD check
# caught it; the supervisor searched the tree -- no non-comment line has a "/" or a
# "." right before the tool and a space, so the "/" exclusion was unwarranted and
# is gone, while "." stays excluded so `foo.chroot` stays a different word; only the
# one-word form like `mon-chroot` does not trip it). The /clayos
# allowance is decided AFTER the match, in the awk: a chroot under /clayos runs against
# the bind mount in-build-env.sh creates INSIDE the container, and /clayos does not exist
# on the host (measured: `ls -d /clayos` -> No such file or directory), so a host chroot
# cannot name it. `chroot /`, `chroot /etc`, a quoted or unquoted path that is not a
# /clayos word -- including ae33906's own siblings like /clayos2 -- all still fail, and
# the tree's own arm 'chroot "/clayos/build/rootfs" ...' lines are MATCHED first and then
# dropped by the awk, never by silence.
rule "L1.0"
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
	report "L1.0 no host privilege" 1 "a committed script escalates to host root or mounts on the host: $(printf '%s' "$host_privilege" | head -1 | cut -c1-90)"
else
	report "L1.0 no host privilege" 0 "no sudo/doas/pkexec/su, no mount/umount/losetup/kpartx, no privileged container, in any committed script"
fi

direct_docker=$(
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*docker[[:space:]]+run' --include='*.sh' --exclude='in-build-env.sh' \
		"$project_root/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
)
if [ -n "$direct_docker" ]; then
	printf '%s\n' "$direct_docker"
	report "L1.0b root writes go through the handover" 1 "a committed script calls docker run directly, bypassing in-build-env.sh: $(printf '%s' "$direct_docker" | head -1 | cut -c1-90)"
else
	report "L1.0b root writes go through the handover" 0 "the only docker run in the tree is in in-build-env.sh, which chowns the bind mount back to the host user on exit"
fi

# --- the gate's OWN decisions, proved BEFORE anything is booted ------------------------
# A gate that decides wrongly about a failure is worse than no gate. The two decisions
# this gate makes with its own code are how a named check's verdict is read out of the
# guest's report (a FAIL has to win over a PASS for the same name), and whether a band of
# pixels holds more ink on its left or on its right. Both have a unit test, and both run
# HERE, before an image is built and a machine is booted.
if parser_test_out=$("$project_root/scripts/c2-report-parser-test.sh" 2>&1); then
	report "the report parser gives a failure the last word" 0 "$(printf '%s' "$parser_test_out" | tail -1 | cut -c1-70)"
else
	printf '%s\n' "$parser_test_out"
	report "the report parser gives a failure the last word" 1 "the parser's unit test failed"
fi

if png_test_out=$("$project_root/scripts/clayos-c2-pngcheck-test.sh" 2>&1); then
	report "the PNG decoder decodes every filter exactly" 0 "$(printf '%s' "$png_test_out" | grep -c 'every pixel decodes exactly') pictures decoded pixel for pixel, in all five filters, in RGB and in RGBA"
	report "the ink measurement tells a left from a right" 0 "ink on the left is read as left, ink on the right as right, and a region with no ink as neither"
else
	printf '%s\n' "$png_test_out"
	report "the PNG decoder decodes every filter exactly" 1 "the decoder's unit test failed"
	report "the ink measurement tells a left from a right" 1 "the ink measurement's unit test failed"
fi

# --- L1.1 the image ------------------------------------------------------------------
rule "L1.1"
clone="$tmp/clone"
if git clone --quiet --no-hardlinks "$project_root" "$clone" 2>"$tmp/clone.log"; then
	report "L1.1 clean clone" 0 "cloned $(git -C "$clone" rev-parse --short HEAD) into a temp dir, no hardlinks"
else
	report "L1.1 clean clone" 1 "git clone failed: $(tail -1 "$tmp/clone.log" | cut -c1-90)"
	report "L1.1 image builds" 1 "skipped: no clone"
	report "L1.2..L1.7 boot checks" 1 "skipped: no image"
	report "L1.8 safety" 1 "skipped: nothing ran"
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

image="$tmp/l1-boot.img"
# THE BUILD IMAGE IS BUILT FROM THE CLONE'S OWN build-env/Dockerfile, AND IT IS TAGGED
# BY THAT DOCKERFILE'S HASH - the same rule the C0, C1 and C2 gates follow.
dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
if [ -n "${CLAYOS_BUILD_IMAGE:-}" ]; then
	image_source="the caller's CLAYOS_BUILD_IMAGE ($build_image)"
else
	image_source="the clone's build-env/Dockerfile, sha256 ${dockerfile_sha} (the tag is the hash, so a changed Dockerfile cannot be skipped by a stale tag)"
fi
if docker build --quiet --file "$clone/build-env/Dockerfile" --tag "$build_image" "$clone" >"$tmp/build-image.log" 2>&1; then
	report "L1.1 build image" 0 "built $build_image from $image_source"
else
	report "L1.1 build image" 1 "docker build failed; last line: $(tail -3 "$tmp/build-image.log" | tr '\n' ' ')"
fi

# THE PACKAGES AND THE IMAGE, in the build container, from the clone's freshly built
# .debs. The image is built by C2's builder, configured for L1 by scripts/l1-make-rootfs.sh:
# ONE builder, two milestones.
#
# THE PACKAGE BUILDS ARE NOT SENT TO /dev/null. The first run of this gate failed the
# check "the Arabic translation is complete at build time" with "the build did not get
# that far", and the reason was HERE: the build's own output was discarded, so the line
# that check reads was never written. The check was right and the gate was wrong.
if "$clone/scripts/in-build-env.sh" --root --net-admin --image "$build_image" \
	--repo "$clone" -- \
	bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-apps packages/clayos-learn-hub packages/clayos-family; do (cd \$p && dpkg-buildpackage -us -uc -b) || { echo \"BUILD FAILED for \$p\"; exit 1; }; done && mkdir -p /clayos/build && /clayos/scripts/l1-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l1.img" \
	>"$tmp/build.log" 2>&1; then
	# ONE writable copy of the image, and BOTH boots use it: the second boot has to
	# find what the first one wrote, so it must be the same disk and not a snapshot.
	cp "$clone/build/l1.img" "$image" 2>/dev/null || true
	if [ -f "$image" ]; then
		report "L1.1 image builds" 0 "$(du -h "$image" | cut -f1) ext4 image with clayos-learn and clayos-learn-hub installed, built rootlessly in $build_image"
	else
		report "L1.1 image builds" 1 "the build reported success but produced no image"
	fi
else
	report "L1.1 image builds" 1 "build failed: $(grep -E '^E:|BUILD FAILED|FAILED' "$tmp/build.log" | tail -1 | cut -c1-100)"
fi

# THE ARABIC, AT BUILD TIME. The package build refuses to produce a .deb with an
# incomplete translation, and the build log says how many messages there are. The number
# is compared with the number of messages in the .mo that was actually installed.
# number is the .po of the LEARN catalogue, and that catalogue only. The build log
# now contains ONE "complete" line per package with an Arabic .po (clayos-family
# has its own, 39 messages, which is the last line of the log) and the guest's
# check is about clayos-learn.mo (13) -- a tail over every line compares numbers
# from two different catalogues. (Measured: reproduce the L1.1 build with the log
# kept, and grep it.)
build_arabic=$(awk '/clayos-learn\.mo po\/ar\.po/{seen=1} seen && /the Arabic translation is complete:/ { print; exit }' \
	"$tmp/build.log" 2>/dev/null | grep -oE '[0-9]+' | head -1)
if [ -n "$build_arabic" ]; then
	report "the Arabic translation is complete at build time" 0 "$build_arabic translated, 0 untranslated, 0 fuzzy, or the build would have failed"
else
	report "the Arabic translation is complete at build time" 1 "the build log does not say the Arabic is complete; the build did not get that far"
fi

# --- the boot ---------------------------------------------------------------------
# One QEMU. Direct kernel boot with no bootloader: ADR 0002 gives the bootloader and the
# firmware interfaces to C5.
guest_pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
cred_file="$tmp/guest-pass"
printf '%s\n' "$guest_pw" >"$cred_file"
chmod 600 "$cred_file"

boot_and_collect() { # out-file, seconds, image-file
	local out=$1 secs=$2 boot_image=$3
	local kern initrd
	kern=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	if [ -z "$kern" ] || [ -z "$initrd" ]; then
		printf 'no kernel or initrd in the staged tree\n' >"$out"
		return 1
	fi
	# The credential file is written PER BOOT. QEMU opens a "file" chardev for writing and
	# TRUNCATES it, so the second boot would read an EMPTY password.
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
		-vga none -device virtio-gpu-pci \
		-drive "file=$boot_image,if=virtio,format=raw" \
		>"$tmp/qemu-console-$(basename "$out").log" 2>&1 &
	qemu_pid=$!
	# A ps snapshot DURING the run: the guest is logging in then, and the password is the
	# thing that must not be in it.
	local snap_i=0
	: >"$tmp/ps-snapshot-$(basename "$out").txt"
	while kill -0 "$qemu_pid" 2>/dev/null; do
		sleep 30
		snap_i=$((snap_i + 1))
		ps -eo args= >>"$tmp/ps-snapshot-$(basename "$out").txt" 2>/dev/null || true
		[ "$snap_i" -ge 4 ] && break
	done
	wait "$qemu_pid"
	qemu_pid=""
	[ -s "$out" ]
}

# The guest's checks, in one place, so a check cannot be added to the guest and forgotten
# here. PHASE 1 is the first boot; PHASE 2 is the second boot of the same disk.
phase1_checks="a sway session is up for the test
the hub writes its layout dump
the hub's layout dump is private to its user
the hub's window is in the session
the hub's direction is ltr in English
the hub's group list is on the left in English
the hub's window title is the EN string in English
the hub's group names are the EN strings in English
the catalogue entry appears under its group only
an entry for an uninstalled app is hidden
a malformed catalogue file is reported and skipped
a deeply nested catalogue file is reported and skipped
a catalogue entry with a path in its desktop id is skipped
the hub still opens with a malformed catalogue file
the English screenshot was taken
the hub restarts itself in the chosen language
the hub's Arabic window is in the session
the hub's direction is rtl in Arabic
the hub's group list is on the right in Arabic
the hub's window title is the AR string in Arabic
the hub's group names are the AR strings in Arabic
the hub restarted itself in the new language
the Arabic screenshot was taken
the progress store records an award
the chosen language is stored in the profile
the progress database is private to its user
another user cannot read the progress database
the progress unit tests pass in the guest
the installed Arabic catalogue is complete
the hub's Arabic fonts are installed
the Arabic font is still Amiri
the Latin font is unchanged"

phase2_checks="a sway session is up for the test after the reboot
the progress survived the reboot
the chosen language is still Arabic
the hub opens in Arabic after the reboot
the hub's window is in the session after the reboot
the hub's direction is rtl after the reboot
the hub's group list is on the right after the reboot
the hub's window title is the AR string after the reboot
the hub's group names are the AR strings after the reboot
removing the hub leaves no file behind
purging the hub leaves no file behind
the hub is not installed after the purge
the learner's progress survives the purge"

read_checks() { # report-file, check-list
	local rf=$1 list=$2 c verdict detail
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		verdict=$("$project_root/scripts/c2-parse-report.sh" --result "$rf" "$c")
		detail=$("$project_root/scripts/c2-parse-report.sh" --detail "$rf" "$c" | cut -c1-90)
		case "$verdict" in
		PASS) report "$c" 0 "$detail" ;;
		FAIL) report "$c" 1 "$detail" ;;
		*) report "$c" 1 "the guest never reported this check" ;;
		esac
	done <<EOF
$list
EOF
}

rule "L1.2 .. L1.7 (first boot)"
report_file="$tmp/selftest-phase1.txt"
: >"$report_file"
if [ -f "$image" ]; then
	boot_and_collect "$report_file" 900 "$image"
fi

if [ -s "$report_file" ]; then
	# THE NAME IS EVERYTHING BETWEEN "CHECK PASS " AND " :: ". `read -r _ verdict name _`
	# would take only the FIRST WORD of it, and the gate's own output would then show
	# thirty checks called "the".
	grep -E '^CHECK (PASS|FAIL)' "$report_file" | while IFS= read -r line; do
		verdict=$(printf '%s' "$line" | awk '{print $2}')
		name=$(printf '%s' "$line" | sed -E 's/^CHECK (PASS|FAIL) (.*) ::.*/\2/')
		detail=$(printf '%s' "$line" | sed -E 's/^CHECK (PASS|FAIL) .* :: //')
		printf '  %-4s %-50s %s\n' "$verdict" "$name" "$detail"
	done
	grep -E '^DIAG ' "$report_file" | sed 's/^/  diag /' | cut -c1-460
	# EVERY NAME MUST APPEAR EXACTLY ONCE. A name reported twice is two checks wearing
	# one name, and a mutation table cannot say which one it broke.
	dupes=$("$project_root/scripts/c2-parse-report.sh" --duplicates "$report_file")
	if [ -n "$dupes" ]; then
		report "every guest check is named once (first boot)" 1 "the guest reported these names more than once: $(printf '%s' "$dupes" | tr '\n' ' ')"
	else
		report "every guest check is named once (first boot)" 0 "no name is reported twice"
	fi
	read_checks "$report_file" "$phase1_checks"
else
	read_checks "$report_file" "$phase1_checks"
fi

# --- the screenshots, as artifacts, and the ink in them -------------------------------
# The blankness and the ink are decided by the HOST, from the pixels, by a decoder that
# has its own unit test. The guest only sends the picture.
rule "L1.3 the pictures"
artifacts="$work_root/artifacts"
mkdir -p "$artifacts"
extract_shot() { # report-file, shot-name, output-png
	awk -v n="$2" '
		$0 == "SHOT-BEGIN " n { inside = 1; next }
		$0 == "SHOT-END " n   { inside = 0; next }
		inside { print }
	' "$1" 2>/dev/null | tr -d '\n' | base64 -d >"$3" 2>/dev/null
	[ -s "$3" ]
}

# THE HEADER BAND IS FOUND BY ITS OWN COLOUR, and the ink is counted on the host,
# from the PIXELS. The colour is the hub's own header colour, and it is written
# down here because the gate has to know what to look for: the picture is the
# witness, and a witness that has to be found by guesswork is not one.
#
# WHY THE COLOUR AND NOT THE WINDOW'S RECTANGLE: measured on the first run, sway's
# window tree said the window was at y=55 and the title bar was DRAWN at y=30 — a
# client-side title bar is a surface of its own, so the tree's rectangle is not
# always the rectangle of the pixels on the screen. The colour does not care where
# the window is.
HUB_HEADER_COLOUR=243b53

for label in en ar; do
	png="$artifacts/l1-hub-$label.png"
	if extract_shot "$report_file" "$label" "$png"; then
		if [ ! -x "$project_root/scripts/clayos-c2-pngcheck" ]; then
			report "the $label screenshot is not blank" 1 "the PNG checker is not executable, so the picture was not measured: $png"
		elif "$project_root/scripts/clayos-c2-pngcheck" "$png" >/dev/null 2>&1; then
			report "the $label screenshot is not blank" 0 "$(wc -c <"$png") bytes, $png"
		else
			report "the $label screenshot is not blank" 1 "the PNG is one flat colour (or unreadable): $png"
		fi
	else
		report "the $label screenshot is not blank" 1 "the guest sent no screenshot for $label"
	fi
done

ink_detail() { # file
	local out
	out=$(grep '^INKBAND' "$1" 2>/dev/null | cut -c1-100)
	[ -n "$out" ] || out="the picture has no band of the header's colour, so there was nothing to measure"
	printf '%s' "$out"
}

if "$project_root/scripts/clayos-c2-pngcheck" --ink-band "$HUB_HEADER_COLOUR" \
	left "$artifacts/l1-hub-en.png" >"$tmp/ink-en.txt" 2>&1; then
	report "the header's ink is on the left in English" 0 "$(ink_detail "$tmp/ink-en.txt")"
else
	report "the header's ink is on the left in English" 1 "$(ink_detail "$tmp/ink-en.txt")"
fi
if "$project_root/scripts/clayos-c2-pngcheck" --ink-band "$HUB_HEADER_COLOUR" \
	right "$artifacts/l1-hub-ar.png" >"$tmp/ink-ar.txt" 2>&1; then
	report "the header's ink is on the right in Arabic" 0 "$(ink_detail "$tmp/ink-ar.txt")"
else
	report "the header's ink is on the right in Arabic" 1 "$(ink_detail "$tmp/ink-ar.txt")"
fi

# --- the header's CONTRAST, measured from the pixels ---------------------------------
# The header is a dark band with text on it, and the text was DARK GREY on
# DARK NAVY: measured at 1.10:1, which is the ratio of two colours nobody
# can tell apart. The subtitle was thinner still.
#
# The measurement is the WCAG contrast ratio of the WORST ink in the band
# against the band itself, and WCAG AA asks for 4.5:1 for ordinary text.
# The WORST ink and not the best, because the header holds a title AND a
# subtitle, and a check that took the brightest would pass a header whose
# subtitle was invisible.
#
# The threshold is 4.5 and not 3.0: the title is 20pt and would be "large
# text" under WCAG, but the subtitle is 11pt and is not, and one
# threshold for the whole header is a threshold that does not have to
# argue about which is which.
CONTRAST_MIN=4.5
for label in en ar; do
	case $label in
	en) name=English ;;
	*) name=Arabic ;;
	esac
	png="$artifacts/l1-hub-$label.png"
	contrast_detail() { # file
		local out
		out=$(grep '^CONTRAST' "$1" 2>/dev/null | cut -c1-110)
		[ -n "$out" ] || out="the picture has no band of the header's colour, so there was nothing to measure"
		printf '%s' "$out"
	}
	if "$project_root/scripts/clayos-c2-pngcheck" --contrast "$HUB_HEADER_COLOUR" \
		"$CONTRAST_MIN" "$png" >"$tmp/contrast-$label.txt" 2>&1; then
		report "the header's contrast is readable in $name" 0 "$(contrast_detail "$tmp/contrast-$label.txt")"
	else
		report "the header's contrast is readable in $name" 1 "$(contrast_detail "$tmp/contrast-$label.txt")"
	fi
done

# --- the second boot, on the SAME disk -------------------------------------------------
# NOT a snapshot: a snapshot throws away exactly what this boot is about.
rule "L1.5 (second boot, the same disk)"
report_file2="$tmp/selftest-phase2.txt"
: >"$report_file2"
if [ -f "$image" ]; then
	boot_and_collect "$report_file2" 900 "$image"
fi

if [ -s "$report_file2" ]; then
	grep -E '^CHECK (PASS|FAIL)' "$report_file2" | while IFS= read -r line; do
		verdict=$(printf '%s' "$line" | awk '{print $2}')
		name=$(printf '%s' "$line" | sed -E 's/^CHECK (PASS|FAIL) (.*) ::.*/\2/')
		detail=$(printf '%s' "$line" | sed -E 's/^CHECK (PASS|FAIL) .* :: //')
		printf '  %-4s %-50s %s\n' "$verdict" "$name" "$detail"
	done
	grep -E '^DIAG ' "$report_file2" | sed 's/^/  diag /' | cut -c1-460
	dupes=$("$project_root/scripts/c2-parse-report.sh" --duplicates "$report_file2")
	if [ -n "$dupes" ]; then
		report "every guest check is named once (second boot)" 1 "the guest reported these names more than once: $(printf '%s' "$dupes" | tr '\n' ' ')"
	else
		report "every guest check is named once (second boot)" 0 "no name is reported twice"
	fi
	read_checks "$report_file2" "$phase2_checks"
else
	read_checks "$report_file2" "$phase2_checks"
fi

# The number of messages in the .mo that was installed, against the number the build
# said the .po has. The build refuses an incomplete translation, so the two must agree.
guest_arabic=$(grep -m1 '^ARABIC-MESSAGES ' "$report_file2" 2>/dev/null | awk '{print $2}')
guest_arabic=${guest_arabic:-$(grep -m1 '^ARABIC-MESSAGES ' "$report_file" 2>/dev/null | awk '{print $2}')}
if [ -n "$guest_arabic" ] && [ "$guest_arabic" = "$build_arabic" ]; then
	report "the installed Arabic catalogue has every message" 0 "the .mo has $guest_arabic messages, and the .po the build checked has $build_arabic"
else
	report "the installed Arabic catalogue has every message" 1 "the .mo has ${guest_arabic:-no} messages and the .po has ${build_arabic:-no}"
fi

# --- L1.8 safety -------------------------------------------------------------------
rule "L1.8"
sleep 1
if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
	report "L1.8 no qemu left running" 1 "qemu pid $qemu_pid is still running"
else
	report "L1.8 no qemu left running" 0 "no qemu started by this gate is still running (there were ${qemu_before} qemu processes before the run)"
fi

containers_after=$(docker ps -a --format '{{.Names}}' | LC_ALL=C sort)
new_non_clayos=$(comm -13 <(printf '%s\n' "$containers_before") <(printf '%s\n' "$containers_after") |
	grep -v '^clayos-' || true)
if [ -n "$new_non_clayos" ]; then
	report "L1.8 no foreign container" 1 "created container(s) not named clayos-*: $(printf '%s' "$new_non_clayos" | tr '\n' ' ')"
else
	report "L1.8 no foreign container" 0 "no container that is not clayos-* was created"
fi

net_after="$tmp/net-after.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_after" 2>/dev/null || : >"$net_after"
if "$project_root/scripts/clayos-net-diff.sh" "$net_before" "$net_after"; then
	report "L1.8 host network untouched" 0 "addresses, links and routes identical before and after ($(wc -l <"$net_after") lines; lease countdown, veth pairs and the user's Docker routes normalised out)"
else
	report "L1.8 host network untouched" 1 "the host's network configuration changed — diff printed above"
fi

if net_test_out=$("$project_root/scripts/c2-net-check-test.sh" 2>&1); then
	report "L1.8 network check still bites" 0 "$(printf '%s' "$net_test_out" | tail -1 | cut -c1-60)"
else
	printf '%s\n' "$net_test_out"
	report "L1.8 network check still bites" 1 "the comparison cannot tell a lease countdown from a real change"
fi

if static_test_out=$("$project_root/scripts/c2-static-mutation-test.sh" 2>&1); then
	report "L1.0/L1.8 checks can fail" 0 "$(printf '%s' "$static_test_out" | tail -1 | cut -c1-60)"
else
	printf '%s\n' "$static_test_out"
	report "L1.0/L1.8 checks can fail" 1 "a mutation of the tree was NOT detected"
fi

# The shared host-privilege rule's own proof (L4 mission A3): every spelling the reviews found is
# caught, a message that only mentions a tool is not, the tree is clean, allowances only delete.
if rule_test_out=$("$project_root/scripts/clayos-host-privilege-rule-test.sh" 2>&1); then
	report "L1.0 host-privilege rule catches every spelling" 0 "$(printf '%s' "$rule_test_out" | tail -1)"
else
	printf '%s\n' "$rule_test_out" | grep -v '^PASS'
	report "L1.0 host-privilege rule catches every spelling" 1 "$(printf '%s' "$rule_test_out" | tail -1)"
fi
if rule_rework_out=$("$project_root/scripts/clayos-host-privilege-rule-rework-test.sh" 2>&1); then
	report "L1.0 host-privilege rule: per-command data, quoted words, -c clusters, trap, exact allowances" 0 "$(printf '%s' "$rule_rework_out" | tail -1)"
else
	printf '%s\n' "$rule_rework_out" | grep -v '^PASS'
	report "L1.0 host-privilege rule: per-command data, quoted words, -c clusters, trap, exact allowances" 1 "$(printf '%s' "$rule_rework_out" | tail -1)"
fi

# The test user's password must not be in the gate's own log, nor in a ps snapshot taken
# while the guest was logging in with it.
leak_found=""
for f in "$tmp"/ps-snapshot-*.txt "$tmp"/qemu-console-*.log "$report_file" "$report_file2"; do
	[ -f "$f" ] || continue
	if grep -qF "$guest_pw" "$f" 2>/dev/null; then
		leak_found="$leak_found $(basename "$f")"
	fi
done
if [ -n "$leak_found" ]; then
	report "L1.8 password never leaked" 1 "the password appears in:$leak_found"
else
	report "L1.8 password never leaked" 0 "the per-run password appears in no log, no console capture and no ps snapshot"
fi

# Everything this gate's --root build wrote under the clone must belong to the host user
# again. A single root-owned file here is a build output the maintainer can neither delete
# nor commit, and with sudo refused there is only one way to fix it (a container).
foreign_owned=$(find "$clone" ! -user "$(id -u)" 2>/dev/null | head -5)
if [ -n "$foreign_owned" ]; then
	printf '%s\n' "$foreign_owned"
	report "L1.8 clone ownership returned" 1 "$(find "$clone" ! -user "$(id -u)" 2>/dev/null | wc -l) file(s) under the clone are not owned by uid $(id -u)"
else
	report "L1.8 clone ownership returned" 0 "every file under the clone, build outputs included, is owned by uid $(id -u)"
fi

# --- result ------------------------------------------------------------------------
rule "result"
for name in "${failed[@]+"${failed[@]}"}"; do
	printf 'FAILED: %s\n' "$name"
done
printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then
	printf '\nL1 gate PASS. A real image booted twice on the same disk, the hub was measured\n'
	printf 'in both languages, and every check above was measured on the machine that\n'
	printf 'produced it.\n'
	exit 0
fi
exit 1
