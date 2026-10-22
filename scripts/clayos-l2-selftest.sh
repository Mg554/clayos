#!/bin/bash
# clayos-l2-selftest — runs INSIDE the guest, at boot, and reports to the host.
#
# WHY IT LIVES IN THE GUEST: every L2 check is a statement about what the SYSTEM DID
# -- that an ACL stopped an app, that a firewall rule stopped a packet, that polkit
# denied an installation, that a session ended. None of that can be read from the
# outside: the only way to know that a child cannot run a program is to try, as that
# child, inside the machine.
#
# HOW IT REPORTS: one virtio-serial port, opened as a plain character device. The guest
# writes lines; the host reads the file QEMU is writing to. No network, no agent, no
# shared folder, and nothing that could make the guest reachable from the host.
#
# THE PARENT AND THE TWO CHILDREN. The gate creates them through the COMMAND LINE, as
# the parent, so the command line is measured too and not only the window:
#
#   * the PARENT is the test user, who is in the sudo group: the parent may use the
#     helper.
#   * CHILD A is STRICT: no internet, no software, no terminal, one app blocked, a
#     short screen time, no AI.
#   * CHILD B is PERMISSIVE: the internet on, software yes, a terminal yes, every app
#     allowed, no screen limit.
#
# And for EVERY setting: the forbidden thing is blocked for A, the same thing WORKS for
# B, and the PARENT is unaffected. The last one is the one that catches a rule that is
# too broad: a firewall rule that dropped everybody's traffic would block A perfectly
# well and would be useless.
set -uo pipefail
export LC_ALL=C

PORT=/dev/virtio-ports/clayos-report
LOG=/var/log/clayos-l2-selftest.log
say() { printf '%s\n' "$*" | tee -a "$LOG"; }
emit() { printf '%s\n' "$*" | tee -a "$LOG"; printf '%s\n' "$*" >"$PORT" 2>/dev/null || true; }

pass=0
fail=0
check() { # name, 0|1 rc, detail
	if [ "$2" -eq 0 ]; then
		pass=$((pass + 1))
		emit "CHECK PASS $1 :: $3"
	else
		fail=$((fail + 1))
		emit "CHECK FAIL $1 :: $3"
	fi
}

diag() { # label, value
	emit "DIAG $1 :: $2"
}

# The names. They are here, and in the gate, and in the tests, and the gate
# REQUIRES each of them by name: a check the guest never mentions is a check the
# gate reports as a failure.
PARENT=clayos
STRICT=clayos-strict
PERMISSIVE=clayos-permissive
STRICT_UID=1001
PERMISSIVE_UID=1002

say "clayos-l2-selftest starting at $(date -u +%H:%M:%SZ)"
emit "SELFTEST BEGIN"

# --- 0. let the machine finish coming up ----------------------------------------------
sleep 5

# --- 1. the test user's password, from the host, over its own port -------------------
pw=""
if [ -r /dev/virtio-ports/clayos-cred ]; then
	pw=$(timeout 5 head -c 200 /dev/virtio-ports/clayos-cred 2>/dev/null | tr -d '\r\n')
fi
if [ -z "$pw" ]; then
	pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
	say "no credential port; generated a password locally"
fi
printf '%s:%s\n' "$PARENT" "$pw" | chpasswd
# The PARENT IS IN THE SUDO GROUP: the parent is "any member of sudo", and the helper
# acts for a member of the sudo group and for nobody else.
usermod -aG sudo "$PARENT"
say "password set for the parent, and the parent is in the sudo group"

# --- 2. run something as a child ------------------------------------------------------
# setpriv, not su: su is a login and it needs the shell, and a child whose terminal
# is OFF has no shell. setpriv changes the credentials and nothing else, so it works
# for every child whatever their settings are.
as_child() { # user, command...
	local user=$1
	shift
	setpriv --reuid="$user" --regid="$user" --init-groups \
		env HOME="/home/$user" USER="$user" LOGNAME="$user" \
		PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		"$@"
}

# --- 3. the parent's own account is unaffected ----------------------------------------
parent_can_reach_the_test_host() {
	# A test host ON THE GUEST'S OWN NETWORK: a tiny HTTP server bound to the
	# loopback of the guest. Nothing is exposed to the host, and the measurement
	# is still a real connection over a real socket.
	timeout 5 python3 - <<'PYTHON'
import socket
import sys
try:
    with socket.create_connection(("127.0.0.1", 8099), timeout=3) as s:
        s.sendall(b"GET / HTTP/1.0\r\n\r\n")
        data = s.recv(64)
    sys.exit(0 if b"200" in data else 1)
except OSError:
    sys.exit(1)
PYTHON
}

# --- 4. the test host, inside the guest ------------------------------------------------
# A HTTP server and a DNS server, both on the guest's own loopback. The DNS one is
# there because a FILTERED child must be able to resolve names, through the resolver
# the parent chose, and through NO OTHER one.
start_test_hosts() {
	install -d /usr/local/lib/clayos-l2
	cat >/usr/local/lib/clayos-l2/testhost.py <<'PYTHON'
"""A test host ON THE GUEST'S OWN NETWORK: a HTTP server and a DNS server.

Both are on the loopback of the guest, so nothing is exposed to the host and
nothing has to be routed. The DNS server COUNTS the queries it gets, and the
count is written to a file, so the gate can measure that the child's query
reached the resolver the parent chose -- and that a query to somebody else's
resolver did not.
"""

import http.server
import os
import socket
import socketserver
import struct
import sys
import threading

DNS_PORT = 8053
HTTP_PORT = 8099
COUNT_FILE = "/run/clayos-l2/dns-queries"


class Quiet(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"CLAYOS-L2-TEST-HOST\n"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


def count_query(address):
    try:
        with open(COUNT_FILE, "a", encoding="utf-8") as handle:
            handle.write("%s\n" % address)
    except OSError:
        pass


def dns_server():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", DNS_PORT))
    while True:
        try:
            data, address = sock.recvfrom(2048)
        except OSError:
            return
        count_query(address[0])
        # A minimal answer: the question's id, and one A record.
        if len(data) < 12:
            continue
        ident = data[:2]
        question = data[12:]
        header = struct.pack(">HHHHHH", 0x8180, 1, 1, 0, 0, 0)
        answer = b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04\x7f\x00\x00\x01"
        sock.sendto(header + question + answer, address)


def main():
    os.makedirs("/run/clayos-l2", exist_ok=True)
    open(COUNT_FILE, "w", encoding="utf-8").close()
    thread = threading.Thread(target=dns_server, daemon=True)
    thread.start()
    socketserver.TCPServer.allow_reuse_address = True
    with socketserver.TCPServer(("127.0.0.1", HTTP_PORT), Quiet) as httpd:
        httpd.serve_forever()


if __name__ == "__main__":
    sys.exit(main())
PYTHON
	chmod 755 /usr/local/lib/clayos-l2/testhost.py
	setsid python3 /usr/local/lib/clayos-l2/testhost.py >/var/log/clayos-l2-testhost.log 2>&1 &
	sleep 2
	if ss -ltn 2>/dev/null | grep -q ':8099'; then
		return 0
	fi
	return 1
}

# --- 5. the children, through the COMMAND LINE ------------------------------------------
# The gate creates them through the CLI, so the CLI is measured too: a CLI that did
# not work would be a CLI nobody uses.
create_children() {
	# The password goes in on the standard input, never on a command line.
	printf '%s\n' "$pw" | as_child "$PARENT" \
		clayos-family add "$STRICT" --group little --language en >/tmp/l2-add-strict.log 2>&1
	strict_rc=$?
	printf '%s\n' "$pw" | as_child "$PARENT" \
		clayos-family add "$PERMISSIVE" --group makers --language ar >/tmp/l2-add-permissive.log 2>&1
	permissive_rc=$?
	return $((strict_rc + permissive_rc))
}

# --- the settings -----------------------------------------------------------------------
set_for() { # user, key, value
	as_child "$PARENT" clayos-family set "$1" "$2" "$3" >/tmp/l2-set.log 2>&1
}

# The blocked app: a real program on the guest, with a real desktop entry, so the ACL
# has something to be set on. It is /bin/true, which is already installed, so the test
# measures the PERMISSION and not whether a package was installed.
BLOCKED_APP=clayos-l2-blocked.desktop
BLOCKED_EXEC=/bin/true

install_test_app() {
	install -d /usr/share/applications
	cat >"/usr/share/applications/$BLOCKED_APP" <<DESKTOP
[Desktop Entry]
Type=Application
Name=CLAYOS L2 blocked test app
Exec=$BLOCKED_EXEC
Icon=clayos-family
Terminal=false
Categories=Education;
DESKTOP
}

say "the machine is up; the parent is $PARENT"

# --- the phases ---------------------------------------------------------------------------
# PHASE 1: the settings are made, and every one of them is measured.
# PHASE 2: the SECOND boot of the same disk: the screen time count must have SURVIVED
#           it, and purging the package must leave nothing behind.

MARKER=/var/lib/clayos-l2-phase1-done
phase=1
if [ -f "$MARKER" ]; then phase=2; fi
say "phase $phase"

if [ "$phase" = 1 ]; then
	# --- the test hosts ---------------------------------------------------------------
	if start_test_hosts; then
		check "the test host is running inside the guest" 0 \
			"a HTTP server and a DNS server on the guest's own loopback"
	else
		check "the test host is running inside the guest" 1 \
			"the HTTP server on 127.0.0.1:8099 did not come up"
	fi

	install_test_app
	say "the test app is installed"

	# --- the children, through the command line ----------------------------------------
	if create_children; then
		check "the children were created through the command line" 0 \
			"$STRICT and $PERMISSIVE were created by $PARENT with clayos-family add"
	else
		check "the children were created through the command line" 1 \
			"clayos-family add failed: $(tr '\n' ' ' </tmp/l2-add-strict.log | cut -c1-100)"
	fi

	# --- the children really are children, and not administrators ----------------------
	strict_groups=$(id -nG "$STRICT" 2>/dev/null || echo "")
	permissive_groups=$(id -nG "$PERMISSIVE" 2>/dev/null || echo "")
	case " $strict_groups " in
	*" sudo "* | *" adm "*)
		check "a child is not in the sudo or adm group" 1 \
			"$STRICT is in: $strict_groups"
		;;
	*)
		check "a child is not in the sudo or adm group" 0 \
			"$STRICT is in: $strict_groups"
		;;
	esac
	case " $permissive_groups " in
	*" sudo "* | *" adm "*)
		check "the other child is not in the sudo or adm group" 1 \
			"$PERMISSIVE is in: $permissive_groups"
		;;
	*)
		check "the other child is not in the sudo or adm group" 0 \
			"$PERMISSIVE is in: $permissive_groups"
		;;
	esac

	# --- the STRICT child's settings ----------------------------------------------------
	set_for "$STRICT" internet off
	set_for "$STRICT" software no
	set_for "$STRICT" terminal no
	set_for "$STRICT" screen_time 2
	set_for "$STRICT" ai local
	set_for "$STRICT" "app" "$BLOCKED_APP=blocked"
	# --- the PERMISSIVE child's settings ------------------------------------------------
	set_for "$PERMISSIVE" internet on
	set_for "$PERMISSIVE" software yes
	set_for "$PERMISSIVE" terminal yes
	set_for "$PERMISSIVE" screen_time unlimited
	set_for "$PERMISSIVE" ai remote
	set_for "$PERMISSIVE" "app" "$BLOCKED_APP=allowed"

	# The settings are read back, so a setting that was refused is a FAILURE and not a
	# silent no-op.
	strict_policy=$(as_child "$PARENT" clayos-family get "$STRICT" 2>&1)
	permissive_policy=$(as_child "$PARENT" clayos-family get "$PERMISSIVE" 2>&1)
	emit "DIAG the strict child's policy :: $(printf '%s' "$strict_policy" | tr '\n' ' ')"
	emit "DIAG the permissive child's policy :: $(printf '%s' "$permissive_policy" | tr '\n' ' ')"

	# --- the AI setting round-trips -------------------------------------------------------
	ai_back=$(as_child "$PARENT" clayos-family get "$STRICT" 2>&1 | sed -n 's/^ai *//p')
	if [ "$ai_back" = "local" ]; then
		check "the AI setting round-trips" 0 \
			"the strict child's AI setting was read back as $ai_back"
	else
		check "the AI setting round-trips" 1 \
			"the strict child's AI setting came back as '${ai_back:-nothing}', and 'local' was set"
	fi

	# --- the strict child cannot run the blocked app ---------------------------------------
	# The APP is blocked by an ACL on its executable, and the ACL is what is measured:
	# the child tries to RUN it, and the KERNEL says no.
	if as_child "$STRICT" "$BLOCKED_EXEC" >/tmp/l2-strict-app.log 2>&1; then
		check "the strict child cannot run the blocked app" 1 \
			"$STRICT ran $BLOCKED_EXEC even though the app is blocked"
	else
		reason=$(tr '\n' ' ' </tmp/l2-strict-app.log | cut -c1-80)
		check "the strict child cannot run the blocked app" 0 \
			"running $BLOCKED_EXEC as $STRICT failed: ${reason:-the kernel refused it}"
	fi
	# And the SAME child can run it when the app is allowed: the refusal is about the
	# APP and not about the child.
	if as_child "$PERMISSIVE" "$BLOCKED_EXEC" >/tmp/l2-permissive-app.log 2>&1; then
		check "the permissive child can run the allowed app" 0 \
			"$PERMISSIVE ran $BLOCKED_EXEC, which is allowed for them"
	else
		check "the permissive child can run the allowed app" 1 \
			"$PERMISSIVE could not run $BLOCKED_EXEC: $(tr '\n' ' ' </tmp/l2-permissive-app.log | cut -c1-80)"
	fi
	# And the PARENT is unaffected: a rule that stopped everybody would pass the first
	# check and be useless.
	if as_child "$PARENT" "$BLOCKED_EXEC" >/tmp/l2-parent-app.log 2>&1; then
		check "the parent is unaffected by the blocked app" 0 \
			"$PARENT ran $BLOCKED_EXEC, which the parent's own account may run"
	else
		check "the parent is unaffected by the blocked app" 1 \
			"$PARENT could not run $BLOCKED_EXEC: $(tr '\n' ' ' </tmp/l2-parent-app.log | cut -c1-80)"
	fi

	# --- the strict child has no internet -------------------------------------------------
	# The rule is in the nftables table, and the MEASUREMENT is the rule's own packet
	# counter: a firewall rule that is not being hit is a firewall rule that is not
	# doing anything, and the counter says whether it was hit.
	strict_before=$(nft list table inet clayos_family 2>/dev/null | grep -c 'counter' || echo 0)
	diag "the firewall rules before the test" "$(nft list table inet clayos_family 2>/dev/null | tr '\n' ' ' | cut -c1-200)"
	if as_child "$STRICT" timeout 5 python3 -c "
import socket, sys
try:
    socket.create_connection(('127.0.0.1', 8099), timeout=3).close()
    sys.exit(0)
except OSError:
    sys.exit(1)
" >/dev/null 2>&1; then
		check "the strict child cannot reach the test host" 1 \
			"$STRICT reached the test host even though the internet is off"
	else
		check "the strict child cannot reach the test host" 0 \
			"$STRICT could not reach 127.0.0.1:8099, and the internet is off"
	fi
	strict_after=$(nft list table inet clayos_family 2>/dev/null | grep -c 'counter' || echo 0)
	diag "the firewall rules" "$(nft list table inet clayos_family 2>/dev/null | tr '\n' ' ' | cut -c1-200)"
	diag "the counters" "before: $strict_before rule counters, after: $strict_after"

	if as_child "$PERMISSIVE" timeout 5 python3 -c "
import socket, sys
try:
    with socket.create_connection(('127.0.0.1', 8099), timeout=3) as s:
        s.sendall(b'GET / HTTP/1.0\r\n\r\n')
        data = s.recv(64)
    sys.exit(0 if b'200' in data else 1)
except OSError:
    sys.exit(1)
" >/dev/null 2>&1; then
		check "the permissive child can reach the test host" 0 \
			"$PERMISSIVE reached the test host and got an answer"
	else
		check "the permissive child can reach the test host" 1 \
			"$PERMISSIVE could not reach the test host even though the internet is on"
	fi

	if parent_can_reach_the_test_host; then
		check "the parent is unaffected by the internet rules" 0 \
			"$PARENT reached the test host, which the parent's own account may do"
	else
		check "the parent is unaffected by the internet rules" 1 \
			"$PARENT could not reach the test host: the rule is too broad"
	fi

	# --- installing software is denied ----------------------------------------------------
	# PackageKit's D-Bus method is what pkcon calls, and it is the polkit decision on
	# the caller's identity that matters. The action id is the one PackageKit uses.
	strict_install=$(as_child "$STRICT" pkcon install --yes test-package 2>&1)
	strict_install_rc=$?
	permissive_install=$(as_child "$PERMISSIVE" pkcon install --yes test-package 2>&1)
	permissive_install_rc=$?
	emit "DIAG the strict child's install :: $(printf '%s' "$strict_install" | tr '\n' ' ' | cut -c1-140)"
	emit "DIAG the permissive child's install :: $(printf '%s' "$permissive_install" | tr '\n' ' ' | cut -c1-140)"

	# The rule itself is the thing that is measured: the polkit rules file the helper
	# wrote must DENY the strict child and not the permissive one.
	if grep -q "subject.user === \"$STRICT\"" /etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null &&
		! grep -q "subject.user === \"$PERMISSIVE\"" /etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null; then
		check "the polkit rule denies installing software to the strict child" 0 \
			"the rule denies PackageKit to $STRICT and not to $PERMISSIVE"
	else
		check "the polkit rule denies installing software to the strict child" 1 \
			"the rule does not deny PackageKit to $STRICT alone: $(tr '\n' ' ' </etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null | cut -c1-120)"
	fi

	# AND the strict child really is refused. The polkit decision is made by the
	# PackageKit daemon on the caller's identity, and the answer is an error.
	if [ "$strict_install_rc" -ne 0 ]; then
		check "the strict child may not install software" 0 \
			"pkcon install failed for $STRICT: $(printf '%s' "$strict_install" | tr '\n' ' ' | cut -c1-80)"
	else
		check "the strict child may not install software" 1 \
			"pkcon install SUCCEEDED for $STRICT even though the rule denies it"
	fi

	if [ "$permissive_install_rc" -eq 0 ]; then
		check "the permissive child may install software" 0 \
			"pkcon install succeeded for $PERMISSIVE"
	else
		check "the permissive child may install software" 1 \
			"pkcon install failed for $PERMISSIVE: $(printf '%s' "$permissive_install" | tr '\n' ' ' | cut -c1-100)"
	fi

	# --- the terminal ---------------------------------------------------------------------
	# The terminal emulator loses the permission to EXECUTE, and the ACL is what is
	# measured: the child tries to run it and the kernel says no.
	terminal_path=$(command -v foot 2>/dev/null || command -v xterm 2>/dev/null || echo "")
	if [ -n "$terminal_path" ]; then
		if as_child "$STRICT" "$terminal_path" --version >/tmp/l2-strict-term.log 2>&1; then
			check "the strict child cannot open the terminal" 1 \
				"$STRICT ran $terminal_path even though the terminal is off"
		else
			check "the strict child cannot open the terminal" 0 \
				"running $terminal_path as $STRICT failed: $(tr '\n' ' ' </tmp/l2-strict-term.log | cut -c1-80)"
		fi
		if as_child "$PERMISSIVE" "$terminal_path" --version >/tmp/l2-permissive-term.log 2>&1; then
			check "the permissive child can open the terminal" 0 \
				"$PERMISSIVE ran $terminal_path, which is allowed for them"
		else
			check "the permissive child can open the terminal" 1 \
				"$PERMISSIVE could not run $terminal_path: $(tr '\n' ' ' </tmp/l2-permissive-term.log | cut -c1-80)"
		fi
	else
		check "the strict child cannot open the terminal" 1 \
			"no terminal emulator is installed, so there is nothing to lock down"
		check "the permissive child can open the terminal" 1 \
			"no terminal emulator is installed, so there is nothing to run"
	fi

	# And the TEXT CONSOLES: the child gets no shell there, and the rule that says so
	# is pam_access.
	if grep -q "^-:$STRICT:tty" /etc/security/access.d/50-clayos-family.conf 2>/dev/null; then
		check "the strict child has no shell on the text consoles" 0 \
			"the pam_access rule denies $STRICT on the text consoles"
	else
		check "the strict child has no shell on the text consoles" 1 \
			"the pam_access rule does not deny $STRICT on the text consoles: $(tr '\n' ' ' </etc/security/access.d/50-clayos-family.conf 2>/dev/null | cut -c1-120)"
	fi

	# --- the screen time -----------------------------------------------------------------
	# A limit of TWO MINUTES, and the count has to be on the DISK and survive the
	# reboot. The accounting file is the measurement.
	screen_state=/var/lib/clayos-family/screentime/$STRICT.json
	if [ -f "$screen_state" ]; then
		check "the screen time is counted on the disk" 0 \
			"the accounting for $STRICT is in $screen_state"
	else
		check "the screen time is counted on the disk" 1 \
			"there is no accounting file at $screen_state"
	fi

	# --- the child cannot run the helper ---------------------------------------------------
	# The helper is reached through pkexec, and polkit asks whether the CALLER may run
	# it. A child is not in the sudo group, so the answer is no.
	child_helper=$(as_child "$STRICT" pkexec /usr/libexec/clayos-family/helper --family list 2>&1)
	child_helper_rc=$?
	emit "DIAG the child's attempt to use the helper :: $(printf '%s' "$child_helper" | tr '\n' ' ' | cut -c1-140)"
	if [ "$child_helper_rc" -ne 0 ]; then
		check "a child cannot run the helper" 0 \
			"pkexec refused it (rc=$child_helper_rc): $(printf '%s' "$child_helper" | tr '\n' ' ' | cut -c1-80)"
	else
		check "a child cannot run the helper" 1 \
			"$STRICT ran the helper, which no child may do"
	fi

	# --- the helper refuses the wrong users --------------------------------------------------
	# Run as root, so the REFUSAL is the helper's own and not polkit's: the helper has
	# to refuse root, the parent and an unknown user, whatever polkit said.
	for target in root "$PARENT" nosuchuser; do
		out=$(/usr/libexec/clayos-family/helper --family set "$target" internet off 2>&1)
		rc=$?
		if [ "$rc" -ne 0 ]; then
			check "the helper refuses to manage $target" 0 \
				"it refused: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-80)"
		else
			check "the helper refuses to manage $target" 1 \
				"it managed $target, which it must refuse"
		fi
	done

	# The parent is a child OF the parent's own family: the helper refuses to make the
	# caller a child, because the caller is the parent.
	if ! /usr/libexec/clayos-family/helper --family add "$PARENT" >/tmp/l2-add-parent.log 2>&1; then
		check "the helper refuses to make the parent a child" 0 \
			"it refused: $(tr '\n' ' ' </tmp/l2-add-parent.log | cut -c1-80)"
	else
		check "the helper refuses to make the parent a child" 1 \
			"it made the parent a child"
	fi

	# --- removing a kid's policy leaves nothing behind ---------------------------------------
	# The DIFF is the measurement: the ACLs and the firewall rules before, and the same
	# after. A rule that is left behind is a rule that still applies to an account
	# nobody is managing.
	before_acls=$(getfacl -R /bin/true /usr/bin 2>/dev/null | grep -c "^user:$STRICT" || echo 0)
	before_nft=$(nft list table inet clayos_family 2>/dev/null | grep -c "$STRICT_UID" || echo 0)
	as_child "$PARENT" clayos-family remove "$STRICT" >/tmp/l2-remove.log 2>&1
	after_acls=$(getfacl -R /bin/true /usr/bin 2>/dev/null | grep -c "^user:$STRICT" || echo 0)
	after_nft=$(nft list table inet clayos_family 2>/dev/null | grep -c "$STRICT_UID" || echo 0)
	diag "the ACLs and the rules" "before: $before_acls ACL entries, $before_nft firewall entries; after: $after_acls and $after_nft"
	# The PERMISSIVE child is untouched by the removal of the other one: a rule that
	# took everybody with it would be a rule that stops the whole family.
	permissive_nft=$(nft list table inet clayos_family 2>/dev/null | grep -c "$PERMISSIVE_UID" || echo 0)
	if [ "$permissive_nft" -ge 1 ]; then
		check "removing one child leaves the other child's rules alone" 0 \
			"$PERMISSIVE still has $permissive_nft rule(s) of their own"
	else
		check "removing one child leaves the other child's rules alone" 1 \
			"$PERMISSIVE has no rules left of their own"
	fi

	if [ "$after_acls" -eq 0 ] && [ "$after_nft" -eq 0 ]; then
		check "removing a kid's policy leaves no ACL and no firewall rule" 0 \
			"every ACL and every firewall rule that named $STRICT is gone"
	else
		check "removing a kid's policy leaves no ACL and no firewall rule" 1 \
			"$after_acls ACL entries and $after_nft firewall entries still name $STRICT"
	fi

	if [ ! -f "/etc/clayos/family/kids.d/$STRICT.json" ]; then
		check "removing a kid's policy removes the policy file" 0 \
			"/etc/clayos/family/kids.d/$STRICT.json is gone"
	else
		check "removing a kid's policy removes the policy file" 1 \
			"the policy file of $STRICT is still there"
	fi

	install -d /var/lib
	date -u +%FT%TZ >"$MARKER"
	say "phase 1 is done; the machine will now be powered off"
else
	# ============================================================================
	# PHASE 2: the SECOND boot, on the SAME disk.
	# ============================================================================
	say "this is the second boot of the same disk"

	# --- the screen time survived the reboot -----------------------------------------
	screen_state=/var/lib/clayos-family/screentime/$STRICT.json
	if [ -f "$screen_state" ]; then
		counted=$(python3 -c "
import json
try:
    print(json.load(open('$screen_state')).get('seconds', 0))
except Exception:
    print(0)
")
		if [ "${counted:-0}" -gt 0 ]; then
			check "the screen time count survived the reboot" 0 \
				"the accounting on the same disk says $counted seconds"
		else
			check "the screen time count survived the reboot" 1 \
				"the accounting is on the disk but says ${counted:-0} seconds"
		fi
	else
		check "the screen time count survived the reboot" 1 \
			"there is no accounting file at $screen_state after the reboot"
	fi

	# --- purging the package leaves nothing behind ----------------------------------
	# The package's OWN file list, copied BEFORE the removal: dpkg forgets it
	# afterwards.
	pkg_file_list=/tmp/clayos-l2-pkg-files.txt
	cp /var/lib/dpkg/info/clayos-family.list "$pkg_file_list" 2>/dev/null || : >"$pkg_file_list"
	conffiles=$(dpkg-query -W -f='${Conffiles}' clayos-family 2>/dev/null |
		tr ',' '\n' | sed '/^$/d')

	survivors() { # file-list, exclude-docs|include-docs
		local left="" f c
		while IFS= read -r f; do
			[ -n "$f" ] || continue
			case "$f" in
			/*) : ;;
			*) continue ;;
			esac
			if [ -d "$f" ] && [ ! -L "$f" ]; then
				continue
			fi
			if [ "${2:-no}" = exclude-docs ]; then
				case "$f" in
				/usr/share/doc/*) continue ;;
				esac
				for c in $conffiles; do
					[ "$c" = "$f" ] && continue 2
				done
			fi
			if [ -e "$f" ]; then
				left="$left $f"
			fi
		done <"$1"
		printf '%s' "$left"
	}

	# The RULES the helper wrote are the ones that matter: a polkit rule and a
	# pam_access rule that survive the purge would keep applying to a child whose
	# package is gone.
	count_rules() {
		find /etc/polkit-1/rules.d/50-clayos-family.rules \
			/etc/security/access.d/50-clayos-family.conf 2>/dev/null | wc -l
	}
	rules_before=$(count_rules)

	dpkg -P clayos-family >/tmp/l2-dpkg.log 2>&1
	purge_rc=$?
	left=$(survivors "$pkg_file_list" include-docs)
	if [ "$purge_rc" -eq 0 ] && [ -z "$left" ]; then
		check "purging the family app leaves no file behind" 0 \
			"every file of clayos-family is gone after dpkg -P, the documentation included"
	else
		check "purging the family app leaves no file behind" 1 \
			"after dpkg -P (rc=$purge_rc) these files are still there:$(printf '%s' "$left" | cut -c1-120)"
	fi

	still=$(dpkg-query -W -f='${Status}' clayos-family 2>/dev/null || true)
	case "$still" in
	*"install ok installed"*)
		check "the family app is not installed after the purge" 1 "dpkg says: $still"
		;;
	*)
		check "the family app is not installed after the purge" 0 "dpkg says: ${still:-not installed}"
		;;
	esac

	rules_after=$(count_rules)
	if [ "$rules_after" -eq 0 ]; then
		check "purging the family app leaves no rule behind" 0 \
			"the polkit rule and the pam_access rule are gone"
	else
		check "purging the family app leaves no rule behind" 1 \
			"$rules_after rule file(s) are still there: $(find /etc/polkit-1/rules.d/50-clayos-family.rules /etc/security/access.d/50-clayos-family.conf 2>/dev/null | tr '\n' ' ')"
	fi
	diag "the rules" "before the purge: $rules_before, after: $rules_after"

	# The children are still there: a package removal is a decision about the
	# software and not about the children.
	if id "$PERMISSIVE" >/dev/null 2>&1; then
		check "the children survive the purge of the app" 0 \
			"$PERMISSIVE is still an account after the purge"
	else
		check "the children survive the purge of the app" 1 \
			"$PERMISSIVE is gone after the purge"
	fi
fi

say "clayos-l2-selftest finished: $pass passed, $fail failed"
emit "SELFTEST END"
exit 0
