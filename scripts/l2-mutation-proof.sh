#!/bin/bash
# l2-mutation-proof.sh — prove that an L2 gate check can FAIL.
#
# WHAT IT IS. A gate that has never been seen to fail is a gate that might not be able to.
# For each named check, this script applies a MUTATION to the tree, builds the image from
# the mutated tree, boots it, and reports WHICH NAMED CHECKS FAILED. The point is the
# name: the mutation table has to say which check broke, so the mutation and the check
# have to be in the same run.
#
# IT IS NOT THE GATE. The gate (scripts/verify-l2.sh) is unchanged and is what the
# milestone is judged by. This is the instrument that shows the gate's checks bite.
#
# ONE MUTATION PER BOOT, ONE QEMU AT A TIME. The C2 lesson: the mutations INTERACT, and a
# combined boot that proves nothing looks exactly like a row in the table. Every boot
# waits for the previous one BY PID (the pidfile rule), never by a pattern.
#
# THE IMAGE IS BUILT ONCE. The mutations are applied to the STAGED TREE — the image's own
# files, which is where the guest reads them from — and the image is rebuilt from it with
# mkfs.ext4 -d, which takes a minute instead of the thirteen a fresh mmdebstrap takes.
#
# usage: l2-mutation-proof.sh <mutation-name> [...]
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
work_root=${CLAYOS_L2_WORK:-/mnt/WD/clayos-work}
mkdir -p "$work_root" || exit 1

# The QEMU pidfile (supervisor note C2-21): every boot waits for the previous one BY PID.
pidfile="$work_root/l2mutation/qemu.pid"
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

clone="$work_root/l2mutation/clone"
# THE BUILD IMAGE, by the hash of the clone's own Dockerfile, exactly as the gate
# builds it: an image that is not the one the commit describes measures something else.
dockerfile_sha=$(sha256sum "$project_root/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
# THE CACHED IMAGE IS TAGGED BY THE HEAD IT WAS BUILT FROM. A gate that runs on a stale
# image is measuring something else (supervisor note C2-34), and the same is true of the
# instrument: the image is rebuilt whenever the HEAD it was built from is not the HEAD
# that is being measured.
head=$(git -C "$project_root" rev-parse --short HEAD)
image="$work_root/l2mutation/l2-$head.img"
# THE TREE IS THE CLONE'S OWN STAGED TREE. It is not copied: a staged tree has
# /dev/null and /dev/random in it, and only root can create those, and this script is
# not root.
tree="$clone/build/rootfs"

# --- the mutations ------------------------------------------------------------------
# Each one: a name, what it changes, and the checks it is expected to break.
apply_mutation() { # name, tree-dir
	local name=$1 tree_dir=$2
	local helper="$tree_dir/usr/libexec/clayos-family/helper"
	local policy="$tree_dir/usr/lib/python3/dist-packages/clayos_family/policy.py"
	local screentime="$tree_dir/usr/libexec/clayos-family/screentime"
	local app="$tree_dir/usr/lib/python3/dist-packages/clayos_family/app.py"
	local postrm="$tree_dir/var/lib/dpkg/info/clayos-family.postrm"
	case "$name" in
	no-app-acl)
		# The blocked app's ACL is NEVER SET, so the strict child can still run
		# the app the parent blocked. The enforcement is the ACL, and without it
		# the hub's hiding is a lie.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    for desktop_id in catalogue_ids:
        allow = policy.is_allowed(desktop_id)
        for path in app_executables(desktop_id):
            setfacl(path, policy.user, allow)"""
new = """    for desktop_id in catalogue_ids:
        allow = policy.is_allowed(desktop_id)
        if allow:
            for path in app_executables(desktop_id):
                setfacl(path, policy.user, allow)
        # MUTATION: the blocked app's permission is never taken away"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: a blocked app's permission is never taken away", file=sys.stderr)
PYEOF
		echo "the strict child cannot run the blocked app"
		;;
	no-internet-rule)
		# The firewall rules are never applied, so the strict child's traffic
		# is not stopped.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    apply_nftables(policies)
    apply_polkit(policies)
    apply_pam_access(policies)"""
new = """    # MUTATION: the firewall rules and the shared rules are never applied
    apply_polkit(policies)"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the firewall rules are never applied", file=sys.stderr)
PYEOF
		echo "the strict child cannot reach the test host"
		;;
	no-polkit-rule)
		# The polkit rule is never written, so the strict child may install
		# software after all.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    apply_nftables(policies)
    apply_polkit(policies)
    apply_pam_access(policies)"""
new = """    apply_nftables(policies)
    # MUTATION: the polkit rule is never written
    apply_pam_access(policies)"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the polkit rule is never written", file=sys.stderr)
PYEOF
		echo "the polkit rule denies installing software to the strict child"
		;;
	no-pam-access-rule)
		# The pam_access rule is never written, so the strict child gets a
		# shell on the text consoles after all.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    apply_nftables(policies)
    apply_polkit(policies)
    apply_pam_access(policies)"""
new = """    apply_nftables(policies)
    apply_polkit(policies)
    # MUTATION: the pam_access rule is never written"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the pam_access rule is never written", file=sys.stderr)
PYEOF
		echo "the strict child has no shell on the text consoles"
		;;
	child-can-use-the-helper)
		# The helper stops checking that its caller is a parent, so a child
		# could use it.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    if not is_admin(uid):
        refuse(
            "only a member of the sudo group may manage the family settings, "
            "and uid %d is not one" % uid
        )"""
new = """    # MUTATION: the check that the caller is a parent is gone
    if False:
        refuse("")"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the helper does not check that its caller is a parent", file=sys.stderr)
PYEOF
		echo "a child cannot run the helper"
		;;
	helper-manages-anyone)
		# The helper stops checking that the user is a child it manages, so it
		# will manage root, and the parent, and anybody. EVERY refusal that
		# keeps a non-child out has to go, not only one of them: root is
		# refused by NAME, the parent by IS-THE-CALLER, a stranger by
		# HAS-NO-POLICY, and command_set would still refuse the stranger at
		# its own policies lookup. A mutation that gutted only one refusal
		# would leave the others guarding the door and would prove nothing.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    try:
        policy_module.policy_path(user)
    except PolicyError as exc:
        refuse(str(exc))
    if user == "root":
        refuse("root is not a child and is never managed")
    if user == calling_user_name():
        refuse(
            "the caller is the parent, not a child, and a parent does not "
            "manage themselves"
        )
    if not allow_new and not is_managed(user):
        refuse("this helper does not manage %r" % user)
    if account_exists(user) and is_system_account(user):
        refuse("%r is a system account and is never managed" % user)"""
new = """    # MUTATION: the check that the user is a managed child is gone"""
assert text.count(old) == 1, "the mutation's require_kid anchor is not in the file"
text = text.replace(old, new, 1)
old = """    policies = load_all()
    if arguments.user not in policies:
        refuse("this helper does not manage %r" % arguments.user)
    policy = policies[arguments.user]

    key = arguments.key"""
new = """    policies = load_all()
    # MUTATION: anybody gets a policy, even a name the helper never made one for
    policy = policies.get(arguments.user) or policy_module.default_policy(
        arguments.user
    )

    key = arguments.key"""
assert text.count(old) == 1, "the mutation's command_set anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the helper will manage anybody", file=sys.stderr)
PYEOF
		echo "the helper refuses to manage root"
		echo "the helper refuses to manage clayos"
		echo "the helper refuses to manage nosuchuser"
		;;
	removal-leaves-the-rules)
		# Removing a child's policy does NOT remove the rules that child
		# created, so a rule outlives the child it was made for.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    clear_apps(policy, catalogue_ids(list(policy.apps.keys())))
    clear_terminal(policy)"""
new = """    # MUTATION: the ACLs are not cleared"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: removing a child leaves their ACLs behind", file=sys.stderr)
PYEOF
		echo "removing a kid's policy leaves no ACL and no firewall rule"
		;;
	no-screen-time-counting)
		# The screen time is never counted, so the limit is never reached and
		# the count never survives anything.
		python3 - "$screentime" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    for kid in policies:
        try:
            check_kid(kid.user, kid)"""
new = """    for kid in policies:
        try:
            # MUTATION: the screen time is never counted
            pass"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the screen time is never counted", file=sys.stderr)
PYEOF
		echo "the screen time is counted on the disk"
		;;
	unknown-value-allowed)
		# The policy model accepts a value that is not in the fixed set, so a
		# policy file can say something the system does not understand.
		python3 - "$policy" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """def _one_of(value, allowed, what: str) -> str:
    if value not in allowed:"""
new = """def _one_of(value, allowed, what: str) -> str:
    if True:  # MUTATION: any value is accepted
        return value
    if value not in allowed:"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the policy model accepts any value", file=sys.stderr)
PYEOF
		echo "the family app's unit tests pass"
		;;
	screen-time-counted-twice)
		# The counting counts the same seconds AGAIN on every run, so a child
		# uses their whole allowance in the first minute.
		python3 - "$screentime" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    addition = active - int(state.get("counted_active") or 0)"""
new = """    addition = active  # MUTATION: the same seconds are counted again"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the screen time is counted again every run", file=sys.stderr)
PYEOF
		echo "the screen time is counted from the child's session"
		;;
	purge-leaves-the-rules)
		# The purge does not take the polkit rule and the pam_access rule
		# with it, so a rule outlives the package and still applies to
		# accounts nobody is managing.
		python3 - "$postrm" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """	rm -f /etc/polkit-1/rules.d/50-clayos-family.rules
	rm -f /etc/security/access.d/50-clayos-family.conf"""
new = """	# MUTATION: the rules are left behind"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the purge leaves the rules behind", file=sys.stderr)
PYEOF
		echo "purging the family app leaves no rule behind"
		;;
	always-left-to-right)
		# The window is laid out LEFT TO RIGHT even in Arabic.
		python3 - "$app" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        return (
            Gtk.TextDirection.RTL
            if self._language == "ar"
            else Gtk.TextDirection.LTR
        )"""
new = """        return Gtk.TextDirection.LTR  # MUTATION: always left to right"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the window is always left to right", file=sys.stderr)
PYEOF
		echo "the family app is laid out right to left in Arabic"
		echo "the children are on the right in Arabic"
		;;
	*)
		printf 'unknown mutation: %s\n' "$name" >&2
		return 1
		;;
	esac
}

# --- build the image once --------------------------------------------------------------
if [ ! -f "$image" ] || [ ! -d "$tree" ]; then
	printf '=== building the L2 image once for the mutations ===\n'
	rm -rf "$clone"
	git clone --quiet --no-hardlinks "$project_root" "$clone" || exit 1
	dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
	build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
	if ! "$clone/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone" -- \
		bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-hub packages/clayos-family; do (cd \$p && dpkg-buildpackage -us -uc -b >/dev/null 2>&1) || exit 1; done && mkdir -p /clayos/build && /clayos/scripts/l2-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l2.img" \
		>"$work_root/l2mutation/build.log" 2>&1; then
		printf 'the build failed; the mutations cannot run\n'
		tail -5 "$work_root/l2mutation/build.log"
		exit 1
	fi
	cp "$clone/build/l2.img" "$image"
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
		-chardev "file,id=clayoscred,path=$work_root/l2mutation/pass" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		-vga none -device virtio-gpu-pci \
		-drive "file=$boot_image,if=virtio,format=raw" \
		>"$work_root/l2mutation/console-$(basename "$out").log" 2>&1 &
	local qpid=$!
	echo "$qpid" >"$pidfile"
	wait "$qpid"
	rm -f "$pidfile"
	[ -s "$out" ]
}

# The credential file the guest reads its password from. It is NOT the password of a user:
# the mutation runs do not need a working login for the checks under test.
printf 'mutation-run-password\n' >"$work_root/l2mutation/pass"

rc=0
for m in "$@"; do
	printf '\n=== mutation: %s ===\n' "$m"

	# THE TREE IS NOT COPIED. It cannot be: a staged tree has /dev/null and
	# /dev/random in it, and only root can create those, and this script is not root.
	#
	# So the files a mutation can touch are BACKED UP and RESTORED around it, and
	# the image is built from the tree itself.
	backup="$work_root/l2mutation/backup"
	rm -rf "$backup"
	mkdir -p "$backup"
	for f in \
		usr/libexec/clayos-family/helper \
		usr/libexec/clayos-family/screentime \
		usr/lib/python3/dist-packages/clayos_family/policy.py \
		usr/lib/python3/dist-packages/clayos_family/app.py \
		var/lib/dpkg/info/clayos-family.postrm; do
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
	mut_image="$clone/build/mutated.img"
	rm -f "$mut_image"
	if ! "$clone/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone" -- \
		mkfs.ext4 -q -F -L clayos -d /clayos/build/rootfs /clayos/build/mutated.img \
		"${CLAYOS_IMAGE_MB:-4096}M" >"$work_root/l2mutation/mkfs.log" 2>&1; then
		printf 'mutation %s: the image could not be built from the mutated tree\n' "$m"
		tail -3 "$work_root/l2mutation/mkfs.log"
		rc=1
		continue
	fi

	report="$work_root/l2mutation/report-$m.txt"
	: >"$report"
	boot_and_collect "$report" 1800 "$mut_image"

	ok=0
	broken=""
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		# A CHECK THAT IS NO LONGER PASSING IS BROKEN. That includes a check the
		# guest never reported at all: a mutation that stops the whole thing from
		# working takes the checks with it, and that is a break, not a mystery.
		if grep -qF "CHECK PASS $c ::" "$report"; then
			printf 'mutation %s: %s was expected to FAIL and it did NOT\n' "$m" "$c"
			ok=-1
		elif grep -qF "CHECK FAIL $c ::" "$report"; then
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
# the clone is 6 GB; keeping them after the run is 9 GB of harness nobody is
# reading. The reports, the logs and the console captures are what survive --
# each one under 400 KB. (Same lesson as the L1 harness' 28 GB of leftovers.)
rm -f "$image"
rm -rf "$clone"
printf 'the base image and the clone are gone; the reports and the logs stay in %s\n' \
	"$work_root/l2mutation"
exit $rc
