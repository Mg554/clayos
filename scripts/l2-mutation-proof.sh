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
		# THE TWO ACCOUNTS THAT ARE REFUSED BY THE HELPER'S OWN JUDGEMENT
		# about who is a child: root (by name) and the parent (because the
		# caller is the parent and not a child). Both of them EXIST, so
		# nothing but the helper's own check stands between the mutation
		# and a helper that manages them.
		echo "the helper refuses to manage root"
		echo "the helper refuses to manage clayos"
		# NOT "nosuchuser", and NOT "clayos-notakid": a name that is not
		# a user at all is still refused when the helper's own check is
		# gone, because setfacl cannot put a name that does not exist
		# into an ACL (measured: "the ACL on /bin/true could not be
		# set: setfacl: Option -m: Invalid argument near character 3"),
		# and the exit status says it refused. That is defence in depth
		# and not the helper's judgement, so it is not what this
		# mutation is asked to break.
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
		echo "the family app's unit tests pass"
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
	purge-deletes-the-children)
		# The purge deletes the children's ACCOUNTS with the rules, so a
		# package removal is a decision about the children after all: an
		# account that existed before the app exists no longer.
		python3 - "$postrm" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """	rm -f /etc/polkit-1/rules.d/50-clayos-family.rules
	rm -f /etc/security/access.d/50-clayos-family.conf
	if [ -f /etc/pam.d/login ]; then"""
new = """	rm -f /etc/polkit-1/rules.d/50-clayos-family.rules
	rm -f /etc/security/access.d/50-clayos-family.conf
	# MUTATION: the purge takes the children's accounts with it
	userdel -r clayos-strict 2>/dev/null || true
	userdel -r clayos-permissive 2>/dev/null || true
	if [ -f /etc/pam.d/login ]; then"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the purge deletes the children's accounts", file=sys.stderr)
PYEOF
		echo "the children survive the purge of the app"
		;;
	the-cli-cannot-create-the-children)
		# The command line stops knowing the word `add`, so a child cannot
		# be created the way a parent creates one: through the app's own
		# command line, with a password on the standard input.
		local cli="$tree_dir/usr/bin/clayos-family"
		python3 - "$cli" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    adder = sub.add_parser("add", help="create a kid's account and settings")"""
new = """    # MUTATION: the add command is gone from the command line
    adder = sub.add_parser(
        "add--gone", help="create a kid's account and settings"
    )"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the command line cannot create a child", file=sys.stderr)
PYEOF
		echo "the children were created through the command line"
		;;
	no-terminal-acl)
		# The terminal's PERMISSION is never taken away, so the strict
		# child can open a terminal emulator all the same.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        if allow:
            setfacl(path, policy.user, True)
        else:
            setfacl(path, policy.user, False)"""
new = """        if allow:
            setfacl(path, policy.user, True)
        else:
            pass  # MUTATION: the terminal's permission is never taken away"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: a terminal's permission is never taken away", file=sys.stderr)
PYEOF
		echo "the strict child cannot open the terminal"
		;;
	install-always-yes)
		# The polkit rule says YES to EVERY child, so the strict child may
		# install software all the same.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        if kid.software == "no":"""
new = """        if False:  # MUTATION: every child may install"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: every child may install software", file=sys.stderr)
PYEOF
		echo "the polkit rule denies installing software to the strict child"
		echo "the strict child may not install software"
		;;
	install-always-no)
		# The polkit rule says NO to EVERY child, so even the permissive
		# child may not install, for a reason that is not the parent's.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        if kid.software == "no":"""
new = """        if True:  # MUTATION: no child may install"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: no child may install software", file=sys.stderr)
PYEOF
		echo "the polkit rule denies installing software to the strict child"
		echo "the permissive child may install software"
		;;
	firewall-elements-without-commas)
		# The members of the firewall's set are written WITHOUT the comma
		# between them, which is what the product did before the mutation
		# internet-off-for-everybody found it: nft refuses the whole
		# ruleset ("unexpected number, expecting comma or '}'"), and a
		# refused ruleset is NO firewall at all -- so a child whose
		# internet is off reaches the internet, and so does everybody
		# else.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        lines.append("        elements = { %s }" % ", ".join(str(uid) for uid in off))"""
new = """        # MUTATION: the members of the set are not separated by commas
        lines.append("        elements = { %s }" % " ".join(str(uid) for uid in off))"""
assert text.count(old) == 1, "the mutation's off-set anchor is not in the file"
text = text.replace(old, new, 1)
old = """            "        elements = { %s }" % ", ".join(str(uid) for _u, uid in filtered)"""
new = """            # MUTATION: the members of the set are not separated by commas
            "        elements = { %s }" % " ".join(str(uid) for _u, uid in filtered)"""
assert text.count(old) == 1, "the mutation's filtered-set anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the firewall's set is written without commas", file=sys.stderr)
PYEOF
		# NOT the strict child's own check: with ONE child in the set the
		# elements line is "elements = { 1001 }", which nft reads fine,
		# and that child's traffic IS stopped. The case the missing comma
		# breaks is the one with TWO members -- and the check that
		# measures it is the one that turns a second child off.
		echo "two children with the internet off are both stopped"
		;;
	internet-off-for-everybody)
		# The firewall puts EVERY child on the internet-off list, so the
		# permissive child's traffic is stopped too, for a reason that is
		# not the parent's choice.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    off = [
        uid_of(user)
        for user in sorted(policies)
        if policies[user].internet == "off"
    ]"""
new = """    off = [
        uid_of(user)
        for user in sorted(policies)
        if True  # MUTATION: the off list takes everybody in
    ]"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: every child is on the internet-off list", file=sys.stderr)
PYEOF
		echo "the permissive child can reach the test host"
		;;
	ai-never-set)
		# An AI setting is never STORED, so what the parent set is not
		# what the parent reads back.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    elif key == "ai":
        policy.ai = policy_module.validate_ai(value)"""
new = """    elif key == "ai":
        pass  # MUTATION: an AI setting is never stored"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: an AI setting is never stored", file=sys.stderr)
PYEOF
		echo "the AI setting round-trips"
		;;
	kid-in-sudo)
		# The HELPER puts the child INTO the administrator groups, the way
		# a reckless creator would: a child who is in sudo is a child who
		# is an administrator.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """                ["gpasswd", "-d", user, group_name], capture_output=True, check=False"""
new = """                ["gpasswd", "-a", user, group_name], capture_output=True, check=False"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: a child is added to the administrator groups", file=sys.stderr)
PYEOF
		echo "a child is not in the sudo or adm group"
		echo "the other child is not in the sudo or adm group"
		;;
	dump-is-world-readable)
		# The layout dump is WRITTEN 0644, so the parent's view of the
		# children is readable by every account on the machine for as
		# long as it exists.
		python3 - "$app" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """            handle = os.open(
                temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600
            )"""
new = """            handle = os.open(
                temporary,
                os.O_CREAT | os.O_EXCL | os.O_WRONLY,
                0o666,  # MUTATION: the dump is created readable by everybody
            )"""
assert text.count(old) == 1, "the mutation's anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the layout dump is created world-readable", file=sys.stderr)
PYEOF
		echo "the family app's layout dump is private"
		;;
	filtered-ignores-resolver)
		# The parent's resolver is validated and then never used: the
		# rules go back to the OLD `redirect to :53`, which sends the
		# child's port-53 packets to THIS machine's port 53 instead of
		# to the address the parent chose. 127.0.0.1:53 is deliberately
		# EMPTY in the test guest (the parent's resolver sim sits on
		# 127.0.0.9), so the wrong rule measures as a wrong answer.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = '            "        meta skuid %d %s dport 53 counter dnat %s "'
new = '            "        meta skuid %d %s dport 53 counter redirect to :53 "'
assert text.count(old) == 1, "the mutation's dnat anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the filtered rules ignore the resolver (redirect to :53)", file=sys.stderr)
PYEOF
		echo "the filtered child's udp dns reaches the parent's resolver"
		echo "the filtered child's tcp dns reaches the parent's resolver"
		;;
	filtered-udp-only)
		# DNS over TCP to another server goes right through: only the udp
		# dnat rule survives (the `dig +tcp` hole the review found).
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = '        for dport_proto in ("udp", "tcp"):'
new = '        for dport_proto in ("udp",):  # MUTATION: the tcp dnat rule is never written'
assert text.count(old) == 1, "the mutation's proto-loop anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the filtered rules have no tcp dnat", file=sys.stderr)
PYEOF
		echo "the filtered child's tcp dns reaches the parent's resolver"
		;;
	purge-leaves-nft-table)
		# The helper's release-all deletes the nftables table; neutered, the
		# table outlives the package: enforcement nobody can turn off,
		# because the manager is gone. The anchor is the helper's own
		# delete call, in ONE place that knows what it made.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = '''        deleted = subprocess.run(
            ["nft", "delete", "table", "inet", NFT_TABLE],'''
new = '''        deleted = subprocess.run(
            ["true"],  # MUTATION: the table is never deleted'''
assert text.count(old) == 1, "the mutation's nft anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: release-all never deletes the nftables table", file=sys.stderr)
PYEOF
		echo "purging the family app leaves no rule behind"
		;;
	purge-leaves-acls)
		# The children's ACL entries outlive the package too: a child's
		# executables stay locked with no one able to unlock them. The
		# release-all loop that clears them is neutered, in the helper.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = '''        for desktop_id in catalogue_ids(list(policy.apps.keys())):
            for path in app_executables(desktop_id):
                clear_acl(path, user)
        for path in installed_terminals():
            clear_acl(path, user)'''
new = '''        # MUTATION: the children's ACL entries are never cleared
        for path in ():
            clear_acl(path, user)'''
assert text.count(old) == 1, "the mutation's acl anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: release-all never clears the ACL entries", file=sys.stderr)
PYEOF
		echo "purging the family app leaves no acl on any executable"
		;;
	helper-trusts-pkexec-uid)
		# The helper believes PKEXEC_UID without checking that it is
		# running as root: a child who runs the helper by hand gets to
		# name the account whose authorization "happened" -- the parent's
		# uid, or 0.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """    if os.geteuid() != 0:
        refuse(
            "only the root account runs this helper: run it through "
            "clayos-family, which uses pkexec (this process is uid %d)" % os.geteuid()
        )"""
new = """    # MUTATION: PKEXEC_UID is believed, whoever typed it"""
assert text.count(old) == 1, "the mutation's euid anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the helper trusts PKEXEC_UID from anyone", file=sys.stderr)
PYEOF
		echo "a child's stolen PKEXEC_UID is not trusted"
		;;
	app-id-unchecked)
		# Any desktop id is stored: an id with a slash, a walk-up, a NUL
		# or a hidden-file dot in it gets past the door that L1's
		# catalogue keeps.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = """        if not plain_desktop_id(desktop_id):
            refuse(
                "an app's desktop id must be a plain file name, not %r: "
                "the id is joined to the applications directory and used "
                "as a file name" % value
            )"""
new = """        # MUTATION: any desktop id is stored"""
assert text.count(old) == 1, "the mutation's app-id anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the app id is not checked", file=sys.stderr)
PYEOF
		echo "an app id that is not a plain file name is refused"
		;;
	nft-ruleset-syntax)
		# nfproto WITHOUT its meta prefix -- the exact bug the gate
		# measured in note 7's second whole-ruleset refusal: nft refuses
		# the WHOLE file ("no symbol type information"), a refused
		# ruleset is NO firewall, and every internet rule disappears.
		# The build-time unit test (test_nft_ruleset.py) exists exactly
		# to find this in seconds, so the proof of THIS mutation is the
		# unit test failing, not an hour in QEMU.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = '''                    "        meta skuid %d meta nfproto %s %s dport 53 counter drop "'''
new = '''                    "        meta skuid %d nfproto %s %s dport 53 counter drop "  # MUTATION: nfproto without meta'''
assert text.count(old) == 1, "the mutation's nfproto anchor is not in the file"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the nfproto drop is written without meta", file=sys.stderr)
PYEOF
		echo "the family app's unit tests pass"
		;;
	no-reapply-at-boot)
		# THE BOOT DOES NOT RE-APPLY THE POLICIES. The unit
		# clayos-family.service (note 8, the f57b330 fix) is the only thing
		# that loads the netfilter table again after a reboot; without it
		# the rebooted guest has NO table inet clayos_family at all, and
		# the rules that are true on the disk -- internet off for the
		# strict child -- are true NOWHERE at runtime. The mutation is the
		# shipped unit file, deleted from the staged rootfs: the enable
		# symlink under etc/systemd/system/multi-user.target.wants stays
		# behind and dangles, systemd loads nothing, and the reboot's
		# firewall is exactly the firewall that was never built.
		rm -f "$tree/usr/lib/systemd/system/clayos-family.service"
		printf 'MUTATION: the boot re-apply unit is gone\n' >&2
		echo "the strict child is still offline after the reboot"
		;;
	family-tryexec-dropped)
		# The helper takes the FIRST Exec word and NOTHING ELSE: the L3
		# defect (Freebuff review #1), restored in full. Thonny's entry has
		# Exec=/usr/libexec/clayos-learn-apps/thonny-first-run and
		# TryExec=/usr/bin/thonny, so the deny ACL lands on the wrapper and
		# the real program stays executable for a blocked child. The whole
		# function is put back to the first-Exec-word version, which is what
		# "dropped" means; a mutation that only edited one line of the fix
		# would prove one line and not the TryExec half. The anchor is the
		# function itself, so the mutation is not tied to how the fix is
		# written inside it.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = text.index("def app_executables(")
end = text.index("\ndef ", start + 1)
body = text[start:end]
if "TryExec" not in body:
    sys.exit("the mutation's target no longer mentions TryExec; nothing to drop")
replacement = '''def app_executables(desktop_id: str) -> List[str]:
    """MUTATION: the L3 defect -- only the first Exec word is returned.

    The TryExec half of the fix is gone, so the real program a wrapper
    launches is never locked down.
    """
    path = os.path.join("/usr/share/applications", desktop_id)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if not line.startswith("Exec="):
                    continue
                command = line[len("Exec="):].strip()
                if not command:
                    return []
                parts = command.split()
                if not parts:
                    return []
                program = parts[0]
                if program.startswith("/"):
                    return [program] if os.path.exists(program) else []
                found = shutil.which(program)
                return [found] if found else []
    except OSError:
        return []
    return []
'''
open(path, "w", encoding="utf-8").write(text[:start] + replacement + text[end:])
print("MUTATION: app_executables returns only the first Exec word (TryExec dropped)", file=sys.stderr)
PYEOF
		echo "the family app's unit tests pass"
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
	if ! "$clone/scripts/in-build-env.sh" --root --net-admin --image "$build_image" --repo "$clone" -- \
		bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-apps packages/clayos-learn-hub packages/clayos-family; do (cd \$p && dpkg-buildpackage -us -uc -b >/dev/null 2>&1) || exit 1; done && mkdir -p /clayos/build && /clayos/scripts/l2-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/l2.img" \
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
		-chardev "file,id=clayoscred,path=/dev/null,input-path=$work_root/l2mutation/pass" \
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
# A fresh random password per run, readable by its owner only: a fixed one
# sat in the repository. It never reaches a log, ps or a commit.
(umask 077; tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24 >"$work_root/l2mutation/pass"; echo >>"$work_root/l2mutation/pass")

# THE CHECK THE HOST RUNS ITSELF. The gate's unit tests are HOST checks -- the
# policy model's fixed sets and the counter's arithmetic -- and no boot can
# measure them. For a mutation that only the tests can see, the tests are run
# against the MUTATED tree in the build container, and the check "fails" when
# the tests fail.
host_check_failed() { # check-name
	case "$1" in
	"the family app's unit tests pass")
		# The mutated files are in the STAGED TREE; the tests are in the clone,
		# which is the bind mount, so the mutated tree and the tests meet in
		# the container. The screen-time loader looks for its program in the
		# PACKAGE TREE (there is no /usr/libexec in a container), so the
		# mutated tree is copied OVER the package tree first, and the
		# originals are put back after. The result's LAST word decides.
		local out pkg
		pkg="$clone/packages/clayos-family"
		cp -a "$pkg/usr/libexec/clayos-family/screentime" \
			"$tree/usr/libexec/clayos-family/backup-screentime"
		cp -a "$pkg/usr/lib/python3/dist-packages/clayos_family/policy.py" \
			"$tree/usr/lib/python3/dist-packages/clayos_family/backup-policy.py"
		cp -a "$tree/usr/libexec/clayos-family/." "$pkg/usr/libexec/clayos-family/"
		cp -a "$tree/usr/lib/python3/dist-packages/clayos_family/." \
			"$pkg/usr/lib/python3/dist-packages/clayos_family/"
		out=$("$clone/scripts/in-build-env.sh" --root --net-admin --image "$build_image" \
			--repo "$clone" -- bash -c \
			"cd /clayos/packages/clayos-family && PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=/clayos/packages/clayos-family/usr/lib/python3/dist-packages python3 -m unittest discover -s usr/share/clayos-family/tests -t usr/share/clayos-family/tests" \
			2>&1 | tail -1)
		printf '  the host says: %s\n' "$out"
		mv "$tree/usr/libexec/clayos-family/backup-screentime" \
			"$pkg/usr/libexec/clayos-family/screentime"
		mv "$tree/usr/lib/python3/dist-packages/clayos_family/backup-policy.py" \
			"$pkg/usr/lib/python3/dist-packages/clayos_family/policy.py"
		case "$out" in
		FAILED*|ERROR*) return 0 ;;
		*) return 1 ;;
		esac
		;;
	*)
		printf 'unknown check name: %s\n' "$1" >&2
		return 1
		;;
	esac
}

rc=0
for m in "$@"; do
	printf '\n=== mutation: %s ===\n' "$m"
	case "$m" in
	unknown-value-allowed|screen-time-counted-twice|nft-ruleset-syntax|family-tryexec-dropped) host_only=1 ;;
	*) host_only=0 ;;
	esac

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
		usr/bin/clayos-family \
		usr/lib/systemd/system/clayos-family.service \
		etc/systemd/system/multi-user.target.wants/clayos-family.service \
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

	# A HOST-ONLY MUTATION needs no boot: what it changes is measurable by
	# the gate's own host-side checks, and a boot would measure nothing.
	if [ "$host_only" -eq 1 ]; then
		ok=0
		broken=""
		while IFS= read -r c; do
			[ -n "$c" ] || continue
			if host_check_failed "$c"; then
				broken="$broken $c (in the build container)"
				ok=$((ok + 1))
			else
				printf 'mutation %s: %s was expected to FAIL on the host and it did NOT\n' "$m" "$c"
				ok=-1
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
	else
		# THE IMAGE IS BUILT IN THE BUILD CONTAINER, because mkfs.ext4 is not on the
		# host: the host has no e2fsprogs, and the tool is the project's toolchain.
		mut_image="$clone/build/mutated.img"
		# The rebuilt image is the size of the tree it mutates, by the ONE rule
		# in scripts/clayos-image-size.sh (the builder's own rule).
		mb=$("$clone/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone" -- \
			/clayos/scripts/clayos-image-size.sh /clayos/build/rootfs 2>/dev/null | tail -n 1)
		mb=${mb:-8192}
		rm -f "$mut_image"
		if ! "$clone/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone" -- \
			mkfs.ext4 -q -F -L clayos -d /clayos/build/rootfs /clayos/build/mutated.img \
			"${mb}M" >"$work_root/l2mutation/mkfs.log" 2>&1; then
			printf 'mutation %s: the image could not be built from the mutated tree\n' "$m"
			tail -3 "$work_root/l2mutation/mkfs.log"
			rc=1
			continue
		fi

		report="$work_root/l2mutation/report-$m.txt"
		report2="$work_root/l2mutation/report-$m-2.txt"
		: >"$report"
		: >"$report2"
		# TWO BOOTS, ON THE SAME DISK: the second one is the second PHASE of
		# the self-test, and the checks that live there -- the rebooted count
		# and everything about the purge -- cannot be measured by one boot. A
		# mutation that is only run once would prove nothing about them.
		boot_and_collect "$report" 1800 "$mut_image"
		boot_and_collect "$report2" 1800 "$mut_image"

		ok=0
		broken=""
		while IFS= read -r c; do
			[ -n "$c" ] || continue
			# A CHECK THAT IS NO LONGER PASSING IS BROKEN. That includes a check the
			# guest never reported at all: a mutation that stops the whole thing
			# from working takes the checks with it, and that is a break, not a
			# mystery. A check is broken if it failed in EITHER boot: the check
			# may be a first-boot check or a second-boot check.
			if grep -qF "CHECK PASS $c ::" "$report" || grep -qF "CHECK PASS $c ::" "$report2"; then
				printf 'mutation %s: %s was expected to FAIL and it did NOT\n' "$m" "$c"
				ok=-1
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
			"$(cat "$report" "$report2" | grep -E '^CHECK FAIL ' | sed -E 's/^CHECK FAIL (.*) ::.*/\1/' | sort -u | grep -v -x -F -f <(printf '%s\n' "$expected") | tr '\n' ',')"
		rm -f "$mut_image"
	fi
	# THE TREE IS PUT BACK, so that the next mutation starts from the product and
	# not from the last mutation.
	if [ -f "$backup/manifest" ]; then
		while IFS= read -r f; do
			[ -n "$f" ] || continue
			if [ -f "$backup/$f" ]; then
				# cp -a, not cp -p: the backup holds the .service ENABLE
				# SYMLINK as a symlink, and -p would have copied its target's
				# content through it into a regular file. (The manifest lists
				# the unit file BEFORE the link, so the link's target is back
				# before the link is restored.)
				cp -a "$backup/$f" "$tree/$f"
			else
				rm -f "$tree/$f"
			fi
		done <"$backup/manifest"
	fi
	if [ -n "${mut_image:-}" ]; then
		rm -f "$mut_image"
	fi
	rm -rf "$backup"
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
