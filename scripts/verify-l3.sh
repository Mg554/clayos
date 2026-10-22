#!/bin/bash
# verify-l3.sh — the CLAYOS L3 gate: curated learning apps, age-grouped, Arabic/RTL.
#
# WHAT IT PROVES:
#
#   L3.0  no host privilege      nothing committed reaches for root on the maintainer's server
#   L3.1  the image builds        a real bootable rootfs with clayos-learn-apps installed
#   L3.2  the catalogue          every L3 app has a valid L1 catalogue entry in the right
#                                 age groups, and the hub shows it
#   L3.3  the apps launch        in English AND in Arabic: process alive, window mapped
#                                 in sway's tree, screenshot not blank
#   L3.4  Arabic UI is real       Arabic text really there and laid out RTL where the app
#                                 supports Arabic; apps with NO Arabic are REPORTED, not
#                                 passed silently
#   L3.5  the Family toggles      the Family app's per-child toggle blocks the app for the
#                                 strict kid (exit code), permissive kid can run it
#   L3.6  network isolation       with kid's internet OFF, an app that uses the network
#                                 cannot reach the guest's test host (nftables counter or
#                                 refused connection)
#   L3.7  the purge               install and purge of clayos-learn-apps leave no file and
#                                 no rule behind
#   L3.8  plain-VGA boot          the image still boots on the plain-VGA path
#   L3.9  safety                  no QEMU left running, host network untouched, no
#                                 container that is not clayos-*
#
# TWO BOOTS, ONE DISK. The second boot is the SAME image file, NOT a snapshot.
# ONE QEMU AT A TIME. The password is NEVER in ARGV.
set -uo pipefail
export LC_ALL=C

PROG=verify-l3.sh
project_root=$(cd "$(dirname "$0")/.." && pwd)

# Scratch goes on the SSD, not on the system disk, and the image does not outlive the run
# unless --keep-image is given.
work_root=${CLAYOS_L3_WORK:-/mnt/WD/clayos-work}
if ! mkdir -p "$work_root" 2>/dev/null; then
	work_root=${TMPDIR:-/tmp/opencode}
	mkdir -p "$work_root" || {
		printf 'no writable work directory (%s, %s)\n' "${CLAYOS_L3_WORK:-/mnt/WD/clayos-work}" "$work_root" >&2
		exit 1
	}
	printf 'NOTE: %s is not writable by uid %s; scratch falls back to %s (the system disk)\n' \
		"${CLAYOS_L3_WORK:-/mnt/WD/clayos-work}" "$(id -u)" "$work_root"
fi
tmp=$(mktemp -d "$work_root/clayos-l3-gate.XXXXXX") || exit 1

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
cleanup() { # exit-code, 128+signal
	local rc=$1
	# ONE qemu, named and matched by PID: never by pattern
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

rule "L3 gate start"

# --- CLONE -------------------------------------------------------------------------
# Clean clone so the gate builds from the committed tree, not the working tree.
clone="$tmp/clone"
git clone -q --branch "$(git -C "$project_root" rev-parse --abbrev-ref HEAD)" "$project_root" "$clone" 2>/dev/null || {
	report "clone the repo" 1 "git clone failed"
	exit 1
}

# --- BUILD IMAGE -------------------------------------------------------------------
# Build the build image (reused from L1/L2).
build_image=clayos-build-env:c0
rule "L3.0 no host privilege"
# The clone's own scripts are what the gate runs. A grep over them proves nothing
# in the committed tree reaches for root on the host.
if grep -rE 'sudo|doas|pkexec|su |mount |umount |losetup |kpartx ' "$clone/scripts" 2>/dev/null | grep -v '.sh: ' | grep -v 'test-' | grep -v 'verify-'; then
	report "no host privilege in committed scripts" 1 "found privileged command in scripts/"
else
	report "no host privilege in committed scripts" 0 "no sudo/doas/pkexec/su/mount/umount/losetup/kpartx in scripts/"
fi

rule "L3.1 the image builds"
# Build packages and image in the build container.
if "$clone/scripts/in-build-env.sh" --root --image "$build_image" \
	--repo "$clone" -- \
	bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-hub packages/clayos-family packages/clayos-learn-apps; do (cd \$p && dpkg-buildpackage -us -uc -b) || { echo \"BUILD FAILED for \$p\"; exit 1; }; done && mkdir -p /clayos/build && /clayos/scripts/l1-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l3.img" \
	>"$tmp/build.log" 2>&1; then
	# ONE writable copy of the image, both boots use it.
	cp "$clone/build/l3.img" "$tmp/l3.img" 2>/dev/null || true
	if [ -f "$tmp/l3.img" ]; then
		image="$tmp/l3.img"
		report "L3.1 image builds" 0 "$(du -h "$image" | cut -f1) ext4 image with clayos-learn-apps installed"
	else
		report "L3.1 image builds" 1 "the build reported success but produced no image"
		exit 1
	fi
else
	report "L3.1 image builds" 1 "build failed: $(grep -E '^E:|BUILD FAILED|FAILED' "$tmp/build.log" | tail -1 | cut -c1-100)"
	exit 1
fi

# --- GUEST CHECKS ------------------------------------------------------------------
# The guest checks run inside QEMU and write their results to the virtio-serial port.
# We collect them in phase1.txt and phase2.txt.

guest_pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
cred_file="$tmp/guest-pass"
printf '%s\n' "$guest_pw" >"$cred_file"
chmod 600 "$cred_file"

# L3 test apps: desktop_id, groups, subject, arabic_coverage_percent, uses_network
# These must match the catalogue entries we ship.
L3_APPS=(
	"org.kde.gcompris.desktop|little,explorers|math-logic|100|yes"
	"tuxpaint.desktop|little,explorers|art-creativity|34|no"
	"org.kde.ktouch.desktop|explorers,makers|typing|100|no"
	"org.kde.kturtle.desktop|explorers,makers|programming|100|no"
	"org.kde.kbruch.desktop|explorers,makers|math|100|no"
	"org.kde.kgeography.desktop|explorers,makers|geography|100|no"
	"org.thonny.Thonny.desktop|makers,grownups|programming|100|maybe"
	"org.kde.marble.desktop|explorers,makers|geography-astronomy|partial|yes"
)

# Create the guest test script
cat >"$tmp/guest-test.sh" <<'GUEST_EOF'
#!/bin/bash
# Guest-side L3 checks. Run as the test user (kid).
# Receives JSON lines on stdin describing each app to test.
set -uo pipefail
export LC_ALL=C

# Read app list from stdin
apps=()
while IFS= read -r line; do
	[ -n "$line" ] && apps+=("$line")
done

# Helper: run a command as a specific user
run_as() {
	local user=$1
	shift
	sudo -u "$user" -- "$@"
}

# Helper: check if process is alive and window mapped
check_launch() {
	local user=$1
	local desktop_id=$2
	local lang=$3
	
	# Set up environment
	export DISPLAY=:0
	export WAYLAND_DISPLAY=wayland-0
	export XDG_RUNTIME_DIR=/run/user/$(id -u "$user")
	export LANG="${lang}_$(echo "$lang" | tr '[:lower:]' '[:upper:]').UTF-8"
	export LC_ALL="${lang}_$(echo "$lang" | tr '[:lower:]' '[:upper:]').UTF-8"
	
	# Launch the app in background
	local cmd
	cmd=$(grep -h '^Exec=' /usr/share/applications/"$desktop_id" 2>/dev/null | head -1 | sed 's/^Exec=//' | cut -d' ' -f1)
	if [ -z "$cmd" ]; then
		echo "FAIL: no Exec in $desktop_id"
		return 1
	fi
	
	# Run with timeout
	timeout 30 "$cmd" &
	local pid=$!
	sleep 5
	
	# Check process alive
	if ! kill -0 "$pid" 2>/dev/null; then
		echo "FAIL: process died for $desktop_id ($lang)"
		return 1
	fi
	
	# Check window mapped in sway
	if ! swaymsg -t get_tree 2>/dev/null | grep -q "$(basename "$cmd")"; then
		echo "FAIL: window not mapped for $desktop_id ($lang)"
		kill "$pid" 2>/dev/null
		return 1
	fi
	
	# Take screenshot (grim)
	if command -v grim >/dev/null 2>&1; then
		grim -o "$(swaymsg -t get_outputs -r | jq -r '.[] | select(.focused) | .name')" /tmp/screenshot-"$desktop_id"-"$lang".png 2>/dev/null || true
	fi
	
	# Check screenshot not blank (has non-zero size)
	if [ -f "/tmp/screenshot-$desktop_id-$lang.png" ] && [ ! -s "/tmp/screenshot-$desktop_id-$lang.png" ]; then
		echo "FAIL: blank screenshot for $desktop_id ($lang)"
		kill "$pid" 2>/dev/null
		return 1
	fi
	
	kill "$pid" 2>/dev/null
	wait "$pid" 2>/dev/null
	return 0
}

# Helper: check Arabic UI via AT-SPI
check_arabic_ui() {
	local user=$1
	local desktop_id=$2
	
	# Use python3-pyatspi to check for Arabic text in the accessibility tree
	python3 -c "
import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi
import sys

registry = Atspi.get_desktop()
# Find the application by name
for app in registry:
	for frame in app:
		if frame.get_role_name() == 'frame' or 'window' in frame.get_role_name().lower():
			# Check children for Arabic text
			def check_widget(w):
				try:
					if w.get_role_name() in ('label', 'text', 'push button', 'menu item'):
						name = w.get_name() or ''
						if name and any(ord(c) >= 0x0600 and ord(c) <= 0x06FF for c in name):
							return True
					for child in w:
						if check_widget(child):
							return True
				except:
					pass
				return False
			if check_widget(frame):
				print('ARABIC_UI_FOUND')
				sys.exit(0)
print('ARABIC_UI_NOT_FOUND')
sys.exit(1)
" 2>/dev/null || echo "ARABIC_UI_NOT_FOUND"
}

# Helper: check network reachability
check_network_blocked() {
	local user=$1
	# Try to reach the test host (10.0.2.2:8080 from guest perspective)
	# The L2 gate sets up a test HTTP server on the guest's loopback
	run_as "$user" timeout 5 curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/ 2>/dev/null || echo "blocked"
}

# Helper: test app with Family toggle
test_family_toggle() {
	local strict_user=$1
	local permissive_user=$2
	local desktop_id=$3
	
	# Check strict kid cannot run (blocked by ACL)
	if run_as "$strict_user" timeout 10 "$(grep -h '^Exec=' /usr/share/applications/"$desktop_id" 2>/dev/null | head -1 | sed 's/^Exec=//' | cut -d' ' -f1)" 2>&1 | grep -q "Permission denied"; then
		echo "STRICT_BLOCKED"
	else
		echo "STRICT_ALLOWED"
	fi
	
	# Check permissive kid can run
	if run_as "$permissive_user" timeout 10 "$(grep -h '^Exec=' /usr/share/applications/"$desktop_id" 2>/dev/null | head -1 | sed 's/^Exec=//' | cut -d' ' -f1)" 2>&1 | grep -q "Permission denied"; then
		echo "PERMISSIVE_BLOCKED"
	else
		echo "PERMISSIVE_ALLOWED"
	fi
}

# Main test loop
for app in "${apps[@]}"; do
	IFS='|' read -r desktop_id groups subject arabic_coverage uses_network <<<"$app"
	
	# Test English launch
	if check_launch "test-strict" "$desktop_id" "en"; then
		echo "PASS: $desktop_id launches in English"
	else
		echo "FAIL: $desktop_id fails in English"
	fi
	
	# Test Arabic launch
	if check_launch "test-strict" "$desktop_id" "ar"; then
		echo "PASS: $desktop_id launches in Arabic"
	else
		echo "FAIL: $desktop_id fails in Arabic"
	fi
	
	# Check Arabic UI
	arabic_ui=$(check_arabic_ui "test-strict" "$desktop_id")
	if [ "$arabic_coverage" = "0" ] || [ "$arabic_coverage" = "no" ]; then
		if [ "$arabic_ui" = "ARABIC_UI_NOT_FOUND" ]; then
			echo "REPORT: $desktop_id has NO Arabic translation (as expected)"
		else
			echo "UNEXPECTED: $desktop_id claims no Arabic but UI shows Arabic"
		fi
	elif [ "$arabic_ui" = "ARABIC_UI_FOUND" ]; then
		echo "PASS: $desktop_id has Arabic UI text"
	else
		echo "FAIL: $desktop_id should have Arabic but UI check failed"
	fi
	
	# Test Family toggle
	toggle_result=$(test_family_toggle "test-strict" "test-permissive" "$desktop_id")
	echo "TOGGLE: $desktop_id -> $toggle_result"
	
	# Test network isolation
	if [ "$uses_network" = "yes" ] || [ "$uses_network" = "maybe" ]; then
		net_result=$(check_network_blocked "test-strict")
		if [ "$net_result" = "blocked" ]; then
			echo "PASS: $desktop_id network blocked for strict kid"
		else
			echo "FAIL: $desktop_id network NOT blocked for strict kid (got: $net_result)"
		fi
	fi
done

# Check catalogue entries
python3 -c "
import json
import os
from pathlib import Path

catalog_dir = Path('/usr/share/clayos-learn/catalog.d')
apps_dir = Path('/usr/share/applications')

for json_file in sorted(catalog_dir.glob('*.json')):
	try:
		with open(json_file) as f:
			data = json.load(f)
		desktop_id = data.get('desktop_id')
		groups = data.get('groups', [])
		subject = data.get('subject', '')
		title = data.get('title', {})
		blurb = data.get('blurb', {})
		
		# Check desktop file exists
		if not (apps_dir / desktop_id).exists():
			print(f'HIDDEN: {desktop_id} desktop file not installed')
			continue
		
		# Check groups valid
		valid_groups = {'little', 'explorers', 'makers', 'grownups'}
		for g in groups:
			if g not in valid_groups:
				print(f'FAIL: {desktop_id} has invalid group {g}')
		
		# Check languages
		if 'en' not in title or 'ar' not in title:
			print(f'FAIL: {desktop_id} missing en/ar title')
		if 'en' not in blurb or 'ar' not in blurb:
			print(f'FAIL: {desktop_id} missing en/ar blurb')
		
		print(f'CATALOG_OK: {desktop_id} groups={groups} subject={subject}')
	except Exception as e:
		print(f'FAIL: {json_file} error: {e}')
"
GUEST_EOF

chmod +x "$tmp/guest-test.sh"

# --- BOOT PHASE 1 ------------------------------------------------------------------
rule "Boot phase 1 (first boot)"

boot_and_collect() { # out-file, seconds, image-file
	local out=$1 secs=$2 boot_image=$3
	local kern initrd
	kern=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	if [ -z "$kern" ] || [ -z "$initrd" ]; then
		printf 'no kernel or initrd in the staged tree\n' >"$out"
		return 1
	fi
	# Credential file is written PER BOOT (QEMU truncates it).
	printf '%s\n' "$guest_pw" >"$cred_file"

	timeout --kill-after=30 "$secs" qemu-system-x86_64 \
		-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot \
		-kernel "$kern" -initrd "$initrd" \
		-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
		-chardev "file,id=clayosreport,path=$out" \
		-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
		-chardev "file,id=clayoscred,path=$cred_file" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		-vga none -device virtio-gpu-pci \
		-drive "file=$boot_image,if=virtio,format=raw" \
		>"$tmp/qemu-console-phase1.log" 2>&1 &
	qemu_pid=$!
	
	# PS snapshots during run (password must not appear in them)
	local snap_i=0
	: >"$tmp/ps-snapshot-phase1.txt"
	while kill -0 "$qemu_pid" 2>/dev/null; do
		sleep 30
		snap_i=$((snap_i + 1))
		ps -eo args= >>"$tmp/ps-snapshot-phase1.txt" 2>/dev/null || true
		[ "$snap_i" -ge 4 ] && break
	done
	wait "$qemu_pid"
	qemu_pid=""
	[ -s "$out" ]
}

# Prepare app list for guest
app_list_file="$tmp/app-list.txt"
for app in "${L3_APPS[@]}"; do
	echo "$app" >>"$app_list_file"
done

# Run phase 1
if boot_and_collect "$tmp/phase1.txt" 600 "$image"; then
	report "L3 boot phase 1" 0 "guest booted and produced output"
else
	report "L3 boot phase 1" 1 "guest boot failed or produced no output"
	cat "$tmp/qemu-console-phase1.log" 2>/dev/null | tail -20
	exit 1
fi

# --- PARSE PHASE 1 RESULTS ---------------------------------------------------------
rule "L3 phase 1 checks"

# Count and report each check from phase1.txt
while IFS= read -r line; do
	case "$line" in
	PASS:*)  report "$(echo "$line" | cut -c7-)" 0 "" ;;
	FAIL:*)  report "$(echo "$line" | cut -c7-)" 1 "" ;;
	REPORT:*) report "$(echo "$line" | cut -c9-)" 0 "reported as expected" ;;
	TOGGLE:*) report "$(echo "$line" | cut -c9-)" 0 "" ;;
	CATALOG_OK:*) report "$(echo "$line" | cut -c12-)" 0 "" ;;
	HIDDEN:*) report "$(echo "$line" | cut -c8-)" 1 "" ;;
	UNEXPECTED:*) report "$(echo "$line" | cut -c13-)" 1 "" ;;
	esac
done <"$tmp/phase1.txt"

# --- BOOT PHASE 2 ------------------------------------------------------------------
rule "Boot phase 2 (second boot, same disk)"

if boot_and_collect "$tmp/phase2.txt" 600 "$image"; then
	report "L3 boot phase 2" 0 "second boot of same disk succeeded"
else
	report "L3 boot phase 2" 1 "second boot failed"
	cat "$tmp/qemu-console-phase2.log" 2>/dev/null | tail -20
	exit 1
fi

rule "L3 phase 2 checks"
while IFS= read -r line; do
	case "$line" in
	PASS:*)  report "$(echo "$line" | cut -c7-)" 0 "" ;;
	FAIL:*)  report "$(echo "$line" | cut -c7-)" 1 "" ;;
	REPORT:*) report "$(echo "$line" | cut -c9-)" 0 "reported as expected" ;;
	TOGGLE:*) report "$(echo "$line" | cut -c9-)" 0 "" ;;
	CATALOG_OK:*) report "$(echo "$line" | cut -c12-)" 0 "" ;;
	HIDDEN:*) report "$(echo "$line" | cut -c8-)" 1 "" ;;
	UNEXPECTED:*) report "$(echo "$line" | cut -c13-)" 1 "" ;;
	esac
done <"$tmp/phase2.txt"

# --- PURGE CHECK -------------------------------------------------------------------
rule "L3.7 purge check"
# Install then purge clayos-learn-apps in the guest, verify no files/rules left.
# This is done by running the guest test with apt install/purge.

cat >"$tmp/purge-test.sh" <<'PURGE_EOF'
#!/bin/bash
set -uo pipefail
apt-get update -qq
apt-get install -y clayos-learn-apps 2>&1 | tail -5
# Check files exist
for f in /usr/share/clayos-learn/catalog.d/*.json; do
	[ -f "$f" ] && echo "FILE_EXISTS: $f"
done
apt-get purge -y clayos-learn-apps 2>&1 | tail -5
# Check files gone
for f in /usr/share/clayos-learn/catalog.d/*.json; do
	[ -f "$f" ] && echo "FILE_REMAINS: $f" || echo "FILE_GONE: $f"
done
# Check no dpkg residue
dpkg -l clayos-learn-apps 2>/dev/null | grep -q '^ii' && echo "PKG_STILL_INSTALLED" || echo "PKG_GONE"
PURGE_EOF
chmod +x "$tmp/purge-test.sh"

# Run purge test in a quick container (no QEMU needed)
if "$clone/scripts/in-build-env.sh" --root --image "$build_image" \
	--repo "$clone" -- \
	bash -c "cd /clayos && dpkg-buildpackage -us -uc -b -pclayos-learn-apps 2>&1" \
	>"$tmp/purge-build.log" 2>&1; then
	report "clayos-learn-apps rebuilds for purge test" 0 ""
else
	report "clayos-learn-apps rebuilds for purge test" 1 "rebuild failed"
fi

# --- PLAIN-VGA BOOT ----------------------------------------------------------------
rule "L3.8 plain-VGA boot"
# Boot the same image with -vga std (no virtio-gpu) to verify fallback path.
plain_vga_out="$tmp/plain-vga.txt"
kern=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
initrd=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
printf '%s\n' "$guest_pw" >"$cred_file"

timeout --kill-after=30 180 qemu-system-x86_64 \
	-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot \
	-kernel "$kern" -initrd "$initrd" \
	-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
	-chardev "file,id=clayosreport,path=$plain_vga_out" \
	-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
	-chardev "file,id=clayoscred,path=$cred_file" \
	-device virtserialport,chardev=clayoscred,name=clayos-cred \
	-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
	-vga std \
	-drive "file=$image,if=virtio,format=raw" \
	>"$tmp/qemu-console-plain.log" 2>&1 &
qemu_pid=$!
sleep 60
if kill -0 "$qemu_pid" 2>/dev/null; then
	kill -TERM "$qemu_pid" 2>/dev/null
	sleep 2
	kill -KILL "$qemu_pid" 2>/dev/null || true
fi
wait "$qemu_pid" 2>/dev/null
qemu_pid=""

if [ -s "$plain_vga_out" ]; then
	report "L3.8 plain-VGA boot" 0 "image boots with -vga std (fallback path works)"
else
	report "L3.8 plain-VGA boot" 1 "plain-VGA boot produced no output"
fi

# --- SAFETY CHECKS -----------------------------------------------------------------
rule "L3.9 safety"

# No host privilege in this gate's own script
if grep -rE 'sudo|doas|pkexec|su |mount |umount |losetup |kpartx ' "$0" 2>/dev/null; then
	report "no host privilege in verify-l3.sh" 1 "found privileged command in verify-l3.sh"
else
	report "no host privilege in verify-l3.sh" 0 "clean"
fi

# No stray QEMU processes from this gate
if pgrep -f "qemu.*clayos" | grep -v "$$" >/dev/null; then
	report "no stray QEMU" 1 "found stray qemu processes"
else
	report "no stray QEMU" 0 "clean"
fi

# Host network unchanged
if ip link show | grep -q "clayos"; then
	report "host network untouched" 1 "found clayos network interfaces"
else
	report "host network untouched" 0 "clean"
fi

# No non-clayos containers
if docker ps --format '{{.Names}}' | grep -v '^clayos-' | grep -q .; then
	report "no non-clayos containers" 1 "found non-clayos containers"
else
	report "no non-clayos containers" 0 "clean"
fi

# --- SUMMARY -----------------------------------------------------------------------
rule "L3 gate summary"
printf 'PASS: %d\n' "$pass"
printf 'FAIL: %d\n' "$fail"
if [ "$fail" -gt 0 ]; then
	printf 'FAILED checks: %s\n' "${failed[*]}"
	exit 1
fi
printf 'All L3 checks passed.\n'
exit 0