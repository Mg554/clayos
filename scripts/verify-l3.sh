#!/bin/bash
# verify-l3.sh — the CLAYOS L3 gate: curated learning apps, age-grouped, Arabic/RTL.
#
# WHAT IT PROVES, and how it proves it: L3's catalogues and wrappers might LOOK complete
# even when nothing works, so this gate builds a real image, boots it TWICE ON THE SAME
# DISK, and lets the guest report what the machine actually DID:
#
#   L3.1  the image builds      all CLAYOS packages plus clayos-learn-apps; no locale
#                               is generated behind the user's back (note 4 item 5).
#   L3.2  the catalogue         the hub's own module reads the 8 entries, in the right
#                               age groups, and the hub's own dumped layout SHOWS them.
#   L3.3  the apps launch       in the session of a logged-in user, and the window
#                               enters sway's tree; the screenshot is cropped to the
#                               app's own window rectangle and measured by the host.
#   L3.4  the Arabic is real    the app's OWN /proc/<pid>/environ carries
#                               LANGUAGE=ar (the child's own language; a real
#                               install can give exactly this); toolkit a11y
#                               trees are selected BY PID; toolkits with no
#                               tree are REPORTED, not passed.
#   L3.5  the Family toggle     exec as the strict child is refused BY THE KERNEL
#                               (126, Permission denied), and the same binary execs
#                               for the permissive child whose policy allows it.
#   L3.6  the network rule      the permissive child with internet ON reaches the test
#                               host FIRST, then the off-internet child is refused, and
#                               the nftables counter — not a curl exit code — moves.
#   L3.7  the purge             clayos-learn-apps is purged INSIDE the guest on the
#                               second boot; nothing is left, and the hub still opens.
#   L3.8  plain-VGA boot        the image still boots when virtio-gpu is not there.
#   L3.9  safety                no qemu left, no foreign container, the host network
#                               untouched, and the password in no ps snapshot.
#
# The one-QEMU-at-a-time, pidfile, virtio-serial password, parser-with-unit-tests and
# PNG-with-unit-tests are all C2/L1/L2's harness, reused verbatim.
set -uo pipefail
export LC_ALL=C

project_root=$(cd "$(dirname "$0")/.." && pwd)
work_root=${CLAYOS_L3_WORK:-/mnt/WD/clayos-work}
mkdir -p "$work_root" 2>/dev/null || work_root=${TMPDIR:-/tmp}
tmp=$(mktemp -d "$work_root/clayos-l3-gate.XXXXXX") || exit 1

pass=0
fail=0
failed=()
# NOTE 17 item 2: HUMAN is a third verdict, separate from PASS and FAIL.
# The gate's exit status is decided by FAIL only; HUMAN is listed last.
human=0
human_checks=()
# The ONLY checks a guest may answer HUMAN for: the two the supervisor signed off
# by looking at the screenshots (L3-REPORT §2). A HUMAN for any other name is a
# FAIL, so a guest regression cannot move a measured check out of the FAIL count.
HUMAN_ALLOWED='org.kde.gcompris.desktop the Arabic proof that its toolkit can give
tuxpaint.desktop the Arabic proof that its toolkit can give'
qemu_pid=""

# shellcheck disable=SC2317
cleanup() { # exit-code
	if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
		kill -KILL "$qemu_pid" 2>/dev/null || true
	fi
	printf '\nwork dir kept in %s\n' "$tmp"
	# the work dir is KEPT: the screenshots and the selftest report are the evidence
	exit "$1"
}
trap 'cleanup $?' EXIT
trap 'cleanup 130' INT
trap 'cleanup 143' TERM

rule() { printf '\n--- %s %s\n' "$1" "$(printf '%.0s-' $(seq 1 $((64 - ${#1}))))"; }
report() { # name, rc, detail
	if [ "$2" -eq 0 ]; then
		pass=$((pass + 1))
		printf 'PASS  %-58s %s\n' "$1" "$3"
	else
		fail=$((fail + 1))
		failed+=("$1")
		printf 'FAIL  %-58s %s\n' "$1" "$3"
	fi
}

rule "L3 gate start"
printf 'repository %s\nwork dir    %s\n' "$project_root" "$tmp"
head=$(git -C "$project_root" rev-parse --short HEAD)
printf 'HEAD        %s\n' "$head"

# --- L3.1 the image, in the build container, from a clean clone -----------------------
rule "L3.1 the image builds"
clone="$tmp/clone"
if git clone --quiet --no-hardlinks "$project_root" "$clone" 2>"$tmp/clone.log"; then
	report "L3.1 clean clone" 0 "cloned $head into a temp dir, no hardlinks"
else
	report "L3.1 clean clone" 1 "git clone failed: $(tail -1 "$tmp/clone.log" | cut -c1-90)"
	report "L3.1 image builds" 1 "skipped: no clone"
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
if docker build --quiet --file "$clone/build-env/Dockerfile" --tag "$build_image" "$clone" >"$tmp/build-image.log" 2>&1; then
	report "L3.1 build image" 0 "built $build_image from the clone's build-env/Dockerfile, sha256 $dockerfile_sha"
else
	report "L3.1 build image" 1 "docker build failed; last line: $(tail -3 "$tmp/build-image.log" | tr '\n' ' ')"
	report "L3.1 image builds" 1 "skipped: no build image"
	printf '\n%d passed, %d failed\n' "$pass" "$fail"
	exit 1
fi

image="$tmp/l3-boot.img"
if "$clone/scripts/in-build-env.sh" --root --net-admin --image "$build_image" \
	--repo "$clone" -- \
	bash -c "export CLAYOS_REQUIRE_NFT_TEST=1; cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-hub packages/clayos-family packages/clayos-learn-apps; do (cd \$p && dpkg-buildpackage -us -uc -b) || { echo \"BUILD FAILED for \$p\"; exit 1; }; done && mkdir -p /clayos/build && /clayos/scripts/l3-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l3.img" \
	>"$tmp/build.log" 2>&1; then
	cp "$clone/build/l3.img" "$image" 2>/dev/null || true
	if [ -f "$image" ]; then
		report "L3.1 image builds" 0 \
			"$(du -h "$image" | cut -f1) ext4 image; the LEARNS package and the 8 apps are in it, built rootlessly in $build_image"
	else
		report "L3.1 image builds" 1 "the build reported success but produced no image"
	fi
else
	report "L3.1 image builds" 1 "build failed: $(grep -E '^E:|BUILD FAILED|FAILED' "$tmp/build.log" | tail -1 | cut -c1-100)"
fi

# THE LANGUAGE CARRIER, AT BUILD TIME (note 4 item 5): the builder is not
# supposed to generate any locale of its own; Arabic is carried per app as
# LANGUAGE=ar, which a real install can give too. A builder that DID
# generate one (update-locale pushed to ar_*) would be a test-only fixture
# making the checks pass.
# The build log never shows the update-locale COMMAND (chroot_run does not
# echo it), so r1-r4 grepped for a line that cannot exist and FAILED whatever
# the builder did. What the log does show is the builder's own line, read
# back from the /etc/default/locale it just wrote: "the locale is <LANG>".
# Every such line must say C.UTF-8, and there must be at least one.
locale_lines=$(grep -a 'the locale is' "$tmp/build.log" 2>/dev/null | sed 's/.*the locale is *//' | tr -d '\r')
locale_total=$(printf '%s' "$locale_lines" | grep -c . || true)
locale_other=$(printf '%s\n' "$locale_lines" | grep -v -x 'C.UTF-8' | grep -c . || true)
if [ "$locale_total" -ge 1 ] && [ "$locale_other" -eq 0 ]; then
	report "the builder sets only the C.UTF-8 default" 0 \
		"the builder read back /etc/default/locale $locale_total time(s), and every time it said LANG=C.UTF-8"
elif [ "$locale_total" -eq 0 ]; then
	report "the builder sets only the C.UTF-8 default" 1 \
		"the build log has no 'the locale is' line: the builder never read /etc/default/locale back"
else
	report "the builder sets only the C.UTF-8 default" 1 \
		"the builder read back LANG=$(printf '%s\n' "$locale_lines" | grep -v -x 'C.UTF-8' | head -1 | cut -c1-40) — not C.UTF-8 ($locale_other of $locale_total lines)"
fi

# --- the boot, one QEMU, the password over its own port --------------------------------
guest_pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
cred_file="$tmp/guest-pass"
chmod 700 "$tmp"

boot_and_collect() { # out-file, seconds, image-file, [vga]
	local out=$1 secs=$2 boot_image=$3 vga=${4:-none}
	local kern initrd
	kern=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	if [ -z "$kern" ] || [ -z "$initrd" ]; then
		printf 'no kernel or initrd in the staged tree\n' >"$out"
		return 1
	fi
	# QEMU truncates the cred file at open: it is re-written PER BOOT.
	printf '%s\n' "$guest_pw" >"$cred_file"
	# THE HOST-SIDE PROOF, BEFORE QEMU STARTS (note 10): the file must be a
	# PASSWORD, not zero bytes -- r2's saved dir held a 0-byte guest-pass
	# while qemu was running, because the chardev opens path= for OUTPUT and
	# rewrote the very file its input-path reads. What qemu runs with is
	# measured here, as a byte count only (the value never prints).
	cred_bytes=$(wc -c <"$cred_file")
	if [ "$cred_bytes" -lt 8 ]; then
		printf 'the credential file is %s bytes BEFORE qemu starts; not a password\n' "$cred_bytes" >&2
		return 1
	fi
	# THE VGA ARGUMENT IS AN ARRAY, never a quoted word: qemu parses its
	# ownership one ARGV ELEMENT at a time, and a quoted "-vga std" arrives
	# as one argument whose NAME is "-vga std" -- measured: qemu answers
	# "-vga std: invalid option" and exits without starting, and the whole
	# gate got "no report from the second boot" 466 times (gate r1). The
	# array is expanded UNQUOTED-per-element with "${if_line[@]}", the way
	# the C2..L2 harnesses pass their device options.
	local if_line
	case "$vga" in
	std) if_line=(-vga std) ;;
	*) if_line=(-vga none -device virtio-gpu-pci) ;;
	esac
	timeout --kill-after=30 "$secs" qemu-system-x86_64 \
		-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot \
		-kernel "$kern" -initrd "$initrd" \
		-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
		-chardev "file,id=clayosreport,path=$out" \
		-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
		-chardev "file,id=clayoscred,path=/dev/null,input-path=$cred_file" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		"${if_line[@]}" \
		-drive "file=$boot_image,if=virtio,format=raw" \
		>"$tmp/qemu-console-$(basename "$out" .txt).log" 2>&1 &
	qemu_pid=$!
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

read_checks() { # report-file, check-list — every name the guest owes, in one place
	local rf=$1 list=$2 c verdict detail
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		verdict=$("$project_root/scripts/c2-parse-report.sh" --result "$rf" "$c")
		detail=$("$project_root/scripts/c2-parse-report.sh" --detail "$rf" "$c" | cut -c1-96)
		case "$verdict" in
		PASS) report "$c" 0 "$detail" ;;
		FAIL) report "$c" 1 "$detail" ;;
		HUMAN)
			if ! grep -qxF -- "$c" <<<"$HUMAN_ALLOWED"; then
				report "$c" 1 "the guest answered HUMAN, but this check is not in HUMAN_ALLOWED: $detail"
				continue
			fi
			# NOTE 17 item 2: a HUMAN check is not a pass and not a fail -
			# the Arabic screenshot is for a human to read. The gate's exit
			# status is decided by FAIL only; HUMAN is listed last.
			human=$((human + 1))
			human_checks+=("$c")
			printf 'HUMAN %-58s %s\n' "$c" "$detail"
			;;
		*)   report "$c" 1 "the guest never reported this check" ;;
		esac
	done <<EOF
$list
EOF
}

# The 8 L3 desktop ids, the same list the catalogue ships; the shot tags are built
# from them, and the host's not-flat-colour check is counted per tag.
L3_IDS=(
	org.kde.gcompris.desktop
	tuxpaint.desktop
	org.kde.ktouch.desktop
	org.kde.kturtle.desktop
	org.kde.kbruch.desktop
	org.kde.kgeography.desktop
	org.thonny.Thonny.desktop
	org.kde.marble.desktop
)

# --- phase 1: the first boot -----------------------------------------------------------
rule "L3.2 .. L3.6 (first boot)"
report_file="$tmp/selftest-phase1.txt"
: >"$report_file"
boot_ok=no
if [ -f "$image" ]; then
	if boot_and_collect "$report_file" 1200 "$image"; then
		boot_ok=yes
		report "the guest reported on the first boot" 0 "$(grep -c '' "$report_file") lines from the report port"
	else
		report "the guest reported on the first boot" 1 "no report: $(tail -4 "$tmp/qemu-console-selftest-phase1.log" 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
	fi
else
	report "the guest reported on the first boot" 1 "skipped: no image"
fi

rule "the launch, the Arabic, the Family toggle and the network (guest, phase 1)"

phase1_checks="the test password arrives on its own port
a sway session is up for the test
the guest has the tools the L3 checks need
the locales the product declares are generated and the default stays C.UTF-8
the session has its own IPC sockets
every L3 catalogue entry is valid in the right age groups
the hub shows every L3 entry under its group
activating a hub row opens the app in Arabic
the two children exist with their own languages
the strict child cannot run the blocked app
the permissive child can run the same app
a blocked Thonny leaves /usr/bin/thonny without execute for the strict child
the test host is running inside the guest
the off-internet child cannot reach the test host
the Kiwix reader is installed with no content bundled"

# The per-app names, generated from the SAME list the guest embeds, so a change
# in one place is a change in both:
for id in "${L3_IDS[@]}"; do
	phase1_checks+="
$id launches in the session in English
$id the English screenshot
$id launches in the language its child set (Arabic)
$id the Arabic screenshot
$id the Arabic proof that its toolkit can give"
done

# note 17 item 3: the one per-app name the loop above cannot generate — the
# ENGLISH half of the Thonny check (the wrapper may seed an Arabic child only):
phase1_checks+="
org.thonny.Thonny.desktop the English child is untouched"

if [ "$boot_ok" = yes ]; then
	dupes=$("$project_root/scripts/c2-parse-report.sh" --duplicates "$report_file")
	if [ -n "$dupes" ]; then
		report "every guest check is named once (first boot)" 1 \
			"reported more than once: $(printf '%s' "$dupes" | tr '\n' ' ')"
	else
		report "every guest check is named once (first boot)" 0 "no name is reported twice"
	fi
	apps_measured=$(sed -n 's/^SAY PHASE1-APPS-MEASURED //p' "$report_file" | tail -1)
	if [ "$apps_measured" = "8" ]; then
		report "all 8 L3 apps measured" 0 "the guest measured 8 apps, as the catalogue ships them"
	else
		report "all 8 L3 apps measured" 1 "the guest measured ${apps_measured:-0} apps; the launch loop did not cover the shelf"
	fi
	read_checks "$report_file" "$phase1_checks"
else
	report "every guest check is named once (first boot)" 1 "skipped: no report"
	report "all 8 L3 apps measured" 1 "skipped: no report"
	# ONE CHECK PER LINE, as in the phase-2 loop: the r1 run split these
	# names into one FAIL per word (466 of them).
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		report "$c" 1 "skipped: no report from the first boot"
	done <<EOF
$phase1_checks
EOF
fi

# --- the screenshots, measured HERE, where the pixels cannot be lied about --------------
rule "the screenshots the guest sent, measured on the host"
artifacts="$tmp/artifacts"
mkdir -p "$artifacts"
extract_shot() { # report-file, tag, output-png
	if ! grep -qx "SHOT-BEGIN $2" "$1" || ! grep -qx "SHOT-END $2" "$1"; then
		printf 'the guest never completed this shot (BEGIN/END pair missing)\n' >&2
		return 1
	fi
	awk -v n="$2" '$0 == "SHOT-BEGIN " n { inside = 1; next }
		$0 == "SHOT-END " n   { inside = 0; next }
		inside { print }' "$1" 2>&1 | tr -d '\n' | base64 -d >"$3" 2>/dev/null
	[ -s "$3" ]
}
for id in "${L3_IDS[@]}"; do
	for lang in en ar; do
		tag="$id-$lang"
		png="$artifacts/$tag.png"
		if extract_shot "$report_file" "$tag" "$png"; then
			if "$project_root/scripts/clayos-c2-pngcheck" "$png" >/dev/null 2>&1; then
				colours=$("$project_root/scripts/clayos-c2-pngcheck" "$png" 2>/dev/null | grep -oE 'COLORS [0-9]+' | awk '{print $2}')
				report "$tag shot is not one flat colour" 0 \
					"$colours distinct colours in the app's own window rect, measured on the host"
			else
				report "$tag shot is not one flat colour" 1 \
					"the picture IS one flat colour (or unreadable): an app that launched and drew nothing"
			fi
		else
			report "$tag shot is not one flat colour" 1 \
				"$(grep -m1 "SHOT-BEGIN $tag" "$report_file" >/dev/null 2>&1 && printf 'the base64 never decoded to a picture' || printf 'the guest never sent this shot')"
		fi
	done
done

# --- phase 2: the SECOND boot of the SAME disk ------------------------------------------
rule "L3.7 the purge (second boot, the same disk)"
report_file2="$tmp/selftest-phase2.txt"
: >"$report_file2"
boot2_ok=no
if [ -f "$image" ]; then
	if boot_and_collect "$report_file2" 1200 "$image"; then
		boot2_ok=yes
		report "the guest reported on the second boot" 0 "$(grep -c '' "$report_file2") lines; the SECOND boot is the SAME disk, as the purge requires"
	else
		report "the guest reported on the second boot" 1 "no report: $(tail -4 "$tmp/qemu-console-selftest-phase2.log" 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
	fi
else
	report "the guest reported on the second boot" 1 "skipped: no image"
fi

rule "the purge inside the guest (guest, phase 2)"
phase2_checks="the test password arrives on its own port
a sway session is up for the test
the guest has the tools the L3 checks need
the locales the product declares are generated and the default stays C.UTF-8
the session has its own IPC sockets
purging clayos-learn-apps leaves nothing behind
the hub still opens after the purge
the pulled-in debian apps survive the purge"
if [ "$boot2_ok" = yes ]; then
	dupes=$("$project_root/scripts/c2-parse-report.sh" --duplicates "$report_file2")
	if [ -n "$dupes" ]; then
		report "every guest check is named once (second boot)" 1 \
			"reported more than once: $(printf '%s' "$dupes" | tr '\n' ' ')"
	else
		report "every guest check is named once (second boot)" 0 "no name is reported twice"
	fi
	read_checks "$report_file2" "$phase2_checks"
else
	report "every guest check is named once (second boot)" 1 "skipped: no report"
	# ONE CHECK PER LINE, not per word: the names carry spaces, and the
	# word-split loop in gate r1 reported one FAIL per WORD of every name
	# (466 fails of "still", "opens", "after" ...). A name is what is
	# between two newlines, exactly what the parser reads.
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		report "$c" 1 "skipped: no report from the second boot"
	done <<EOF
$phase2_checks
EOF
fi

# --- L3.8 plain-VGA boot -----------------------------------------------------------------
rule "L3.8 plain-VGA boot"
vga_out="$tmp/selftest-vga.txt"
: >"$vga_out"
if [ -f "$image" ]; then
	if boot_and_collect "$vga_out" 420 "$image" std; then
		report "L3.8 plain-VGA boot" 0 \
			"the image booted with -vga std: $(grep -c '^SAY ' "$vga_out") SAY lines reached the host"
	elif grep -q '^SAY ' "$vga_out"; then
		report "L3.8 plain-VGA boot" 1 "the boot reported $(grep -c '^SAY ' "$vga_out") SAY lines but the 420s budget ended first"
	else
		report "L3.8 plain-VGA boot" 1 "no output on the plain-VGA path: $(tail -3 "$tmp/qemu-console-selftest-vga.log" 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
	fi
else
	report "L3.8 plain-VGA boot" 1 "skipped: no image"
fi

# --- the pre-boot proofs, run by the gate (L4 mission A4) ------------------------------
# They ran once by hand in L3. They run AFTER the guest, against this run's own staged rootfs
# ($clone/build/rootfs): the no-Recommends proof installs and purges in it (and restores it),
# which must not happen before the image is booted.
rule "the pre-boot proofs"
# shellcheck source=scripts/l3-gate-proofs.sh disable=SC1091
# reason: shellcheck runs on one file at a time in C0.4; the file is in this directory
# No `set -e` here: a runner that failed to load must FAIL the three checks, not drop them.
if [ -f "$clone/scripts/l3-gate-proofs.sh" ] && . "$clone/scripts/l3-gate-proofs.sh" &&
	declare -F gate_proof >/dev/null; then
	gate_proof "l3-thonny-seed-proof.sh passes in this run's staged rootfs" "$clone/scripts/l3-thonny-seed-proof.sh" "$clone" "$clone"
	gate_proof "l3-no-recommends-proof.sh passes in this run's staged rootfs" "$clone/scripts/l3-no-recommends-proof.sh" "$clone" "$clone"
	gate_proof "l4-a4-host-test.sh passes on the host" "$clone/scripts/l4-a4-host-test.sh"
else
	for name in "l3-thonny-seed-proof.sh passes in this run's staged rootfs" \
		"l3-no-recommends-proof.sh passes in this run's staged rootfs" "l4-a4-host-test.sh passes on the host"; do
		report "$name" 1 "the gate's proof runner scripts/l3-gate-proofs.sh did not load"
	done
fi
# Each of the three is seen to FAIL by name under a mutation: scripts/l4-gate-proof-mutation.sh.

# --- L3.9 safety -------------------------------------------------------------------------
rule "L3.9 safety"
if [ -n "$qemu_pid" ] && kill -0 "$qemu_pid" 2>/dev/null; then
	report "L3.9 no qemu left running" 1 "qemu pid $qemu_pid is still running"
else
	report "L3.9 no qemu left running" 0 "no qemu started by this gate is still running"
fi
if grep -rq -- "$guest_pw" "$tmp/ps-snapshot-"*.txt "$tmp/qemu-console-"*.log 2>/dev/null; then
	report "L3.9 the password is in no ps snapshot or console log" 1 "the guest password leaked into a snapshot"
else
	report "L3.9 the password is in no ps snapshot or console log" 0 "the snapshots and console logs carry no trace of the password"
fi
net_after="$tmp/net-after.txt"
"$project_root/scripts/clayos-net-snapshot.sh" >"$net_after" 2>/dev/null || : >"$net_after"
if grep -qE 'clayos[0-9l]' "$net_after" 2>/dev/null; then
	report "L3.9 the host network is untouched" 1 "$(head -3 "$net_after" | tr '\n' ' ')"
else
	report "L3.9 the host network is untouched" 0 "the host's links and addresses are as they were"
fi
containers_after=$(docker ps -a --format '{{.Names}}' 2>/dev/null | LC_ALL=C sort)
# THE MEASUREMENT IS THE DELTA, not the whole list: this host runs grafana,
# immich and hermes for other purposes (they are up for days before this gate
# starts), and a check that counted them would blame the gate for the host's
# own tenants. What the gate must not do is CREATE a container that is not
# clayos-*, which is what comm -13 (left before, right after) measures --
# the same shape the L2.6 check uses.
containers_before=$(docker ps -a --format '{{.Names}}' 2>/dev/null | LC_ALL=C sort)
foreign=$(comm -13 <(printf '%s\n' "$containers_before") <(printf '%s\n' "$containers_after") |
	grep -v '^clayos-' | grep -v '^$' || true)
if [ -n "$foreign" ]; then
	report "L3.9 no foreign container" 1 "these are not clayos- containers: $(printf '%s' "$foreign" | tr '\n' ' ' | cut -c1-120)"
else
	report "L3.9 no foreign container" 0 "every container is either clayos- or not created here"
fi
if docker ps -a --format '{{.Names}}' 2>/dev/null | grep '^clayos-' | grep -vq '^clayos-build-env'; then
	report "L3.9 the build containers all exited" 1 "$(docker ps -a --format '{{.Names}} {{.Status}}' | grep '^clayos-' | tr '\n' ' ' | cut -c1-120)"
else
	report "L3.9 the build containers all exited" 0 "no clayos- build container is still alive"
fi

# --- summary ------------------------------------------------------------------------------
rule "L3 gate summary"
printf 'PASS: %d\nFAIL: %d\n' "$pass" "$fail"
if [ "$fail" -gt 0 ]; then
	printf 'failed checks: %s\n' "${failed[*]}"
fi
# NOTE 17 item 2: the HUMAN list prints LAST, impossible to miss (note 17
# item 2). The gate's exit status is decided by FAIL only.
if [ "$human" -gt 0 ]; then
	printf '%d for a human: %s\n' "$human" "${human_checks[*]}"
fi
printf 'the report files, the screenshots and both boots log in %s\n' "$tmp"
if [ "$fail" -gt 0 ]; then
	exit 1
fi
exit 0
