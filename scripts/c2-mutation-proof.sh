#!/bin/bash
# c2-mutation-proof.sh — prove that a gate check can FAIL.
#
# WHAT IT IS. A gate that has never been seen to fail is a gate that might not be able to.
# For each named check, this script applies a MUTATION to the tree, builds the image from
# that mutated tree, boots it, and reports WHICH NAMED CHECKS FAILED. The point is the name:
# the mutation table in C2-REPORT.md has to say which check broke, so the mutation and the
# check have to be in the same run.
#
# IT IS NOT THE GATE. The gate (scripts/verify-c2.sh) is unchanged and is what the milestone
# is judged by. This is the instrument that shows the gate's checks bite.
#
# The guest-side mutations are applied to a CLONE, never to the working tree, and they are
# applied to the IMAGE's files, because that is where the guest reads them from.
#
# usage: c2-mutation-proof.sh <mutation-name> [...]
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
work_root=${CLAYOS_C2_WORK:-/mnt/WD/clayos-work}
mkdir -p "$work_root" || exit 1

# The QEMU pidfile (supervisor note C2-21): every boot waits for the previous one BY PID.
pidfile="$work_root/c2build/qemu.pid"
wait_for_previous_boot() {
	[ -f "$pidfile" ] || return 0
	local old
	old=$(cat "$pidfile" 2>/dev/null) || return 0
	[ -n "$old" ] || return 0
	kill -0 "$old" 2>/dev/null || return 0
	printf 'waiting for the previous boot (pid %s)\n' "$old"
	while kill -0 "$old" 2>/dev/null; do sleep 2; done
}

# --- the mutations ------------------------------------------------------------------
# Each one: a name, what it changes, and the checks it is expected to break.
apply_mutation() { # name, clone-dir
	local name=$1 clone=$2
	case "$name" in
	no-foot)
		# The foot exec line is gone: the session has no terminal window.
		sed -i '/^exec --no-startup-id foot$/d' "$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf"
		echo "foot window opens in the session"
		;;
	no-null-sink)
		# The null sink is not loaded: PipeWire has no sink to list.
		sed -i '/pactl load-module module-null-sink/d' "$clone/scripts/clayos-c2-selftest.sh"
		echo "pipewire sink available"
		;;
	us-only)
		# The Arabic layout is gone: the switch has nothing to switch to.
		sed -i 's/xkb_layout "us,ara"/xkb_layout "us"/' "$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf"
		echo "layout switch works"
		;;
	no-waybar)
		# waybar is not started: there is no bar at all.
		sed -i '/^exec --no-startup-id waybar /d' "$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf"
		echo "waybar running in the session"
		echo "exactly one bar process"
		;;
	two-waybars)
		# A SECOND bar: the session's config starts waybar twice, so there are two
		# bars on the screen, and the count made at the moment of the picture must
		# fail. The picture in the supervisor's note had exactly this - two bands of
		# the bar's colour, rows 0-29 and rows 30-59.
		cat >>"$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf" <<'EOF'

# MUTATION: a second bar.
exec --no-startup-id waybar -c /usr/share/clayos/waybar/config.jsonc -s /usr/share/clayos/waybar/style.css
EOF
		echo "exactly one bar process"
		;;
	no-language-module)
		# The layout indicator is not on the bar: the two crops of the bar - one with
		# each layout active - are the same picture, and the HOST's comparison of them
		# must fail. (This is a HOST-side check: the guest sends the crops and the host
		# compares them, so the mutation is proved by the comparison failing.)
		sed -i 's|"sway/language", ||' "$clone/packages/clayos-desktop-config/usr/share/clayos/waybar/config.jsonc"
		echo "the layout indicator changes on the bar"
		;;
	broken-ap-passphrase)
		# The AP cannot start: hostapd refuses a WPA passphrase shorter than eight
		# characters, so the AP is never up, the client's scan finds nothing, and both
		# Wi-Fi checks have to fail by name.
		#
		# This is a NEW mutation, and it is here because the `broken-hostapd` mutation
		# does NOT break the AP: hostapd accepts wpa=9 and comes up anyway, so both
		# Wi-Fi checks were right to pass. That mutation is kept and reported, not
		# weakened.
		# The pattern allows for leading whitespace: the assignment is INDENTED in the
		# self-test, and a pattern that does not match is a mutation that changes
		# nothing - which is the same trap the no-arabic mutation fell into, and the
		# first version of this one fell into it too.
		sed -i "s|^[[:space:]]*psk='clayostest-psk'$|psk='short'|" "$clone/scripts/clayos-c2-selftest.sh"
		echo "wifi connects end to end"
		echo "wifi rejects a wrong password"
		;;
	broken-hostapd)
		# The AP cannot start: the Wi-Fi checks must BOTH fail, and the "rejects a wrong
		# password" one must say "not measured" rather than pass on a network that is not
		# there.
		sed -i 's/^wpa=2$/wpa=9/' "$clone/scripts/clayos-c2-selftest.sh"
		echo "wifi connects end to end"
		echo "wifi rejects a wrong password"
		;;
	leaky-package)
		# A maintainer script that leaves a file BEHIND: the postrm puts one of the
		# package's own files back after dpkg removed it, so the package's file list
		# still has a survivor and "uninstall leaves no file behind" must fail.
		#
		# It is a POSTRM and not the postinst, and the postinst is NOT touched. The
		# first version of this mutation REPLACED the postinst, and the postinst is
		# generated by config-package-dev and is what DISPLACES greetd's config: with
		# it gone the greeter came up on tty7 instead of tty1, the self-test's login
		# never reached it, and the mutation measured a boot that failed to log in
		# instead of the mutation it had applied.
		cat >"$clone/packages/clayos-desktop-config/debian/postrm" <<'EOF'
#!/bin/sh
set -e
# MUTATION: a maintainer script that puts one of the package's own files back.
printf 'left behind by a maintainer script\n' >/etc/sway/config.clayos
exit 0
EOF
		chmod 755 "$clone/packages/clayos-desktop-config/debian/postrm"
		echo "uninstall leaves no file behind"
		;;
	bad-config)
		# A command sway does not know, in the drop-in that is INSTALLED: the config is
		# invalid, swaynag appears, and "sway config has no errors" must fail.
		#
		# It goes into 50-clayos.conf and not into a new file: the package's install
		# list names the files it ships, so a NEW file in the source tree is never
		# installed - the first version of this mutation was a NO-OP, and the check it
		# was supposed to break passed.
		printf '\n# MUTATION: a command sway does not have.\nthis-command-does-not-exist in sway\n' \
			>>"$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf"
		echo "sway config has no errors"
		;;
	solid-fill)
		# The background mode that is not a mode: the error the supervisor's screenshot
		# showed. "sway config has no errors" must fail and quote "Error on line".
		sed -i 's/^output \* bg #1c1c22 solid_color$/output * bg #1c1c22 solid_fill/' \
			"$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf"
		echo "sway config has no errors"
		;;
	missing-binary)
		# A key bound to a program that is not installed: the key does nothing, and
		# "key bindings resolve" must fail.
		sed -i 's|^bindsym XF86MonBrightnessDown exec brightnessctl|bindsym XF86MonBrightnessDown exec brightnessctlx|' \
			"$clone/packages/clayos-desktop-config/etc/sway/config.d/50-clayos.conf"
		echo "key bindings resolve"
		;;
	no-locale)
		# The locale is taken away: the session falls back to C and foot warns about it.
		#
		# The first version of this mutation only removed the update-locale call, and it
		# had NO effect: the session still had LANG=C.UTF-8, because the `locales`
		# package's own postinst had written /etc/locale.conf, and systemd's system
		# manager reads THAT file into the session's environment. So the locale is set to
		# C in both places.
		python3 - "$clone/scripts/c2-make-rootfs.sh" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
old = "chroot_run update-locale LANG=C.UTF-8 LC_ALL=C.UTF-8"
new = ("# MUTATION: the locale is C, not UTF-8.\n"
       "chroot_run update-locale LANG=C LC_ALL=C\n"
       "chroot_run sh -c 'printf \"LANG=C\\nLC_ALL=C\\n\" > /etc/locale.conf'")
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PYEOF
		echo "session locale is UTF-8"
		;;
	no-default-locale)
		# Exactly what b28c861 did: the builder's update-locale line is gone and nothing
		# else changes. The session stays UTF-8 (the locales package's /etc/locale.conf),
		# so the session check is EXPECTED to pass; only the default-locale check fails.
		sed -i '/^chroot_run update-locale LANG=C.UTF-8 LC_ALL=C.UTF-8$/d' "$clone/scripts/c2-make-rootfs.sh"
		if grep -q '^chroot_run update-locale' "$clone/scripts/c2-make-rootfs.sh"; then
			printf 'mutation no-default-locale changed nothing\n' >&2
			return 1
		fi
		echo "system default locale is UTF-8"
		;;
	no-arabic)
		# The foot window with the Arabic line is not started: the screenshot would have
		# no Arabic in it, and the check must fail.
		# The assignment is INDENTED in the self-test, so the pattern has to allow for
		# leading whitespace: the first version of this mutation was a NO-OP, and a
		# mutation that changes nothing proves nothing.
		sed -i '/^[[:space:]]*arabic_line=/,+8d' "$clone/scripts/clayos-c2-selftest.sh"
		echo "an Arabic line was sent to foot"
		;;
	combined)
		# ALL the guest-side mutations at once, in ONE boot. Each one is independent (they
		# touch different files and different checks), so one boot proves all of them, and
		# the report says exactly which checks broke. It is a fifth of the machine time of
		# one boot per mutation.
		apply_mutation no-foot "$clone" >/dev/null
		apply_mutation no-null-sink "$clone" >/dev/null
		apply_mutation us-only "$clone" >/dev/null
		# NOT two-waybars here: no-waybar DELETES the exec line and two-waybars ADDS
		# one, so together they would leave exactly one bar and the check would pass.
		# The two-waybars mutation is run on its own.
		apply_mutation no-waybar "$clone" >/dev/null
		apply_mutation broken-hostapd "$clone" >/dev/null
		apply_mutation leaky-package "$clone" >/dev/null
		apply_mutation bad-config "$clone" >/dev/null
		apply_mutation missing-binary "$clone" >/dev/null
		apply_mutation no-locale "$clone" >/dev/null
		apply_mutation no-arabic "$clone" >/dev/null
		echo "foot window opens in the session"
		echo "pipewire sink available"
		echo "layout switch works"
		echo "waybar running in the session"
		echo "exactly one bar process"
		echo "wifi connects end to end"
		echo "wifi rejects a wrong password"
		echo "uninstall leaves no file behind"
		echo "sway config has no errors"
		echo "key bindings resolve"
		echo "session locale is UTF-8"
		echo "an Arabic line was sent to foot"
		;;
	*)
		printf 'unknown mutation: %s\n' "$name" >&2
		return 1
		;;
	esac
}

# --- build and boot, once per mutation -------------------------------------------------
build_and_boot() { # mutation-name
	local name=$1
	local clone="$work_root/mutation-$name"
	rm -rf "$clone"
	git clone --quiet --no-hardlinks "$project_root" "$clone" || return 1
	# The expected failures are printed by apply_mutation, one per line.
	local expected
	expected=$(apply_mutation "$name" "$clone") || return 1
	printf '\n=== mutation: %s ===\n' "$name"
	printf 'expected to break: %s\n' "$(printf '%s' "$expected" | tr '\n' ',')"

	(
		cd "$clone" || exit 1
		# THE BUILD RUNS IN THE BUILD CONTAINER, and the container gets the MUTATED tree:
		# in-build-env.sh --repo binds the clone at /clayos, so /clayos IS the mutated
		# tree, and the packages and the image are built from it. (Running the build on
		# the host would need a chroot and a root that the host does not give.)
		# shellcheck disable=SC2016
		# The single quotes are deliberate: the script inside the container expands $p
		# itself, and the variable here is the HOST's path to the clone.
		"$clone/scripts/in-build-env.sh" --root --image "${CLAYOS_BUILD_IMAGE:-clayos-build-env:c2}" \
			--repo "$clone" -- bash -c '
				cd /clayos || exit 1
				for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config; do
					(cd "$p" && dpkg-buildpackage -us -uc -b >/tmp/mutation-build.log 2>&1) || {
						echo "BUILD FAILED for $p"
						tail -5 /tmp/mutation-build.log
						exit 1
					}
				done
				mkdir -p build
				/clayos/scripts/c2-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/c2.img
			'
	) >"$work_root/mutation-$name.build.log" 2>&1
	if [ ! -f "$clone/build/c2.img" ]; then
		printf 'mutation %s: the BUILD failed, so nothing was measured\n' "$name"
		tail -5 "$work_root/mutation-$name.build.log"
		return 1
	fi

	local report="$work_root/mutation-$name.report.txt"
	local kern initrd
	kern=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$clone/build/rootfs/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	: >"$report"
	wait_for_previous_boot
	# ONE QEMU AT A TIME, with the same hard timeout the gate uses, and a snapshot so a
	# crash cannot damage the image.
	#
	# -vga none, because QEMU ADDS ITS DEFAULT VGA CARD unless it is told not to, and the
	# gate's first boot says why: with two graphics devices the guest's greeter lands on
	# tty7 instead of tty1, the self-test's login never reaches it, and the mutation
	# measures a boot that failed to log in. Measured, in the first combined run:
	#     DIAG sessions after login attempts :: 1 100 _greetd seat0 408 greeter tty7
	#     DISPLAY DRIVERS bochs-drm,virtio_gpu
	# so ONE boot, ONE graphics device - the same as the gate's.
	# 1800 s, not the gate's 900: a MUTATED boot is slower than a clean one - the
	# self-test's Wi-Fi section waits for an AP that the mutation broke, and the
	# uninstall section installs and removes packages - and the first combined run was
	# killed by the timeout in the middle of the self-test, so six of the twelve
	# expected failures were "the check did not fail" for that reason alone.
	timeout --kill-after=30 1800 qemu-system-x86_64 \
		-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot -snapshot \
		-kernel "$kern" -initrd "$initrd" \
		-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
		-chardev "file,id=clayosreport,path=$report" \
		-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
		-chardev "file,id=clayoscred,path=/dev/null,input-path=$work_root/mutation-pass" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		-vga none -device virtio-gpu-pci \
		-drive "file=$clone/build/c2.img,if=virtio,format=raw" \
		>"$work_root/mutation-$name.console.log" 2>&1 &
	local qpid=$!
	echo "$qpid" >"$pidfile"
	wait "$qpid"
	rm -f "$pidfile"
	if [ ! -s "$report" ]; then
		printf 'mutation %s: the guest reported nothing\n' "$name"
		return 1
	fi

	# A HOST-SIDE CHECK is not in the guest's report: the guest sends the pictures and
	# the HOST measures them. For those, the mutation is proved by the HOST's own
	# measurement FAILING.
	host_check_failed() { # check-name, report-file
		local c=$1 rf=$2
		case "$c" in
		"the layout indicator changes on the bar")
			local a="$work_root/mutation-$name.bar-us.png"
			local b="$work_root/mutation-$name.bar-ara.png"
			extract_shot "$rf" "bar-us" "$a" || return 1
			extract_shot "$rf" "bar-ara" "$b" || return 1
			# The comparison must FAIL: the two crops are the same picture.
			if "$project_root/scripts/clayos-c2-pngcheck" --compare 2e2e3c "$a" "$b" >/dev/null 2>&1; then
				return 1
			fi
			return 0
			;;
		*)
			return 1
			;;
		esac
	}
	extract_shot() { # report-file, shot-name, output-png
		awk -v n="$2" '
			$0 == "SHOT-BEGIN " n { inside = 1; next }
			$0 == "SHOT-END " n   { inside = 0; next }
			inside { print }
		' "$1" 2>/dev/null | tr -d '\n' | base64 -d >"$3" 2>/dev/null
		[ -s "$3" ]
	}
	local ok=0 broken=""
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		if grep -qF "CHECK FAIL $c ::" "$report"; then
			broken="$broken $c"
			ok=$((ok + 1))
		elif host_check_failed "$c" "$report"; then
			broken="$broken $c (on the host)"
			ok=$((ok + 1))
		else
			printf 'mutation %s: %s was expected to FAIL and it did NOT\n' "$name" "$c"
			ok=-1
		fi
	done <<EOF
$expected
EOF
	if [ "$ok" -gt 0 ]; then
		printf 'mutation %s: the expected check(s) failed as they should:%s\n' "$name" "$broken"
	else
		printf 'mutation %s: THE MUTATION DID NOT BREAK THE CHECK\n' "$name"
		return 1
	fi
	# The other checks, for the record.
	printf '  other checks that failed in this run: %s\n' \
		"$(grep -E '^CHECK FAIL ' "$report" | sed -E 's/^CHECK FAIL (.*) ::.*/\1/' | grep -v -x -F -f <(printf '%s\n' "$expected") | tr '\n' ',')"
	return 0
}

if [ $# -eq 0 ]; then
	printf 'usage: c2-mutation-proof.sh <mutation-name> [...]\n' >&2
	printf 'known mutations: no-foot no-null-sink us-only no-waybar broken-hostapd leaky-package\n' >&2
	printf '                 bad-config solid-fill missing-binary no-locale no-arabic combined\n' >&2
	exit 2
fi

# The credential file the guest reads its password from. It is NOT the password of a user:
# the mutation runs do not need a working login for the checks under test, and the file is
# regenerated per run.
# A fresh random password per run, readable by its owner only: a fixed one
# sat in the repository. It never reaches a log, ps or a commit.
(umask 077; tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24 >"$work_root/mutation-pass"; echo >>"$work_root/mutation-pass")

rc=0
for m in "$@"; do
	build_and_boot "$m" || rc=1
done
exit $rc