#!/bin/bash
# l1-mutation-proof.sh — prove that an L1 gate check can FAIL.
#
# WHAT IT IS. A gate that has never been seen to fail is a gate that might not be able to.
# For each named check, this script applies a MUTATION to the tree, builds the image from
# the mutated tree, boots it, and reports WHICH NAMED CHECKS FAILED. The point is the
# name: the mutation table has to say which check broke, so the mutation and the check have
# to be in the same run.
#
# IT IS NOT THE GATE. The gate (scripts/verify-l1.sh) is unchanged and is what the
# milestone is judged by. This is the instrument that shows the gate's checks bite.
#
# ONE MUTATION PER BOOT, ONE QEMU AT A TIME. The C2 lesson: the mutations INTERACT, and a
# combined boot that proves nothing looks exactly like a row in the table. Every boot
# waits for the previous one BY PID (the pidfile rule), never by a pattern.
#
# THE IMAGE IS BUILT ONCE. The mutations are applied to the STAGED TREE — the image's own
# files, which is where the guest reads them from — and the image is rebuilt from it with
# mkfs.ext4 -d, which takes a minute instead of the thirteen a fresh mmdebstrap takes.
# The mutations that are about the BUILD ITSELF (the Arabic catalogue) are applied to the
# package's source and the build must FAIL; that one needs no image at all.
#
# usage: l1-mutation-proof.sh <mutation-name> [...]
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
work_root=${CLAYOS_L1_WORK:-/mnt/WD/clayos-work}
mkdir -p "$work_root" || exit 1

# The QEMU pidfile (supervisor note C2-21): every boot waits for the previous one BY PID.
pidfile="$work_root/l1mutation/qemu.pid"
mkdir -p "$(dirname "$pidfile")"
wait_for_previous_boot() {
	[ -f "$pidfile" ] || return 0
	local old
	old=$(cat "$pidfile" 2>/dev/null) || return 0
	[ -n "$old" ] || return 0
	kill -0 "$old" 2>/dev/null || return 0
	printf 'waiting for the previous boot (pid %s)\n' "$old"
	while kill -0 "$old" 2>/dev/null; do sleep 2; done
}

clone="$work_root/l1mutation/clone"
# THE BUILD IMAGE, by the hash of the clone's own Dockerfile, exactly as the gate
# builds it: an image that is not the one the commit describes measures something else.
dockerfile_sha=$(sha256sum "$project_root/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
# THE CACHED IMAGE IS TAGGED BY THE HEAD IT WAS BUILT FROM. A gate that runs on a stale
# image is measuring something else (supervisor note C2-34), and the same is true of the
# instrument: the image is rebuilt whenever the HEAD it was built from is not the HEAD
# that is being measured.
head=$(git -C "$project_root" rev-parse --short HEAD)
image="$work_root/l1mutation/l1-$head.img"
# THE TREE IS THE CLONE'S OWN STAGED TREE. It is not copied: a staged tree has
# /dev/null and /dev/random in it, and only root can create those, and this script
# is not root. (Measured: `cp -a` of the tree reported "cannot create special file
# .../dev/null: Operation not permitted" for every one of them, and the tree that
# came out had no /dev at all.)
tree="$clone/build/rootfs"

# The catalogue's fixture names live in the self-test and in the dump checker, and the
# mutations below do not need them: they change the CODE, not the fixtures.

# --- the mutations ------------------------------------------------------------------
# Each one: a name, what it changes, and the checks it is expected to break.
apply_mutation() { # name, tree-dir
	local name=$1 tree_dir=$2
	local hub="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/hub.py"
	local catalog="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/catalog.py"
	local progress="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/progress.py"
	local launch="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/launch.py"
	local selftest="$tree_dir/usr/local/sbin/clayos-l1-selftest"
	local postrm="$tree_dir/var/lib/dpkg/info/clayos-learn-hub.postrm"
	case "$name" in
	force-ltr-in-arabic)
		# The window is laid out LEFT TO RIGHT even in Arabic. The hub's own report and
		# the ink in the picture must both say so.
		python3 - "$hub" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "self._apply_direction(window, self._direction())"
new = "self._apply_direction(window, Gtk.TextDirection.LTR)  # MUTATION"
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the window is always left to right", file=sys.stderr)
PYEOF
		echo "the hub's direction is rtl in Arabic"
		echo "the hub's group list is on the right in Arabic"
		echo "the header's ink is on the right in Arabic"
		;;
	no-catalogue-entry)
		# The hub shows NO entries at all: the test entry never appears under its group.
		python3 - "$catalog" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "        catalogue.entries.append(entry)"
new = "        pass  # MUTATION: the entry is dropped"
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: every catalogue entry is dropped", file=sys.stderr)
PYEOF
		echo "the catalogue entry appears under its group only"
		;;
	catalogue-not-skipped)
		# A malformed catalogue file is FATAL: the hub does not open at all.
		python3 - "$catalog" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        try:
            data = json.loads(raw)
        except ValueError as exc:
            catalogue.errors.append((name, "is not valid JSON (%s)" % exc))
            continue"""
new = """        data = json.loads(raw)  # MUTATION: not skipped"""
assert text.count(old) == 1, "the JSON anchor is not in the file"
text = text.replace(old, new, 1)
old = """        try:
            entry = validate_entry(data, source=name)
        except ValueError as exc:
            catalogue.errors.append((name, str(exc)))
            continue"""
new = """        entry = validate_entry(data, source=name)  # MUTATION: not skipped"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: a malformed catalogue file is fatal", file=sys.stderr)
PYEOF
		echo "a malformed catalogue file is reported and skipped"
		echo "the hub still opens with a malformed catalogue file"
		;;
	show-uninstalled-entry)
		# The hub shows an entry whose desktop file is NOT installed: a broken app in
		# the list, which is exactly what the rule exists to prevent.
		python3 - "$catalog" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        if not _desktop_is_installed(entry.desktop_id, applications_dir):
            catalogue.hidden.append(
                (entry, "its desktop file %s is not installed" % entry.desktop_id)
            )
            continue"""
new = """        pass  # MUTATION: the desktop file is not checked"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: an entry for an uninstalled app is shown", file=sys.stderr)
PYEOF
		echo "an entry for an uninstalled app is hidden"
		;;
	hub-tryexec-branch-dropped)
		# The hub LISTS an entry whose TryExec program is not installed: the
		# desktop file is ours (the diverted id) even when thonny is absent on
		# a --no-install-recommends PC, so the branch dropped leaves a tappable
		# app that cannot start. The unit tests carry the branch: the case
		# test_an_entry_whose_tryexec_program_is_not_installed_is_hidden fails
		# by name (note 19 item 2).
		python3 - "$catalog" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        tryexec = _desktop_tryexec(entry.desktop_id, applications_dir)
        if tryexec is not None and not _tryexec_program_installed(tryexec):
            catalogue.hidden.append(
                (entry, "its program %s is not installed" % tryexec)
            )
            continue
"""
new = "        # MUTATION: the TryExec branch is dropped\n"
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the hub ignores TryExec", file=sys.stderr)
PYEOF
		echo "the progress unit tests pass in the guest"
		;;
	hub-carrier-dropped)
		# The Arabic carrier is LC_ALL removed, LC_MESSAGES=ar_JO.UTF-8,
		# LANGUAGE=ar (note 14). This mutation makes the locale C.UTF-8, so
		# the app the hub starts is not Arabic. The launch unit tests carry
		# the carrier: test_arabic_launch_gets_the_desktop_id_and_the_arabic_carrier
		# fails by name in the guest (the same test file the build runs).
		python3 - "$launch" "$hub" <<'PYEOF'
import os, sys
hits = 0
for path in sys.argv[1:]:
    if not os.path.exists(path):
        continue
    text = open(path, encoding="utf-8").read()
    if "ar_JO.UTF-8" not in text:
        continue
    open(path, "w", encoding="utf-8").write(text.replace("ar_JO.UTF-8", "C.UTF-8"))
    hits += 1
if hits == 0:
    sys.exit("ar_JO.UTF-8 is in neither launch.py nor hub.py; the Arabic "
             "carrier is not where the launch tests look for it")
print("MUTATION: the Arabic carrier's locale is C.UTF-8", file=sys.stderr)
PYEOF
		echo "the progress unit tests pass in the guest"
		;;
	store-in-tmp)
		# The progress store lives in the session's RUNTIME directory, which is a
		# memory filesystem: the progress is gone after the reboot.
		python3 - "$progress" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = '    base = os.environ.get("XDG_DATA_HOME") or ""'
new = '    base = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"  # MUTATION'
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the progress store is in the runtime directory", file=sys.stderr)
PYEOF
		echo "the progress survived the reboot"
		;;
	db-mode-0644)
		# The database is created readable by everybody else.
		python3 - "$progress" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o600)"
new = "os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o644)  # MUTATION"
assert text.count(old) == 1, "the mutation's anchor is not in the file"
text = text.replace(old, new, 1)
old = "os.chmod(str(candidate), 0o600)"
new = "os.chmod(str(candidate), 0o644)  # MUTATION"
assert text.count(old) == 1, "the second anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the database is created 0644", file=sys.stderr)
PYEOF
		echo "the progress database is private to its user"
		;;
	no-restart)
		# The hub changes its language without restarting: the Arabic window is the
		# SAME process, and nothing was stored.
		python3 - "$hub" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "        environment.pop(\"CLAYOS_LEARN_TEST_PICK_LANGUAGE\", None)"
new = """        environment.pop("CLAYOS_LEARN_TEST_PICK_LANGUAGE", None)
        # MUTATION: no restart and no new process. The language changes in place,
        # so nothing is stored, nothing is restarted, and the generation counter
        # stays at zero.
        self._language = language
        self._trans = i18n.translation(language)
        self._apply_direction(self._window, self._direction())
        self._write_dump()
        return"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the hub changes its language without restarting", file=sys.stderr)
PYEOF
		echo "the hub restarts itself in the chosen language"
		echo "the hub restarted itself in the new language"
		;;
	leaky-package)
		# A maintainer script puts one of the package's own files back after dpkg
		# removed it.
		cat >"$postrm" <<'EOF'
#!/bin/sh
set -e
# MUTATION: a maintainer script that puts one of the package's own files back.
# The file is one of the PACKAGE'S OWN, because that is the list the check looks
# at: a file the package never shipped cannot be a file the package left behind.
#
# The DIRECTORY is created first, because dpkg has just removed it as well, and
# a redirect into a directory that is not there fails: the first version of this
# mutation wrote the file into a directory that was gone, so the file was never
# created, and the check was right to pass. A mutation that does not happen is
# not a mutation.
mkdir -p /usr/share/clayos-learn/catalog.d
printf 'left behind by a maintainer script\n' >/usr/share/clayos-learn/catalog.d/README.md
exit 0
EOF
		chmod 755 "$postrm"
		echo "removing the hub leaves no file behind"
		echo "purging the hub leaves no file behind"
		;;
	profile-read-outside-transaction)
		# The profile is READ OUTSIDE the write transaction and all three columns
		# are written back, so a concurrent set_profile loses one of the two
		# changes. The unit test in the guest is the check that bites: the two
		# writers are arranged so that the interleaving always happens.
		python3 - "$progress" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        with self._transaction(self._connection()) as conn:
            current = self._profile_from_row(
                conn.execute(
                    "SELECT language, group_id, display_name FROM profile WHERE id = 1"
                ).fetchone()
            )
            new_language = current.language if language is None else language"""
new = """        current = self.profile()  # MUTATION: the read is outside the transaction
        new_language = current.language if language is None else language"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the profile is read outside the write transaction", file=sys.stderr)
PYEOF
		echo "the progress unit tests pass in the guest"
		;;
	deep-json-crashes-the-hub)
		# A deeply NESTED but VALID catalogue file. json.loads parses JSON
		# recursively, so this file raises RecursionError -- a RuntimeError, not
		# a ValueError -- and it used to escape the catalogue reader and stop
		# the hub from opening at all.
		python3 - "$catalog" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "        except RecursionError:"
assert text.count(old) == 1, "the mutation's anchor is not in the file"
start = text.index(old)
end = text.index("        try:\n            entry = validate_entry", start)
# MUTATION: the RecursionError handler is gone, so the exception escapes.
open(path, "w", encoding="utf-8").write(text[:start] + text[end:])
print("MUTATION: a deeply nested catalogue file stops the hub", file=sys.stderr)
PYEOF
		echo "a deeply nested catalogue file is reported and skipped"
		echo "the hub still opens with a malformed catalogue file"
		;;
	desktop-id-may-be-a-path)
		# The desktop_id is not checked to be a plain basename, so an entry
		# can name a PATH -- and the id is joined to the applications
		# directory and opened, so the entry can point outside it.
		python3 - "$catalog" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    _require(
        _is_plain_basename(desktop_id),
        "the desktop_id %r%s is not a plain file name; it must be one "
        "component, with no directory part, no '..' and no leading dot"
        % (desktop_id, where),
    )
"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
# MUTATION: the basename rule is gone.
open(path, "w", encoding="utf-8").write(text.replace(old, "", 1))
print("MUTATION: a desktop id may be a path", file=sys.stderr)
PYEOF
		echo "a catalogue entry with a path in its desktop id is skipped"
		;;
	reboot-window-check-not-reported)
		# The self-test does not REPORT the check "the hub's window is in the
		# session after the reboot" at all. It used to report it only when it
		# FAILED, and the gate did not require the name, so a missing check
		# was indistinguishable from a passing one.
		#
		# The gate's own reader reports a check the guest never mentioned as
		# a FAILURE ("the guest never reported this check"), so removing the
		# report must break the named check.
		python3 - "$selftest" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """	if [ -n "$app_id" ]; then
		emit "WINDOW-RECT reboot $rect"
		check "the hub's window is in the session after the reboot" 0 \\
			"sway's window tree shows a window with the app id $app_id at $rect"
	else"""
new = """	if [ -n "$app_id" ]; then
		emit "WINDOW-RECT reboot $rect"
		# MUTATION: the check is not reported at all.
	else"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the reboot window check is never reported", file=sys.stderr)
PYEOF
		echo "the hub's window is in the session after the reboot"
		;;
	dump-is-world-readable)
		# The hub's layout dump is created 0644, and it carries the LEARNER's
		# profile -- their language, their age group and their display name.
		python3 - "$tree_dir/usr/lib/python3/dist-packages/clayos_learn/dump.py" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "    handle = os.open(temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, DUMP_MODE)"
new = "    handle = os.open(temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)  # MUTATION"
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the layout dump is created 0644", file=sys.stderr)
PYEOF
		echo "the hub's layout dump is private to its user"
		;;
	low-contrast-header)
		# The header's text goes back to the DARK GREY it had, on the DARK
		# NAVY background: a contrast ratio of 1.10:1, which is the ratio of
		# two colours nobody can tell apart. The measurement is made on the
		# HOST, from the picture the guest sends, so this mutation is proved
		# by the host's own measurement failing.
		python3 - "$hub" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """.clayos-learn-title {
    color: #f7f9fc;
    font-size: 20pt;"""
new = """.clayos-learn-title {
    font-size: 20pt;"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
text = text.replace(old, new, 1)
old = """.clayos-learn-subtitle {
    color: #e8eef7;
    font-size: 11pt;"""
new = """.clayos-learn-subtitle {
    font-size: 11pt;"""
assert text.count(old) == 1, "the second anchor is not in the file"
text = text.replace(old, new, 1)
old = """    color: #f7f9fc;
    padding: 10px 14px;"""
new = """    padding: 10px 14px;"""
assert text.count(old) == 1, "the third anchor is not in the file"
text = text.replace(old, new, 1)
open(path, "w", encoding="utf-8").write(text)
print("MUTATION: the header's text is dark grey on dark navy", file=sys.stderr)
PYEOF
		echo "the header's contrast is readable in English"
		echo "the header's contrast is readable in Arabic"
		;;
	purge-deletes-progress)
		# The purge takes the learner's progress with it: a package removal that
		# deletes a child's stars.
		cat >"$postrm" <<'EOF'
#!/bin/sh
set -e
# MUTATION: the purge deletes the learner's progress.
rm -rf /home/clayos/.local/share/clayos-learn
exit 0
EOF
		chmod 755 "$postrm"
		echo "the learner's progress survives the purge"
		;;
	incomplete-arabic)
		# THE ARABIC IS INCOMPLETE. One message loses its Arabic, and the BUILD must
		# fail: a half-translated hub shows an English sentence in the middle of an
		# Arabic screen. This one is about the BUILD, so it needs no image and no
		# boot: the package build itself has to refuse.
		python3 - "$work_root/l1mutation/po-mutated.po" "$clone/packages/clayos-learn-hub/po/ar.po" <<'PYEOF'
import sys
target = sys.argv[1]
source = sys.argv[2]
text = open(source, encoding="utf-8").read()
old = 'msgid "Little Ones"\nmsgstr "الصغار"'
new = 'msgid "Little Ones"\nmsgstr ""'
assert text.count(old) == 1, "the mutation's anchor is not in the po file"
open(target, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: one Arabic message is empty", file=sys.stderr)
PYEOF
		echo "the Arabic translation is complete at build time"
		;;
	*)
		printf 'unknown mutation: %s\n' "$name" >&2
		return 1
		;;
	esac
}

# --- build the image once --------------------------------------------------------------
if [ ! -f "$image" ] || [ ! -d "$tree" ]; then
	printf '=== building the L1 image once for the mutations ===\n'
	rm -rf "$clone"
	git clone --quiet --no-hardlinks "$project_root" "$clone" || exit 1
	dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
	build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
	if ! "$clone/scripts/in-build-env.sh" --root --net-admin --image "$build_image" --repo "$clone" -- \
		bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-apps packages/clayos-learn-hub packages/clayos-family; do (cd \$p && dpkg-buildpackage -us -uc -b >/dev/null 2>&1) || exit 1; done && mkdir -p /clayos/build && /clayos/scripts/l1-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l1.img" \
		>"$work_root/l1mutation/build.log" 2>&1; then
		printf 'the build failed; the mutations cannot run\n'
		tail -5 "$work_root/l1mutation/build.log"
		exit 1
	fi
	cp "$clone/build/l1.img" "$image"
	printf 'the image is built\n'
fi

# --- the boot -------------------------------------------------------------------------
boot_and_collect() { # out-file, seconds, image-file
	local out=$1 secs=$2 boot_image=$3
	local kern initrd
	kern=$(find "$tree/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$tree/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	[ -n "$kern" ] && [ -n "$initrd" ] || return 1
	wait_for_previous_boot
	timeout --kill-after=30 "$secs" qemu-system-x86_64 \
		-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot \
		-kernel "$kern" -initrd "$initrd" \
		-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
		-chardev "file,id=clayosreport,path=$out" \
		-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
		-chardev "file,id=clayoscred,path=/dev/null,input-path=$work_root/l1mutation/pass" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		-vga none -device virtio-gpu-pci \
		-drive "file=$boot_image,if=virtio,format=raw" \
		>"$work_root/l1mutation/console-$(basename "$out").log" 2>&1 &
	local qpid=$!
	echo "$qpid" >"$pidfile"
	wait "$qpid"
	rm -f "$pidfile"
	[ -s "$out" ]
}

# The credential file the guest reads its password from. It is NOT the password of a user:
# the mutation runs do not need a working login for the checks under test.
# A fresh random password per run, readable by its owner only: a fixed one
# sat in the repository. It never reaches a log, ps or a commit.
(umask 077; tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24 >"$work_root/l1mutation/pass"; echo >>"$work_root/l1mutation/pass")

# A HOST-SIDE CHECK is not in the guest's report: the guest sends the pictures and the
# HOST measures them. For those, the mutation is proved by the HOST's own measurement
# FAILING.
extract_shot() { # report-file, shot-name, output-png
	awk -v n="$2" '
		$0 == "SHOT-BEGIN " n { inside = 1; next }
		$0 == "SHOT-END " n   { inside = 0; next }
		inside { print }
	' "$1" 2>/dev/null | tr -d '\n' | base64 -d >"$3" 2>/dev/null
	[ -s "$3" ]
}

host_check_failed() { # check-name, report-file
	local c=$1 rf=$2
	case "$c" in
	"the header's ink is on the right in Arabic")
		local png="$work_root/l1mutation/host-ar.png"
		extract_shot "$rf" "ar" "$png" || return 1
		# The comparison must FAIL: the ink is on the LEFT, and the check asks for
		# the right. The band is found by the hub's own header colour.
		if "$project_root/scripts/clayos-c2-pngcheck" --ink-band 243b53 \
			right "$png" >/dev/null 2>&1; then
			return 1
		fi
		return 0
		;;
	"the header's contrast is readable in English")
		local png="$work_root/l1mutation/host-en.png"
		extract_shot "$rf" "en" "$png" || return 1
		# The measurement must FAIL: the ink is dark grey on dark navy, and the
		# ratio is far below the 4.5:1 that WCAG AA asks for.
		if "$project_root/scripts/clayos-c2-pngcheck" --contrast 243b53 4.5 \
			"$png" >/dev/null 2>&1; then
			return 1
		fi
		return 0
		;;
	"the header's contrast is readable in Arabic")
		local png="$work_root/l1mutation/host-ar.png"
		extract_shot "$rf" "ar" "$png" || return 1
		if "$project_root/scripts/clayos-c2-pngcheck" --contrast 243b53 4.5 \
			"$png" >/dev/null 2>&1; then
			return 1
		fi
		return 0
		;;
	*)
		return 1
		;;
	esac
}

rc=0
for m in "$@"; do
	printf '\n=== mutation: %s ===\n' "$m"

	# THE BUILD-TIME MUTATION. The Arabic catalogue is checked by the package build,
	# so the proof is that the BUILD fails. No image, no boot: the build is the
	# thing under test.
	if [ "$m" = incomplete-arabic ]; then
		expected=$(apply_mutation "$m" "$tree") || {
			printf 'mutation %s: the mutation itself failed\n' "$m"
			rc=1
			continue
		}
		printf 'expected to break: %s\n' "$(printf '%s' "$expected" | tr '\n' ',')"
		cp "$work_root/l1mutation/po-mutated.po" "$clone/packages/clayos-learn-hub/po/ar.po"
		build_log="$work_root/l1mutation/build-$m.log"
		if "$clone/scripts/in-build-env.sh" --root --image "${CLAYOS_BUILD_IMAGE:-clayos-build-env:c2}" \
			--repo "$clone" -- \
			bash -c "cd /clayos/packages/clayos-learn-hub && dpkg-buildpackage -us -uc -b" \
			>"$build_log" 2>&1; then
			printf 'mutation %s: the BUILD SUCCEEDED with an incomplete Arabic, and it should have failed\n' "$m"
			rc=1
		elif grep -q 'the Arabic translation is not complete' "$build_log"; then
			printf 'mutation %s: the expected check(s) failed as they should:%s\n' "$m" "$expected"
			printf '  the build said: %s\n' "$(grep -m1 'the Arabic translation is not complete' "$build_log")"
		else
			printf 'mutation %s: the build failed, but NOT because of the translation\n' "$m"
			tail -5 "$build_log"
			rc=1
		fi
		continue
	fi

	# THE TREE IS NOT COPIED. It cannot be: a staged tree has /dev/null and
	# /dev/random in it, and only root can create those, and this script is not
	# root. (Measured: `cp -a` of the tree reported "cannot create special file
	# .../dev/null: Operation not permitted" for every one of them, and the copy
	# that came out was a tree with no /dev at all.)
	#
	# So the four files a mutation can touch are BACKED UP and RESTORED around it,
	# and the image is built from the tree itself.
	backup="$work_root/l1mutation/backup"
	rm -rf "$backup"
	mkdir -p "$backup"
	for f in \
		usr/lib/python3/dist-packages/clayos_learn/hub.py \
		usr/lib/python3/dist-packages/clayos_learn/catalog.py \
		usr/lib/python3/dist-packages/clayos_learn/progress.py \
		usr/lib/python3/dist-packages/clayos_learn/launch.py \
		usr/lib/python3/dist-packages/clayos_learn/dump.py \
		usr/local/sbin/clayos-l1-selftest \
		var/lib/dpkg/info/clayos-learn-hub.postrm; do
		if [ -f "$tree/$f" ]; then
			mkdir -p "$backup/$(dirname "$f")"
			cp -p "$tree/$f" "$backup/$f"
			echo "$f" >>"$backup/manifest"
		fi
	done

	expected=$(apply_mutation "$m" "$tree") || {
		printf 'mutation %s: the mutation itself failed\n' "$m"
		rc=1
		continue
	}
	printf 'expected to break: %s\n' "$(printf '%s' "$expected" | tr '\n' ',')"

	# THE IMAGE IS BUILT IN THE BUILD CONTAINER, because mkfs.ext4 is not on the
	# host: the host has no e2fsprogs, and the tool is the project's toolchain.
	# (Measured: "mkfs.ext4: command not found" on the host.) The image is written
	# into the clone, which is the bind mount, and the container's handover gives
	# it back to the host user.
	mut_image="$clone/build/mutated.img"
	# THE REBUILD IS THE SIZE OF THE TREE IT MUTATES (one rule in
	# scripts/clayos-image-size.sh, the same one the builder uses; measured: a
	# fixed 4096 MB default died in mkfs.ext4 when the app catalogue moved the
	# tree to 5.4 GB). The caller's CLAYOS_IMAGE_MB knob still wins.
	mb=$("$clone/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone" -- \
		/clayos/scripts/clayos-image-size.sh /clayos/build/rootfs 2>/dev/null | tail -n 1)
	mb=${mb:-8192}
	rm -f "$mut_image"
	if ! "$clone/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone" -- \
		mkfs.ext4 -q -F -L clayos -d /clayos/build/rootfs /clayos/build/mutated.img \
		"${mb}M" >"$work_root/l1mutation/mkfs.log" 2>&1; then
		printf 'mutation %s: the image could not be built from the mutated tree\n' "$m"
		tail -3 "$work_root/l1mutation/mkfs.log"
		rc=1
		continue
	fi

	report="$work_root/l1mutation/report-$m.txt"
	report2="$work_root/l1mutation/report-$m-2.txt"
	: >"$report"
	: >"$report2"
	# TWO BOOTS, ON THE SAME DISK: the second one is the second PHASE of the
	# self-test, and two of the checks under test live there. A mutation that is
	# only run once would prove nothing about them.
	boot_and_collect "$report" 1800 "$mut_image"
	boot_and_collect "$report2" 1800 "$mut_image"

	ok=0
	broken=""
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		# A CHECK THAT IS NO LONGER PASSING IS BROKEN. That includes a check the
		# guest never reported at all: a mutation that stops the hub from opening
		# takes the checks with it, and that is a break, not a mystery.
		if grep -qF "CHECK PASS $c ::" "$report" || grep -qF "CHECK PASS $c ::" "$report2"; then
			printf 'mutation %s: %s was expected to FAIL and it did NOT\n' "$m" "$c"
			ok=-1
		elif host_check_failed "$c" "$report"; then
			broken="$broken $c (on the host)"
			ok=$((ok + 1))
		elif grep -qF "CHECK FAIL $c ::" "$report" || grep -qF "CHECK FAIL $c ::" "$report2"; then
			broken="$broken $c"
			ok=$((ok + 1))
		else
			broken="$broken $c (the guest never reported it)"
			ok=$((ok + 1))
		fi
	done <<EOF
$expected
EOF
	if [ "$ok" -gt 0 ]; then
		printf 'mutation %s: the expected check(s) failed as they should:%s\n' "$m" "$broken"
	else
		printf 'mutation %s: THE MUTATION DID NOT BREAK THE CHECK\n' "$m"
		rc=1
	fi
	printf '  other checks that failed in this run: %s\n' \
		"$(grep -E '^CHECK FAIL ' "$report" | sed -E 's/^CHECK FAIL (.*) ::.*/\1/' | grep -v -x -F -f <(printf '%s\n' "$expected") | tr '\n' ',')"
	# THE TREE IS PUT BACK, so that the next mutation starts from the product and
	# not from the last mutation.
	if [ -f "$backup/manifest" ]; then
		while IFS= read -r f; do
			[ -n "$f" ] || continue
			if [ -f "$backup/$f" ]; then
				cp -p "$backup/$f" "$tree/$f"
			else
				rm -f "$tree/$f"
			fi
		done <"$backup/manifest"
	fi
	rm -rf "$backup" "$mut_image"
done
# THE WORK GOES BACK WHEN THE MUTATIONS ARE DONE. The base image is 3.1 GB and
# the clone is 6 GB, and 28 GB of finished harness was still on the work disk a
# week later (measured: /mnt/WD/clayos-work/l1mutation). The reports, the logs
# and the console captures are what survive -- each one under 400 KB.
rm -f "$image"
rm -rf "$clone"
printf 'the base image and the clone are gone; the reports and the logs stay in %s\n' \
	"$work_root/l1mutation"
exit $rc
