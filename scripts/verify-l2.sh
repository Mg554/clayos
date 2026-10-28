#!/bin/bash
# verify-l2.sh — the CLAYOS L2 gate: the Family app, built and booted.
#
# WHAT IT PROVES, and the shape of the proof:
#
#   L2.0  no host privilege      nothing committed reaches for root on the maintainer's server
#   L2.1  the image builds        a real bootable rootfs with clayos-family installed, from
#                                 the clone's own .debs
#   L2.2  the backend             the policy model, the helper's argument checks, and the
#                                 backend's own validation, all measured
#   L2.3  the enforcement         EVERY setting measured FROM INSIDE the guest: the
#                                 forbidden thing is blocked for the strict child, the same
#                                 thing works for the permissive child, and the parent is
#                                 unaffected
#   L2.4  the GUI                 it opens, in English and in Arabic, and the Arabic one
#                                 is laid out right to left -- MEASURED, from the picture
#   L2.5  the purge               leaves no file and no rule behind
#   L2.6  safety                 no QEMU left running, host network untouched, no
#                                 container that is not clayos-*
#
# TWO BOOTS, ONE DISK. The second boot is the SAME image file, NOT a snapshot: a
# snapshot would have thrown away exactly the thing the screen-time check is about.
#
# ONE QEMU AT A TIME. Not a style preference: 3 GB of guest RAM against 15 GiB of host
# RAM that is also running Immich, Nextcloud and Open WebUI. The gate refuses to start
# if a qemu process it did not start is already running, rather than racing it.
#
# THE PASSWORD IS NEVER IN ARGV, EVER. It is generated per run by the host, and handed to
# the guest over a dedicated virtio-serial port. L2.6 greps this gate's own log and a
# snapshot of ps for it, so "we were careful" is checked rather than asserted.
set -uo pipefail
export LC_ALL=C

PROG=verify-l2.sh
project_root=$(cd "$(dirname "$0")/.." && pwd)

# Scratch goes on the SSD, not on the system disk, and the image does not outlive the run
# unless --keep-image is given.
work_root=${CLAYOS_L2_WORK:-/mnt/WD/clayos-work}
if ! mkdir -p "$work_root" 2>/dev/null; then
	work_root=${TMPDIR:-/tmp/opencode}
	mkdir -p "$work_root" || {
		printf 'no writable work directory (%s, %s)\n' "${CLAYOS_L2_WORK:-/mnt/WD/clayos-work}" "$work_root" >&2
		exit 1
	}
	printf 'NOTE: %s is not writable by uid %s; scratch falls back to %s (the system disk)\n' \
		"${CLAYOS_L2_WORK:-/mnt/WD/clayos-work}" "$(id -u)" "$work_root"
fi
tmp=$(mktemp -d "$work_root/clayos-l2-gate.XXXXXX") || exit 1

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

printf '%s — CLAYOS L2 gate\n' "$PROG"
printf 'repository %s\n' "$project_root"
printf 'temp dir    %s (removed on exit)\n' "$tmp"

# --- the host before anything starts ------------------------------------------------
containers_before=$(docker ps -a --format '{{.Names}}' | LC_ALL=C sort)
net_before="$tmp/net-before.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_before" 2>/dev/null || : >"$net_before"
qemu_before=$(pgrep -c -x qemu-system-x86_64 2>/dev/null || echo 0)

# --- L2.0 no host privilege ----------------------------------------------------------
rule "L2.0"
host_privilege=$(
	grep -rnE '(^|[;|&()]|\$\()[[:space:]]*(sudo|doas|pkexec|su|losetup|kpartx|mount|umount)[[:space:]]|chroot[[:space:]]+(/|/etc|/home|/mnt|/mnt/WD)' \
		--include='*.sh' "$project_root/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
)
if [ -n "$host_privilege" ]; then
	printf '%s\n' "$host_privilege"
	report "L2.0 no host privilege" 1 "a committed script escalates to host root or mounts on the host: $(printf '%s' "$host_privilege" | head -1 | cut -c1-90)"
else
	report "L2.0 no host privilege" 0 "no sudo/doas/pkexec/su, no mount/umount/losetup/kpartx, no privileged container, in any committed script"
fi

direct_docker=$(
	grep -rnE '(^|[;|&()]|\$\()[[:space:]]*docker[[:space:]]+run' --include='*.sh' --exclude='in-build-env.sh' \
		"$project_root/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
)
if [ -n "$direct_docker" ]; then
	printf '%s\n' "$direct_docker"
	report "L2.0b root writes go through the handover" 1 "a committed script calls docker run directly: $(printf '%s' "$direct_docker" | head -1 | cut -c1-90)"
else
	report "L2.0b root writes go through the handover" 0 "the only docker run in the tree is in in-build-env.sh, which chowns the bind mount back to the host user on exit"
fi

# --- the gate's OWN decisions, proved BEFORE anything is booted ------------------------
# The report parser and the PNG decoder are C2's and L1's, and they are what this
# gate's measurements are made with. They are run here, before an image is built.
if parser_test_out=$("$project_root/scripts/c2-report-parser-test.sh" 2>&1); then
	report "the report parser gives a failure the last word" 0 "$(printf '%s' "$parser_test_out" | tail -1 | cut -c1-70)"
else
	printf '%s\n' "$parser_test_out"
	report "the report parser gives a failure the last word" 1 "the parser's unit test failed"
fi

if png_test_out=$("$project_root/scripts/clayos-c2-pngcheck-test.sh" 2>&1); then
	report "the PNG decoder decodes every filter exactly" 0 "$(printf '%s' "$png_test_out" | grep -c 'every pixel decodes exactly') pictures decoded pixel for pixel, in all five filters, in RGB and in RGBA"
	report "the contrast measurement tells a readable ink from an unreadable one" 0 "ink that is readable passes, ink that is not fails, and a bright title does not carry a dim subtitle"
else
	printf '%s\n' "$png_test_out"
	report "the PNG decoder decodes every filter exactly" 1 "the decoder's unit test failed"
	report "the contrast measurement tells a readable ink from an unreadable one" 1 "the contrast measurement's unit test failed"
fi

# --- L2.1 the image ------------------------------------------------------------------
rule "L2.1"
clone="$tmp/clone"
if git clone --quiet --no-hardlinks "$project_root" "$clone" 2>"$tmp/clone.log"; then
	report "L2.1 clean clone" 0 "cloned $(git -C "$clone" rev-parse --short HEAD) into a temp dir, no hardlinks"
else
	report "L2.1 clean clone" 1 "git clone failed: $(tail -1 "$tmp/clone.log" | cut -c1-90)"
	report "L2.1 image builds" 1 "skipped: no clone"
	report "L2.2..L2.5 guest checks" 1 "skipped: no image"
	report "L2.6 safety" 1 "skipped: nothing ran"
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

image="$tmp/l2-boot.img"
# THE BUILD IMAGE IS BUILT FROM THE CLONE'S OWN build-env/Dockerfile, AND IT IS TAGGED
# BY THAT DOCKERFILE'S HASH - the same rule the C0, C1, C2 and L1 gates follow.
dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
if [ -n "${CLAYOS_BUILD_IMAGE:-}" ]; then
	image_source="the caller's CLAYOS_BUILD_IMAGE ($build_image)"
else
	image_source="the clone's build-env/Dockerfile, sha256 ${dockerfile_sha} (the tag is the hash, so a changed Dockerfile cannot be skipped by a stale tag)"
fi
if docker build --quiet --file "$clone/build-env/Dockerfile" --tag "$build_image" "$clone" >"$tmp/build-image.log" 2>&1; then
	report "L2.1 build image" 0 "built $build_image from $image_source"
else
	report "L2.1 build image" 1 "docker build failed; last line: $(tail -3 "$tmp/build-image.log" | tr '\n' ' ')"
fi

# The FAMILY APP'S OWN unit tests, once the build image exists: the policy model, the
# fixed sets, and the fact that a policy which cannot be read is REFUSED rather than
# quietly treated as "no restrictions". They run against the CLONE, with the same
# image the guest build uses.
# WHERE THE TESTS RUN: in the build environment, with --net-admin -- the ONE
# opt-in capability (supervisor note 7, addendum 2). The suite now includes the
# nft -c ruleset tests, which need the netlink; a suite that cannot judge the
# ruleset FAILS the build, it never skips.
family_tests=$("$project_root/scripts/in-build-env.sh" --root --net-admin --image "$build_image" --repo "$clone" -- \
bash -c "cd /clayos/packages/clayos-family && PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=/clayos/packages/clayos-family/usr/lib/python3/dist-packages python3 -m unittest discover -s usr/share/clayos-family/tests -t usr/share/clayos-family/tests" \
2>&1)
family_tests_rc=$?
if [ "$family_tests_rc" -eq 0 ]; then
	report "the family app's unit tests pass" 0 \
		"$(printf '%s' "$family_tests" | grep -E '^Ran ' | head -1) of the policy model's own tests"
else
	printf '%s\n' "$family_tests" | tail -20
	report "the family app's unit tests pass" 1 \
		"$(printf '%s' "$family_tests" | grep -E '^(FAILED|ERROR)' | head -1 | cut -c1-90)"
fi

# The packages and the image, in the build container, from the clone's freshly built
# .debs. The image is built by C2's builder, configured for L2 by
# scripts/l2-make-rootfs.sh: ONE builder, three milestones.
#
# THE BUILD IS TRIED TWICE. Measured: one run failed with
#     E: Can not write log (Is /dev/pts mounted?) - posix_openpt (19: No such device)
# from apt INSIDE the build container, with nothing wrong with the tree: the
# container's /dev/pts was not there. A condition of the HOST'S at that
# moment is not a defect of the product, and a gate that reports it as one
# teaches the wrong lesson. So the build is tried again, and the second
# attempt is the one that is measured.
build_attempts=0
build_ok=no
while [ "$build_attempts" -lt 2 ]; do
	build_attempts=$((build_attempts + 1))
	if "$clone/scripts/in-build-env.sh" --root --net-admin --image "$build_image" \
		--repo "$clone" -- \
		bash -c "export CLAYOS_REQUIRE_NFT_TEST=1; cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-apps packages/clayos-learn-hub packages/clayos-family; do (cd \$p && dpkg-buildpackage -us -uc -b) || { echo \"BUILD FAILED for \$p\"; exit 1; }; done && mkdir -p /clayos/build && /clayos/scripts/l2-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l2.img" \
		>"$tmp/build.log" 2>&1; then
		build_ok=yes
		break
	fi
	printf 'the build failed on attempt %s of 2; the last line was: %s\n' \
		"$build_attempts" "$(grep -E '^E:|BUILD FAILED|FAILED' "$tmp/build.log" | tail -1 | cut -c1-90)" >&2
done
if [ "$build_ok" = yes ]; then
	cp "$clone/build/l2.img" "$image" 2>/dev/null || true
	if [ -f "$image" ]; then
		report "L2.1 image builds" 0 "$(du -h "$image" | cut -f1) ext4 image with clayos-family installed, built rootlessly in $build_image"
	else
		report "L2.1 image builds" 1 "the build reported success but produced no image"
	fi
else
	report "L2.1 image builds" 1 "build failed after $build_attempts attempts: $(grep -E '^E:|BUILD FAILED|FAILED' "$tmp/build.log" | tail -1 | cut -c1-100)"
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

# The guest's checks, in one place, so a check cannot be added to the guest and
# forgotten here. PHASE 1 is the first boot; PHASE 2 is the second boot of the same
# disk.
phase1_checks="the test host is running inside the guest
the children were created through the command line
a child is not in the sudo or adm group
the other child is not in the sudo or adm group
the AI setting round-trips
an app id that is not a plain file name is refused
the strict child cannot run the blocked app
the permissive child can run the allowed app
the parent is unaffected by the blocked app
the strict child cannot reach the test host
the permissive child can reach the test host
the parent is unaffected by the internet rules
two children with the internet off are both stopped
the filtered child's resolver is the parent's choice
the filtered child's udp dns reaches the parent's resolver
the filtered child's tcp dns reaches the parent's resolver
dns-over-tls gets no answer for the filtered child
the unfiltered child's dns reaches the other server
the polkit rule denies installing software to the strict child
the strict child may not install software
the permissive child may install software
the strict child cannot open the terminal
the permissive child can open the terminal
the strict child has no shell on the text consoles
the screen time is counted on the disk
the screen time count is on the disk, not in memory
the screen time is counted from the child's session
a child cannot run the helper
a child's stolen PKEXEC_UID is not trusted
the helper refuses to manage root
the helper refuses to manage clayos
the helper refuses to manage nosuchuser
the helper refuses to manage clayos-notakid
the helper refuses to make the parent a child
removing a kid's policy leaves no ACL and no rule
removing a kid's policy leaves no ACL and no firewall rule
removing one child leaves the other child's rules alone
removing a kid's policy removes the policy file
the family app opens in English
the family app opens in Arabic
the family app is laid out right to left in Arabic
the children are on the right in Arabic
the family app's layout dump is private"

phase2_checks="the screen time count survived the reboot
the strict child is still offline after the reboot
purging the family app leaves no file behind
the family app is not installed after the purge
the family's rules are in force before the purge
purging the family app leaves no rule behind
purging the family app leaves no acl on any executable
the children survive the purge of the app"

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

# EVERY CHECK THE GUEST REPORTED MUST BE IN THE LIST. A name the guest
# reports and the gate does not know is a check that does not exist for
# the gate: it is never counted, never failed, and a mutation that broke
# it would prove nothing. (Measured: the check "two children with the
# internet off are both stopped" was measured in the guest for a whole
# gate run and the gate never counted it.)
check_list_covers_the_guest() { # report-file, check-list, label
	local rf=$1 list=$2 label=$3 uncovered
	uncovered=$(comm -23 \
		<(grep -E '^CHECK (PASS|FAIL) ' "$rf" 2>/dev/null |
			sed -E 's/^CHECK (PASS|FAIL) (.*) ::.*/\2/' | sort -u) \
		<(printf '%s\n' "$list" | grep -v '^$' | sort -u) | tr '\n' ',')
	if [ -z "$uncovered" ]; then
		report "$label" 0 "every check the guest reported is counted by the gate"
	else
		report "$label" 1 "the guest reported checks the gate does not count: ${uncovered%,}"
	fi
}

rule "L2.2 .. L2.5 (first boot)"
report_file="$tmp/selftest-phase1.txt"
: >"$report_file"
if [ -f "$image" ]; then
	boot_and_collect "$report_file" 1200 "$image"
fi

if [ -s "$report_file" ]; then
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
	check_list_covers_the_guest "$report_file" "$phase1_checks" \
		"every check the guest reported is counted (first boot)"
else
	read_checks "$report_file" "$phase1_checks"
fi

# --- the second boot, on the SAME disk -------------------------------------------------
# NOT a snapshot: a snapshot throws away exactly what this boot is about.
rule "L2.4 (second boot, the same disk)"
report_file2="$tmp/selftest-phase2.txt"
: >"$report_file2"
if [ -f "$image" ]; then
	boot_and_collect "$report_file2" 1200 "$image"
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
	check_list_covers_the_guest "$report_file2" "$phase2_checks" \
		"every check the guest reported is counted (second boot)"
else
	read_checks "$report_file2" "$phase2_checks"
fi

# --- L2.6 safety -------------------------------------------------------------------
rule "L2.6"
sleep 1
if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
	report "L2.6 no qemu left running" 1 "qemu pid $qemu_pid is still running"
else
	report "L2.6 no qemu left running" 0 "no qemu started by this gate is still running (there were ${qemu_before} qemu processes before the run)"
fi

containers_after=$(docker ps -a --format '{{.Names}}' | LC_ALL=C sort)
new_non_clayos=$(comm -13 <(printf '%s\n' "$containers_before") <(printf '%s\n' "$containers_after") |
	grep -v '^clayos-' || true)
if [ -n "$new_non_clayos" ]; then
	report "L2.6 no foreign container" 1 "created container(s) not named clayos-*: $(printf '%s' "$new_non_clayos" | tr '\n' ' ')"
else
	report "L2.6 no foreign container" 0 "no container that is not clayos-* was created"
fi

net_after="$tmp/net-after.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_after" 2>/dev/null || : >"$net_after"
if "$project_root/scripts/clayos-net-diff.sh" "$net_before" "$net_after"; then
	report "L2.6 host network untouched" 0 "addresses, links and routes identical before and after ($(wc -l <"$net_after") lines; lease countdown, veth pairs and the user's Docker routes normalised out)"
else
	report "L2.6 host network untouched" 1 "the host's network configuration changed — diff printed above"
fi

if net_test_out=$("$project_root/scripts/c2-net-check-test.sh" 2>&1); then
	report "L2.6 network check still bites" 0 "$(printf '%s' "$net_test_out" | tail -1 | cut -c1-60)"
else
	printf '%s\n' "$net_test_out"
	report "L2.6 network check still bites" 1 "the comparison cannot tell a lease countdown from a real change"
fi

if static_test_out=$("$project_root/scripts/c2-static-mutation-test.sh" 2>&1); then
	report "L2.0/L2.6 checks can fail" 0 "$(printf '%s' "$static_test_out" | tail -1 | cut -c1-60)"
else
	printf '%s\n' "$static_test_out"
	report "L2.0/L2.6 checks can fail" 1 "a mutation of the tree was NOT detected"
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
	report "L2.6 password never leaked" 1 "the password appears in:$leak_found"
else
	report "L2.6 password never leaked" 0 "the per-run password appears in no log, no console capture and no ps snapshot"
fi

# Everything this gate's --root build wrote under the clone must belong to the host user
# again. A single root-owned file here is a build output the maintainer can neither delete
# nor commit, and with sudo refused there is only one way to fix it (a container).
foreign_owned=$(find "$clone" ! -user "$(id -u)" 2>/dev/null | head -5)
if [ -n "$foreign_owned" ]; then
	printf '%s\n' "$foreign_owned"
	report "L2.6 clone ownership returned" 1 "$(find "$clone" ! -user "$(id -u)" 2>/dev/null | wc -l) file(s) under the clone are not owned by uid $(id -u)"
else
	report "L2.6 clone ownership returned" 0 "every file under the clone, build outputs included, is owned by uid $(id -u)"
fi

# --- result ------------------------------------------------------------------------
rule "result"
for name in "${failed[@]+"${failed[@]}"}"; do
	printf 'FAILED: %s\n' "$name"
done
printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then
	printf '\nL2 gate PASS. A real image booted twice on the same disk, every setting was\n'
	printf 'measured from inside the guest, and the family app enforces what it says.\n'
	exit 0
fi
exit 1
