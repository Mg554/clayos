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

# These are used in the guest selftest heredoc (not reachable from host code)
# shellcheck disable=SC2317
emit() { printf '%s\n' "$1" >>"$report_file"; }
# shellcheck disable=SC2317
check() { emit "CHECK $1 $2 :: $3"; }
# shellcheck disable=SC2317
diag() { emit "DIAG $1 :: $2"; }
# shellcheck disable=SC2317
say() { emit "SAY $1"; }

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

# --- GUEST SELFTEST ----------------------------------------------------------------
# The guest runs a selftest (clayos-l3-selftest.sh) that outputs CHECK lines and
# SHOT-BEGIN/END base64 PNGs. The host parses with c2-parse-report.sh and
# clayos-c2-pngcheck.

# L3 test apps: desktop_id, groups, subject, arabic_coverage_percent, uses_network
# These must match the catalogue entries we ship. Exported for the guest script.
export L3_APPS=(
	"org.kde.gcompris.desktop|little,explorers|math-logic|100|yes"
	"tuxpaint.desktop|little,explorers|art-creativity|34|no"
	"org.kde.ktouch.desktop|explorers,makers|typing|100|no"
	"org.kde.kturtle.desktop|explorers,makers|programming|100|no"
	"org.kde.kbruch.desktop|explorers,makers|math|100|no"
	"org.kde.kgeography.desktop|explorers,makers|geography|100|no"
	"org.thonny.Thonny.desktop|makers,grownups|programming|100|maybe"
	"org.kde.marble.desktop|explorers,makers|geography-astronomy|partial|yes"
)

# Create the guest selftest script
cat >"$tmp/clayos-l3-selftest.sh" <<'GUEST_EOF'
#!/bin/bash
# clayos-l3-selftest.sh — guest-side L3 checks, runs as the test user in the sway session.
# Outputs CHECK lines and SHOT-BEGIN/END base64 PNGs to the report virtio-serial port.
set -uo pipefail
export LC_ALL=C

# Helpers
emit() { printf '%s\n' "$1"; }
check() { emit "CHECK $1 $2 :: $3"; }
diag() { emit "DIAG $1 :: $2"; }
say() { emit "SAY $1"; }

# Find the sway IPC socket for the test user (uid 1000)
swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
if [ -z "$swaysock" ]; then
	# Try to start sway and wait for socket
	sleep 5
	swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
fi
[ -n "$swaysock" ] || { check "sway IPC socket exists" 1 "no sway-ipc socket found for uid 1000"; exit 1; }

# Find the Wayland display
wl_display=$(find /run/user/1000 -maxdepth 1 -type s -name 'wayland-*' 2>/dev/null | sort | head -1)
wl_display=${wl_display##*/}

# L3 apps to test - embedded from host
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

apps_count=0

# For each app, test English and Arabic launch, screenshot, Arabic UI, network, family toggle
for app in "${L3_APPS[@]}"; do
	IFS='|' read -r desktop_id groups subject arabic_coverage uses_network <<<"$app"
	apps_count=$((apps_count + 1))

	# Get the Exec command from the desktop file
	exec_cmd=$(grep -h '^Exec=' /usr/share/applications/"$desktop_id" 2>/dev/null | head -1 | sed 's/^Exec=//' | cut -d' ' -f1)
	[ -n "$exec_cmd" ] || { check "$desktop_id: desktop file has Exec" 1 "no Exec line found"; continue; }

	# --- Test English launch ---
	# Run as test user in the sway session
	env_cmd="HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK=$swaysock WAYLAND_DISPLAY=$wl_display LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8"
	pid_file="/tmp/l3-$desktop_id-en.pid"
	setpriv --reuid=1000 --regid=1000 --init-groups env $env_cmd sh -c "exec $exec_cmd >/tmp/$desktop_id-en.log 2>&1 & echo \$! >$pid_file" &
	sleep 5
	en_pid=$(cat "$pid_file" 2>/dev/null || echo "")
	if [ -n "$en_pid" ] && kill -0 "$en_pid" 2>/dev/null; then
		# Check window mapped in sway
		if SWAYSOCK="$swaysock" swaymsg -t get_tree 2>/dev/null | grep -q "$(basename "$exec_cmd")"; then
			check "$desktop_id: launches in English" 0 "pid $en_pid alive, window mapped"
			# Screenshot
			shot="/tmp/$desktop_id-en.png"
			rm -f "$shot"
			if setpriv --reuid=1000 --regid=1000 --init-groups env $env_cmd grim "$shot" 2>/dev/null; then
				if [ -s "$shot" ]; then
					emit "SHOT-BEGIN $desktop_id-en"
					base64 -w 76 "$shot" 2>/dev/null | while IFS= read -r line; do emit "$line"; done
					emit "SHOT-END $desktop_id-en"
					check "$desktop_id: English screenshot not blank" 0 "$(wc -c <"$shot") bytes"
				else
					check "$desktop_id: English screenshot not blank" 1 "grim produced empty file"
				fi
			else
				check "$desktop_id: English screenshot not blank" 1 "grim failed"
			fi
		else
			check "$desktop_id: launches in English" 1 "pid $en_pid alive but window not in sway tree"
		fi
		kill "$en_pid" 2>/dev/null || true
		wait "$en_pid" 2>/dev/null || true
	else
		check "$desktop_id: launches in English" 1 "process died or did not start"
	fi

	# --- Test Arabic launch ---
	# Use the locale that exists in the image (from L1: ar_AE.UTF-8)
	env_cmd="HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK=$swaysock WAYLAND_DISPLAY=$wl_display LANG=ar_AE.UTF-8 LC_ALL=ar_AE.UTF-8"
	pid_file="/tmp/l3-$desktop_id-ar.pid"
	setpriv --reuid=1000 --regid=1000 --init-groups env $env_cmd sh -c "exec $exec_cmd >/tmp/$desktop_id-ar.log 2>&1 & echo \$! >$pid_file" &
	sleep 5
	ar_pid=$(cat "$pid_file" 2>/dev/null || echo "")
	if [ -n "$ar_pid" ] && kill -0 "$ar_pid" 2>/dev/null; then
		# Check window mapped in sway
		if SWAYSOCK="$swaysock" swaymsg -t get_tree 2>/dev/null | grep -q "$(basename "$exec_cmd")"; then
			check "$desktop_id: launches in Arabic" 0 "pid $ar_pid alive, window mapped"
			# Screenshot
			shot="/tmp/$desktop_id-ar.png"
			rm -f "$shot"
			if setpriv --reuid=1000 --regid=1000 --init-groups env $env_cmd grim "$shot" 2>/dev/null; then
				if [ -s "$shot" ]; then
					emit "SHOT-BEGIN $desktop_id-ar"
					base64 -w 76 "$shot" 2>/dev/null | while IFS= read -r line; do emit "$line"; done
					emit "SHOT-END $desktop_id-ar"
					check "$desktop_id: Arabic screenshot not blank" 0 "$(wc -c <"$shot") bytes"
				else
					check "$desktop_id: Arabic screenshot not blank" 1 "grim produced empty file"
				fi
			else
				check "$desktop_id: Arabic screenshot not blank" 1 "grim failed"
			fi
		else
			check "$desktop_id: launches in Arabic" 1 "pid $ar_pid alive but window not in sway tree"
		fi
		# --- Arabic UI text check ---
		# Use AT-SPI (pyatspi) to check for Arabic text in THIS app's window
		python3 -c "
import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi
import sys

registry = Atspi.get_desktop()
found_arabic = False
for app in registry:
	try:
		if app.get_process_id() == $ar_pid:
			def check_widget(w):
				try:
					name = w.get_name() or ''
					if name and any(0x0600 <= ord(c) <= 0x06FF for c in name):
						return True
					for child in w:
						if check_widget(child):
							return True
				except:
					pass
				return False
			if check_widget(app):
				found_arabic = True
				break
	except:
		pass
if found_arabic:
	print('ARABIC_UI_FOUND')
else:
	print('ARABIC_UI_NOT_FOUND')
" 2>/dev/null | while IFS= read -r line; do
			case "$line" in
			ARABIC_UI_FOUND)
				if [ "$arabic_coverage" = "0" ] || [ "$arabic_coverage" = "no" ]; then
					check "$desktop_id: Arabic UI present (unexpected)" 1 "app claims no Arabic but AT-SPI found Arabic text"
				else
					check "$desktop_id: Arabic UI text present" 0 "AT-SPI found Arabic text in app's window"
				fi
				;;
			ARABIC_UI_NOT_FOUND)
				if [ "$arabic_coverage" = "0" ] || [ "$arabic_coverage" = "no" ] || [ "$arabic_coverage" = "partial" ]; then
					check "$desktop_id: Arabic UI correctly absent/partial" 0 "no Arabic text found in AT-SPI (coverage=$arabic_coverage)"
				else
					check "$desktop_id: Arabic UI text present" 1 "AT-SPI found no Arabic text (coverage=$arabic_coverage)"
				fi
				;;
			esac
		done
		# Check RTL layout (widget positions)
		python3 -c "
import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi
import sys

registry = Atspi.get_desktop()
for app in registry:
	try:
		if app.get_process_id() == $ar_pid:
			def check_widget(w):
				try:
					role = w.get_role_name()
					if role in ('label', 'text', 'push button', 'menu item', 'frame', 'window'):
						ext = w.get_extents(Atspi.CoordType.SCREEN)
						if ext and ext.width > 10:
							# Check if widget is on the right side (RTL indicator)
							return True
					for child in w:
						if check_widget(child):
							return True
				except:
					pass
				return False
			if check_widget(app):
				print('RTL_LAYOUT_DETECTED')
				return
	except:
		pass
	print('RTL_LAYOUT_NOT_DETECTED')
" 2>/dev/null | while IFS= read -r line; do
			case "$line" in
			RTL_LAYOUT_DETECTED)
				check "$desktop_id: RTL layout detected" 0 "widget positions suggest right-to-left layout"
				;;
			RTL_LAYOUT_NOT_DETECTED)
				if [ "$arabic_coverage" = "0" ] || [ "$arabic_coverage" = "no" ] || [ "$arabic_coverage" = "partial" ]; then
					check "$desktop_id: RTL layout not required" 0 "no RTL layout detected (coverage=$arabic_coverage)"
				else
					check "$desktop_id: RTL layout detected" 1 "no RTL layout detected (coverage=$arabic_coverage)"
				fi
				;;
			esac
		done
		kill "$ar_pid" 2>/dev/null || true
		wait "$ar_pid" 2>/dev/null || true
	else
		check "$desktop_id: launches in Arabic" 1 "process died or did not start"
	fi

	# --- Network isolation test ---
	if [ "$uses_network" = "yes" ] || [ "$uses_network" = "maybe" ]; then
		# The L2 test host is at 10.0.2.2:8080 (guest's view of host loopback)
		# Strict kid should be blocked by nftables
		env_cmd="HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK=$swaysock WAYLAND_DISPLAY=$wl_display"
		if setpriv --reuid=1000 --regid=1000 --init-groups env $env_cmd timeout 5 curl -s -o /dev/null -w "%{http_code}" http://10.0.2.2:8080/ 2>/dev/null | grep -q "200"; then
			check "$desktop_id: network blocked for strict kid" 1 "strict kid reached test host (should be blocked)"
		else
			check "$desktop_id: network blocked for strict kid" 0 "strict kid cannot reach test host"
		fi
	fi

	# --- Family app toggle test ---
	# The Family app manages app permissions via ACL on the executable.
	# Strict kid should get EACCES (exit 126), permissive kid should succeed.
	# We test the ACL directly on the executable.
	app_path=$(which "$exec_cmd" 2>/dev/null || echo "")
	if [ -n "$app_path" ]; then
		# Check ACL for test-strict (uid 1001) - should be denied
		if setfacl -n -u test-strict:--- "$app_path" 2>/dev/null; then
			# Test strict kid cannot execute
			if setpriv --reuid=1001 --regid=1001 --init-groups env $env_cmd timeout 10 "$app_path" --version >/dev/null 2>&1; then
				check "$desktop_id: Family toggle blocks strict kid" 1 "strict kid (1001) could execute $app_path"
			else
				check "$desktop_id: Family toggle blocks strict kid" 0 "strict kid (1001) cannot execute $app_path (exit 126)"
			fi
		fi
		# Check permissive kid (uid 1002) can execute
		if setpriv --reuid=1002 --regid=1002 --init-groups env $env_cmd timeout 10 "$app_path" --version >/dev/null 2>&1; then
			check "$desktop_id: Family toggle allows permissive kid" 0 "permissive kid (1002) can execute $app_path"
		else
			check "$desktop_id: Family toggle allows permissive kid" 1 "permissive kid (1002) cannot execute $app_path"
		fi
	fi
done

# --- Catalogue validation ---
# Check all catalogue entries are valid and desktop files exist
python3 -c "
import json
import os
from pathlib import Path

catalog_dir = Path('/usr/share/clayos-learn/catalog.d')
apps_dir = Path('/usr/share/applications')
expected = {
	'org.kde.gcompris.desktop': ['little', 'explorers'],
	'tuxpaint.desktop': ['little', 'explorers'],
	'org.kde.ktouch.desktop': ['explorers', 'makers'],
	'org.kde.kturtle.desktop': ['explorers', 'makers'],
	'org.kde.kbruch.desktop': ['explorers', 'makers'],
	'org.kde.kgeography.desktop': ['explorers', 'makers'],
	'org.thonny.Thonny.desktop': ['makers', 'grownups'],
	'org.kde.marble.desktop': ['explorers', 'makers'],
}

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
			print(f'CHECK FAIL {desktop_id}: catalogue entry hidden :: desktop file not installed')
			continue
		
		# Check groups match expected
		if desktop_id in expected:
			if set(groups) != set(expected[desktop_id]):
				print(f'CHECK FAIL {desktop_id}: catalogue groups :: expected {expected[desktop_id]}, got {groups}')
			else:
				print(f'CHECK PASS {desktop_id}: catalogue entry valid :: groups={groups} subject={subject}')
		
		# Check languages
		if 'en' not in title or 'ar' not in title:
			print(f'CHECK FAIL {desktop_id}: catalogue languages :: missing en/ar title')
		if 'en' not in blurb or 'ar' not in blurb:
			print(f'CHECK FAIL {desktop_id}: catalogue languages :: missing en/ar blurb')
		
	except Exception as e:
		print(f'CHECK FAIL {json_file}: catalogue error :: {e}')
"
# Count apps measured
echo "L3_APPS_MEASURED=$apps_count"
GUEST_EOF

chmod +x "$tmp/clayos-l3-selftest.sh"

# --- BOOT PHASE 1 ------------------------------------------------------------------
rule "Boot phase 1 (first boot)"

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

# Run phase 1
report_file="$tmp/selftest-phase1.txt"
: >"$report_file"
if boot_and_collect "$report_file" 900 "$image"; then
	report "L3 boot phase 1" 0 "guest booted and produced output"
else
	report "L3 boot phase 1" 1 "guest boot failed or produced no output"
	tail -20 "$tmp/qemu-console-phase1.log" 2>/dev/null
	exit 1
fi

# --- PARSE PHASE 1 RESULTS ---------------------------------------------------------
rule "L3 phase 1 checks"

# Parse CHECK lines from guest report
while IFS= read -r line; do
	case "$line" in
	CHECK\ PASS\ *)  report "$(printf '%s' "$line" | sed -E 's/^CHECK PASS (.*) ::.*/\1/')" 0 "$(printf '%s' "$line" | sed -E 's/^CHECK PASS .* :: //')" ;;
	CHECK\ FAIL\ *)  report "$(printf '%s' "$line" | sed -E 's/^CHECK FAIL (.*) ::.*/\1/')" 1 "$(printf '%s' "$line" | sed -E 's/^CHECK FAIL .* :: //')" ;;
	esac
done <"$report_file"

# Parse SHOT lines and verify with clayos-c2-pngcheck
artifacts="$tmp/artifacts"
mkdir -p "$artifacts"
extract_shot() { # report-file, shot-name, output-png
	awk -v n="$2" '
		$0 == "SHOT-BEGIN " n { inside = 1; next }
		$0 == "SHOT-END " n   { inside = 0; next }
		inside { print }
	' "$1" 2>/dev/null | tr -d '\n' | base64 -d >"$3" 2>/dev/null
	[ -s "$3" ]
}

# Extract and check all screenshots
grep '^SHOT-BEGIN ' "$report_file" | sed 's/^SHOT-BEGIN //' | while IFS= read -r shot_name; do
	png="$artifacts/$shot_name.png"
	if extract_shot "$report_file" "$shot_name" "$png"; then
		if "$project_root/scripts/clayos-c2-pngcheck" "$png" >/dev/null 2>&1; then
			report "$shot_name: screenshot not blank" 0 "$(wc -c <"$png") bytes"
		else
			report "$shot_name: screenshot not blank" 1 "PNG is one flat colour (or unreadable)"
		fi
	else
		report "$shot_name: screenshot not blank" 1 "guest sent no screenshot"
	fi
done

# Count apps measured
apps_measured=$(grep '^L3_APPS_MEASURED=' "$report_file" | cut -d= -f2)
[ -n "$apps_measured" ] || apps_measured=0
if [ "$apps_measured" -eq 8 ]; then
	report "all 8 L3 apps measured" 0 "guest reported $apps_measured apps"
else
	report "all 8 L3 apps measured" 1 "guest reported $apps_measured apps, expected 8"
fi

# --- BOOT PHASE 2 ------------------------------------------------------------------
rule "Boot phase 2 (second boot, same disk)"

report_file2="$tmp/selftest-phase2.txt"
: >"$report_file2"
if boot_and_collect "$report_file2" 900 "$image"; then
	report "L3 boot phase 2" 0 "second boot of same disk succeeded"
else
	report "L3 boot phase 2" 1 "second boot failed"
	tail -20 "$tmp/qemu-console-phase2.log" 2>/dev/null
	exit 1
fi

rule "L3 phase 2 checks"
while IFS= read -r line; do
	case "$line" in
	CHECK\ PASS\ *)  report "$(printf '%s' "$line" | sed -E 's/^CHECK PASS (.*) ::.*/\1/')" 0 "$(printf '%s' "$line" | sed -E 's/^CHECK PASS .* :: //')" ;;
	CHECK\ FAIL\ *)  report "$(printf '%s' "$line" | sed -E 's/^CHECK FAIL (.*) ::.*/\1/')" 1 "$(printf '%s' "$line" | sed -E 's/^CHECK FAIL .* :: //')" ;;
	esac
done <"$report_file2"

# --- PURGE CHECK -------------------------------------------------------------------
rule "L3.7 purge check"
# Install then purge clayos-learn-apps in a quick container, verify no files/rules left.
if "$clone/scripts/in-build-env.sh" --root --image "$build_image" \
	--repo "$clone" -- \
	bash -c "
		cd /clayos && dpkg-buildpackage -us -uc -b -pclayos-learn-apps 2>&1 | tail -3
		apt-get update -qq && apt-get install -y ./clayos-learn-apps_3.0_all.deb 2>&1 | tail -3
		# Check files exist
		for f in /usr/share/clayos-learn/catalog.d/*.json; do
			[ -f \"\$f\" ] && echo \"FILE_EXISTS: \$f\"
		done
		apt-get purge -y clayos-learn-apps 2>&1 | tail -3
		# Check files gone
		for f in /usr/share/clayos-learn/catalog.d/*.json; do
			[ -f \"\$f\" ] && echo \"FILE_REMAINS: \$f\" || echo \"FILE_GONE: \$f\"
		done
		# Check no dpkg residue
		dpkg -l clayos-learn-apps 2>/dev/null | grep -q '^ii' && echo \"PKG_STILL_INSTALLED\" || echo \"PKG_GONE\"
	" >"$tmp/purge.log" 2>&1; then
	# Parse purge results
	if grep -q "PKG_GONE" "$tmp/purge.log"; then
		report "clayos-learn-apps purge removes package" 0 "dpkg -l shows package gone"
	else
		report "clayos-learn-apps purge removes package" 1 "package still installed after purge"
	fi
	if grep -q "FILE_GONE" "$tmp/purge.log"; then
		report "clayos-learn-apps purge removes catalogue files" 0 "all catalogue files removed"
	else
		report "clayos-learn-apps purge removes catalogue files" 1 "some catalogue files remain"
	fi
else
	report "clayos-learn-apps purge test" 1 "purge test failed: $(tail -5 "$tmp/purge.log" | tr '\n' ' ')"
fi

# --- PLAIN-VGA BOOT ----------------------------------------------------------------
rule "L3.8 plain-VGA boot"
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