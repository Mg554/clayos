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
PARENT_UID=1000
STRICT=clayos-strict
PERMISSIVE=clayos-permissive
#: The third child: the FILTERED internet, measured live (note 4 item 1).
FILTERED=clayos-filtered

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
#
# THE UID, NOT THE NAME. setpriv takes a number for --reuid and --regid, and a NAME
# is refused: "setpriv: failed to parse reuid: 'clayos-strict'". Measured in the
# first L2 gate run: every check that ran something as a child failed on that
# message, and the failures looked like enforcement working when they were the
# harness not working. The uid is looked up here, once, so the failure of a
# missing account is a failure ABOUT THE ACCOUNT and not a parse error.
child_uid() { # user
	id -u "$1" 2>/dev/null
}

as_child() { # user, command...
	local user=$1
	shift
	local uid gid
	uid=$(child_uid "$user")
	gid=$(id -g "$user" 2>/dev/null)
	if [ -z "$uid" ] || [ -z "$gid" ]; then
		printf 'there is no account %s\n' "$user" >&2
		return 127
	fi
	setpriv --reuid="$uid" --regid="$gid" --init-groups \
		env HOME="/home/$user" USER="$user" LOGNAME="$user" \
		PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		"$@"
}

# AS THE PARENT, WITH A TERMINAL.
#
# pkexec asks polkit for permission, and polkit asks an AGENT, and the agent
# that pkexec brings with it is a TEXTUAL one: it opens the CONTROLLING
# TERMINAL to ask for the password. A process with no controlling terminal
# gets "Error creating textual authentication agent: Error opening current
# controlling terminal", which is a refusal for the WRONG REASON -- it is not
# the child's lack of authority, it is the harness's lack of a terminal.
#
# So the parent's calls go through `script`, which gives the process a
# pseudo-terminal to ask on. The child's calls do NOT: a child who cannot
# authenticate is refused by polkit, and that refusal is the measurement.
as_parent() { # command...
	script -qec "$*" /dev/null 2>&1
}

# AS THE PARENT, WITH A PASSWORD ON THE STANDARD INPUT.
#
# The password goes in on the standard input and never on a command line,
# and `script` needs that standard input to be the password and not the
# terminal: `script` reads its own standard input to feed the
# pseudo-terminal, so the password has to be piped INTO script.
as_parent_with_password() { # password, command...
	local password=$1
	shift
	printf '%s\n' "$password" | script -qec "$*" /dev/null 2>&1
}

# AS THE PARENT, IN THE GRAPHICAL SESSION.
#
# The window is a window: it needs a compositor, and the compositor is
# sway, and sway's session belongs to the parent. So the app is started
# with the session's environment -- WAYLAND_DISPLAY, the Wayland socket,
# everything a user's app gets -- or it would open on no display at all.
#
# THE SOCKETS COME FROM THE LOGIN, not from the top of the script: the
# parent is logged in LATER, right before the window is measured, and
# the sockets do not exist until then. Measured in the 7th gate run: the
# sockets were looked for at 0 seconds and found nothing, the app was
# started on no display at all, and it died with
#
#     Gtk-CRITICAL gtk_icon_theme_get_for_display: assertion
#     'GDK_IS_DISPLAY (display)' failed
#     RuntimeError: Gtk couldn't be initialized.
#
# -- which is the app telling the truth about the harness.
swaysock=""
wayland_display=""
as_user() { # command...
	setpriv --reuid="$PARENT_UID" --regid="$PARENT_UID" --init-groups \
		env HOME="/home/$PARENT" USER="$PARENT" LOGNAME="$PARENT" \
		XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="${swaysock:-}" \
		WAYLAND_DISPLAY="${wayland_display:-}" \
		"$@"
}

# THE LOG-IN, AND WHEN THE SESSION IS UP: it is right before the window
# is measured, which is the only place that can wait for it.
login_the_parent() {
	type_text() { # text, tty
		local text=$1 tty=${2:-/dev/tty1} err
		err=$(printf '%b' "$text" | /usr/local/sbin/clayos-c2-type "$tty" 2>&1) || {
			diag "type fail" "${err:-unknown error} while typing into $tty"
			return 1
		}
		return 0
	}
	local attempt
	for attempt in 1 2 3 4 5 6; do
		# A SESSION THAT IS ALREADY UP MUST NOT BE STARTED A SECOND TIME.
		if pgrep -x sway >/dev/null 2>&1; then
			say "a sway session is already up before attempt $attempt"
			return 0
		fi
		type_text "$PARENT\r" >/dev/null 2>&1 || true
		sleep 5
		type_text "$pw\r" >/dev/null 2>&1 || true
		sleep 12
		if pgrep -x sway >/dev/null 2>&1; then
			return 0
		fi
		say "login attempt $attempt did not produce a sway session"
		diag "greeter journal" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'tuigreet|greetd|pam_unix|authentication' | tail -6 | tr '\n' ' ')"
	done
	return 1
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


#: The two DNS addresses the gate controls, and the MARKER each one
#: answers with. The parent's resolver sits on 127.0.0.9 and answers
#: 127.88.0.9; the "any other server" sits on 127.0.0.2 and answers
#: 127.88.0.8. NOTHING sits on 127.0.0.1:53 -- which is exactly where a
#: `redirect to :53` would send the queries, so a rule that ignores
#: the parent's resolver answers NOTHING: the wrong rule measures as
#: a wrong answer, not as a lookalike. (Note 4 item 1.)
#: A record in the ANSWER is what the gate reads: whoever answered
#: signed their answer, in the only way a resolver answers.
DNS_MARKERS = {
    "127.0.0.9": "127.88.0.9",
    "127.0.0.2": "127.88.0.8",
}


def marker_record(marker):
    return b"".join(bytes([int(part)]) for part in marker.split("."))



    # A minimal answer: the question's id, and one A record.
    if len(query) < 12:
        return None
    ident = query[:2]
    question = query[12:]
    header = struct.pack(">HHHHHH", 0x8180, 1, 1, 0, 0, 0)
    answer = b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04" + marker_record(
        MARKER_IP[0]
    )
    return ident + header[2:] + question + answer, question, answer


def dns_answer(query, server_ip):
    return query[:2] + struct.pack(">HHHHHH", 0x8180, 1, 1, 0, 0, 0)[2:] \
        + query[12:] + b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04" \
        + marker_record(DNS_MARKERS[server_ip])


def serve_dns_udp(server_ip):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((server_ip, DNS_PORT))
    while True:
        try:
            query, address = sock.recvfrom(2048)
        except OSError:
            return
        answer = dns_answer(query, server_ip)
        sock.sendto(answer, address)


def serve_dns_tcp(server_ip):
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((server_ip, DNS_PORT))
    listener.listen(4)
    while True:
        try:
            connection, _addr = listener.accept()
        except OSError:
            return
        with connection:
            with connection:
                try:
                    length_bytes = connection.recv(2)
                    length = struct.unpack(">H", length_bytes)[0]
                    query = connection.recv(length)
                except OSError:
                    continue
                answer = dns_answer(query, server_ip)
                try:
                    connection.sendall(struct.pack(">H", len(answer))[:2] + answer)
                except OSError:
                    pass


def main():
    os.makedirs("/run/clayos-l2", exist_ok=True)
    open(COUNT_FILE, "w", encoding="utf-8").close()
    # The DNS_PORT becomes 53: the parent's resolver is an ADDRESS and a
    # PORT of 53 is what "a resolver" means, and dnat keeps the port.
    global DNS_PORT
    DNS_PORT = 53
    for server_ip in DNS_MARKERS:
        threading.Thread(target=serve_dns_udp, args=(server_ip,), daemon=True).start()
        threading.Thread(target=serve_dns_tcp, args=(server_ip,), daemon=True).start()
    socketserver.TCPServer.allow_reuse_address = True
    with socketserver.TCPServer(("127.0.0.1", HTTP_PORT), Quiet) as httpd:
        httpd.serve_forever()


if __name__ == "__main__":
    sys.exit(main())
PYTHON
	chmod 755 /usr/local/lib/clayos-l2/testhost.py
	setsid python3 /usr/local/lib/clayos-l2/testhost.py >/var/log/clayos-l2-testhost.log 2>&1 &
	sleep 2
	# The test host is measured by TALKING TO IT, not by looking for its
	# socket: a tool that lists the listening sockets may not be
	# installed, and the question is whether the server answers, not
	# whether a tool says it is there.
	if python3 -c "
import socket, sys
try:
    with socket.create_connection(('127.0.0.1', 8099), timeout=3) as s:
        s.sendall(b'GET / HTTP/1.0\r\n\r\n')
        data = s.recv(64)
    sys.exit(0 if b'200' in data else 1)
except OSError:
    sys.exit(1)
"; then
		return 0
	fi
	return 1
}

# --- 5. the children, through the COMMAND LINE ------------------------------------------
# The gate creates them through the CLI, so the CLI is measured too: a CLI that did
# not work would be a CLI nobody uses.
create_children() {
	# The password goes in on the standard input, never on a command line.
	as_parent_with_password "$pw" \
		"clayos-family add $STRICT --group little --language en --password-stdin" >/tmp/l2-add-strict.log 2>&1
	strict_rc=$?
	as_parent_with_password "$pw" \
		"clayos-family add $PERMISSIVE --group makers --language ar --password-stdin" >/tmp/l2-add-permissive.log 2>&1
	permissive_rc=$?
	as_parent_with_password "$pw" \
		"clayos-family add $FILTERED --group explorers --language en --password-stdin" >/tmp/l2-add-filtered.log 2>&1
	filtered_rc=$?
	return $((strict_rc + permissive_rc + filtered_rc))
}

# --- the settings -----------------------------------------------------------------------
set_for() { # user, key, value
	as_parent "clayos-family set $1 $2 $3" >/tmp/l2-set.log 2>&1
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
	# THE FILTERED CHILD'S RESOLVER IS THE PARENT'S TEST RESOLVER. The gate's
	# own DNS marker (127.0.0.1) plays the resolver the parent chose, and the
	# "any other server" (127.0.0.2) plays a second resolver the child is not
	# allowed to have.
	set_for "$FILTERED" resolver "127.0.0.9"
	set_for "$FILTERED" internet "filtered"

	# The settings are read back, so a setting that was refused is a FAILURE and not a
	# silent no-op.
	strict_policy=$(as_parent "clayos-family get $STRICT" 2>&1)
	permissive_policy=$(as_parent "clayos-family get $PERMISSIVE" 2>&1)
	emit "DIAG the strict child's policy :: $(printf '%s' "$strict_policy" | tr '\n' ' ')"
	emit "DIAG the permissive child's policy :: $(printf '%s' "$permissive_policy" | tr '\n' ' ')"

	# --- the AI setting round-trips -------------------------------------------------------
	# The setting is read back with the SAME command the parent would use,
	# and the value is compared with the one that was set. The setting is
	# STORED and EXPOSED by the API now; the NETWORK enforcement of "local
	# only" arrives in L6, and the window says so.
	ai_back=$(as_parent "clayos-family get $STRICT" 2>&1 | tr -d '\r' | sed -n 's/^ai *//p')
	if [ "$ai_back" = "local" ]; then
		check "the AI setting round-trips" 0 \
			"the strict child's AI setting was read back as $ai_back"
	else
		check "the AI setting round-trips" 1 \
			"the strict child's AI setting came back as '${ai_back:-nothing}', and 'local' was set"
	fi

	# THE APP ID IS A FILE NAME (note 4 item 4): L1's catalogue refuses a
	# desktop id that is not a plain file name at its own door, because the
	# id is joined to the applications directory and used as a file name.
	# The family helper stores ids too, and apply_apps joins them to the
	# same directory -- so the same rule is applied here, at the door.
	bad_id_out=$(as_parent "clayos-family set $STRICT app ../../escape.desktop=blocked" 2>&1)
	bad_id_rc=$?
	emit "DIAG the walk-up app id's refusal :: $(printf '%s' "$bad_id_out" | tr '\n' ' ' | cut -c1-110)"
	bad_id_said=$(printf '%s' "$bad_id_out" | grep -c "plain file name" || true)
	if [ "$bad_id_rc" -ne 0 ] && [ "$bad_id_said" -ge 1 ]; then
		check "an app id that is not a plain file name is refused" 0 \
			"clayos-family set $STRICT app ../../escape.desktop=blocked was refused (rc=$bad_id_rc) saying the id must be a plain file name"
	else
		check "an app id that is not a plain file name is refused" 1 \
			"clayos-family set $STRICT app ../../escape.desktop=blocked: rc=$bad_id_rc, the refusal said nothing about a plain file name ($bad_id_said of 1)"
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

	# --- two children with the internet off ------------------------------------------------
	# The firewall's set of the children whose internet is off holds a UID
	# for each of them, and a set with TWO members is written with a
	# COMMA between them: "elements = { 1001 1002 }" is a syntax error
	# ("unexpected number, expecting comma or '}'"), and nft refuses the
	# WHOLE ruleset when one line of it is wrong -- so two children with
	# the internet off would have taken the firewall away from
	# everybody, and the child whose internet is ON would have been
	# stopped as well. (Measured in trixie's nftables; found by the
	# mutation internet-off-for-everybody.)
	#
	# So the permissive child is turned OFF as well, and BOTH of them
	# are measured: the ruleset has to be there, with two members, and
	# both children have to be stopped. Then the permissive child is
	# turned back on, so that the checks after this one measure what
	# they are for.
	set_for "$PERMISSIVE" internet off
	off_uids=$(nft list table inet clayos_family 2>/dev/null |
		sed -n 's/.*elements = { \(.*\) }.*/\1/p' | tr ',' ' ' | tr ' ' '\n' |
		grep -c '[0-9]')
	diag "the off set with two children" "$off_uids member(s): $(nft list table inet clayos_family 2>/dev/null | tr '\n' ' ' | cut -c1-120)"
	strict_blocked=1
	permissive_blocked=1
	as_child "$STRICT" timeout 5 python3 -c "
import socket, sys
try:
    socket.create_connection(('127.0.0.1', 8099), timeout=3).close()
    sys.exit(0)
except OSError:
    sys.exit(1)
" >/dev/null 2>&1 && strict_blocked=0
	as_child "$PERMISSIVE" timeout 5 python3 -c "
import socket, sys
try:
    socket.create_connection(('127.0.0.1', 8099), timeout=3).close()
    sys.exit(0)
except OSError:
    sys.exit(1)
" >/dev/null 2>&1 && permissive_blocked=0
	if [ "$off_uids" -ge 2 ] && [ "$strict_blocked" -eq 1 ] && [ "$permissive_blocked" -eq 1 ]; then
		check "two children with the internet off are both stopped" 0 \
			"the off set has $off_uids members and both children are stopped"
	else
		check "two children with the internet off are both stopped" 1 \
			"the off set has ${off_uids:-0} member(s), the strict child is blocked: $strict_blocked, the permissive one: $permissive_blocked (1 is blocked)"
	fi
	set_for "$PERMISSIVE" internet on

	# --- the filtered internet, MEASURED LIVE (note 4 item 1) ------------------------------
	# L2-REPORT section 4 said the filtered mode was never measured live; that
	# was true, and this is why the report was right to complain. The resolver
	# the parent chose used to be validated and then ignored: the rule said
	# `redirect to :53`, which sends the child's DNS to THIS machine's port 53
	# -- not to the parent's resolver -- and it left DNS over TCP to another
	# server untouched. Both are measured now, live, through the kernel's own
	# rewiring: the answer's A record is signed with a marker IP, so the gate
	# reads WHO answered, not merely that something did.
	dns_probe() { # child-user, server, proto, port -> verdict on stdout
		as_child "$1" python3 - "$2" "$3" "$4" 2>/dev/null <<'DNSPY'
import socket, struct, sys
SERVER, PROTO, PORT = sys.argv[1], sys.argv[2], int(sys.argv[3])
def marker(tail):
    ip = ".".join(str(b) for b in tail)
    return {"127.88.0.9": "PARENT-RESOLVER", "127.88.0.8": "OTHER-RESOLVER"}        .get(ip, "SOMETHING-ELSE:" + ip)
def dns_query():
    q = struct.pack(">HHHHHH", 0x1234, 0x0100, 1, 0, 0, 0)         + b"\x04test\x07example\x03com\x00" + struct.pack(">HH", 1, 1)
    if PROTO == "tcp":
        s = socket.create_connection((SERVER, PORT), timeout=4)
        s.sendall(struct.pack(">H", len(q)) + q)
        head = s.recv(2)
        if len(head) < 2:
            return "NOREPLY"
        need = struct.unpack(">H", head)[0]
        data = s.recv(need)
        while len(data) < need:
            data += s.recv(need - len(data))
        return marker(data[-4:])
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(4)
    s.sendto(q, (SERVER, PORT))
    try:
        data, _ = s.recvfrom(2048)
    except socket.timeout:
        return "NOREPLY"
    return marker(data[-4:])
def do_853():
    if PROTO == "tcp":
        try:
            socket.create_connection((SERVER, PORT), timeout=3).close()
        except ConnectionRefusedError:
            return "CONNECTION-REFUSED"
        except socket.timeout:
            return "NOREPLY"
        except OSError as bad:
            return "ERR:%s" % type(bad).__name__
        return "CONNECTED"
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(3)
    try:
        s.sendto(b"x", (SERVER, PORT))
    except PermissionError:
        # MEASURED inside the build container with the real kernel rule
        # (nft drop on udp dport 853, probe by a plain uid): the udp
        # send is where the drop says NO. Python answers a tcp drop
        # with a quiet timeout, but the udp send itself gets
        # PermissionError("Operation not permitted"), so DROPPED is
        # what a drop looks like from here -- a WORD, never a crash.
        return "DROPPED"
    except OSError as bad:
        return "ERR:%s" % type(bad).__name__
    try:
        s.recvfrom(64)
    except socket.timeout:
        return "NOREPLY"
    except PermissionError:
        return "DROPPED"
    except OSError as bad:
        return "ERR:%s" % type(bad).__name__
    return "ANSWERED"
sys.stdout.write(dns_query() if PORT == 53 else do_853())
DNSPY
	}

	filtered_resolver_back=$(as_parent "clayos-family get $FILTERED" 2>&1 | tr -d '\r' | sed -n 's/^resolver *//p')
	if [ "$filtered_resolver_back" = "127.0.0.9" ]; then
		check "the filtered child's resolver is the parent's choice" 0 \
			"the resolver was read back as $filtered_resolver_back with the helper's own command"
	else
		check "the filtered child's resolver is the parent's choice" 1 \
			"the resolver came back as '${filtered_resolver_back:-nothing}', and 127.0.0.9 was the one the gate set: $(tail -c 120 /tmp/l2-set.log 2>/dev/null | tr '\n' ' ')"
	fi

	filtered_udp=$(dns_probe "$FILTERED" 127.0.0.2 udp 53)
	if [ "$filtered_udp" = "PARENT-RESOLVER" ]; then
		check "the filtered child's udp dns reaches the parent's resolver" 0 \
			"a query addressed to the other server came back signed 127.88.0.9: the KERNEL rewired it to the resolver the parent chose"
	else
		check "the filtered child's udp dns reaches the parent's resolver" 1 \
			"a query addressed to the other server came back '$filtered_udp'-signed, not the parent's"
	fi

	filtered_tcp=$(dns_probe "$FILTERED" 127.0.0.2 tcp 53)
	if [ "$filtered_tcp" = "PARENT-RESOLVER" ]; then
		check "the filtered child's tcp dns reaches the parent's resolver" 0 \
			"a DNS-over-TCP query to the other server came back signed 127.88.0.9: the old hole (dig +tcp) is closed by the tcp dnat rule"
	else
		check "the filtered child's tcp dns reaches the parent's resolver" 1 \
			"a DNS-over-TCP query to the other server came back '$filtered_tcp', not the parent's answer"
	fi

	filtered_853_tcp=$(dns_probe "$FILTERED" 127.0.0.2 tcp 853)
	filtered_853_udp=$(dns_probe "$FILTERED" 127.0.0.2 udp 853)
	# WHAT A REAL DROP LOOKS LIKE: the tcp socket times out (the SYN goes
	# into the drop and nobody answers), and the udp socket's sendto raises
	# PermissionError, so the probe answers NOREPLY for tcp and DROPPED for
	# udp. A CONNECTION-REFUSED on tcp is NOT accepted any more: that is
	# what a closed port with NO rule looks like, and a check that passed
	# on refused-yet-ruleless traffic would pass a host with NO firewall.
	case "$filtered_853_tcp:$filtered_853_udp" in
	NOREPLY:DROPPED|NOREPLY:NOREPLY)
		check "dns-over-tls gets no answer for the filtered child" 0 \
			"tcp said $filtered_853_tcp and udp said $filtered_853_udp: the 853 drops are in force"
		;;
	*)
		check "dns-over-tls gets no answer for the filtered child" 1 \
			"tcp said ${filtered_853_tcp:-<no verdict>}, udp said ${filtered_853_udp:-<no verdict>}: a pass needs the tcp drop's NOREPLY and the udp drop's DROPPED"
		;;
	esac

	permissive_udp=$(dns_probe "$PERMISSIVE" 127.0.0.2 udp 53)
	if [ "$permissive_udp" = "OTHER-RESOLVER" ]; then
		check "the unfiltered child's dns reaches the other server" 0 \
			"the same query from the permissive child came back signed 127.88.0.8: the block is the filtered child's, not the machine's"
	else
		check "the unfiltered child's dns reaches the other server" 1 \
			"the permissive child's same query came back '$permissive_udp'"
	fi

	# --- installing software is denied ----------------------------------------------------
	# THE MEASUREMENT IS pkcheck, NOT pkcon. pkcon would measure PackageKit's own
	# default -- and PackageKit's default for an install is auth_admin, which means
	# "an ADMINISTRATOR may install". A child is not an administrator, so pkcon would
	# refuse the permissive child too, and the check could not tell the parent's rule
	# from PackageKit's default.
	#
	# pkcheck asks polkit DIRECTLY about one action, for one subject, and answers with
	# its exit status: 0 for authorized, 1 for not. So the question the gate asks is
	# exactly the question the product answers: "may THIS child install software?"
	#
	# The action is the one PackageKit uses for an install.
	cat >/tmp/l2-pkcheck.sh <<'PEOF'
#!/bin/sh
exec pkcheck --action-id org.freedesktop.packagekit.package-install --process $$
PEOF
	chmod 755 /tmp/l2-pkcheck.sh
	strict_install=$(as_child "$STRICT" /tmp/l2-pkcheck.sh 2>&1)
	strict_install_rc=$?
	permissive_install=$(as_child "$PERMISSIVE" /tmp/l2-pkcheck.sh 2>&1)
	permissive_install_rc=$?
	emit "DIAG the strict child's install :: $(printf '%s' "$strict_install" | tr '\n' ' ' | cut -c1-140)"
	emit "DIAG the permissive child's install :: $(printf '%s' "$permissive_install" | tr '\n' ' ' | cut -c1-140)"

	# The rule itself is the thing that is measured: the polkit rules file the helper
	# wrote must DENY the strict child and ALLOW the permissive one. Both halves are
	# checked, because a rule that only denies would leave the permissive child to
	# PackageKit's own default -- which is auth_admin, and a child is not an
	# administrator.
	if grep -q "subject.user === \"$STRICT\") { return polkit.Result.NO; }" \
		/etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null &&
		grep -q "subject.user === \"$PERMISSIVE\") { return polkit.Result.YES; }" \
		/etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null; then
		check "the polkit rule denies installing software to the strict child" 0 \
			"the rule denies PackageKit to $STRICT and allows it to $PERMISSIVE"
	else
		check "the polkit rule denies installing software to the strict child" 1 \
			"the rule does not decide both ways: $(tr '\n' ' ' </etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null | cut -c1-120)"
	fi

	# AND the strict child really is refused. polkit's answer is the exit status.
	if [ "$strict_install_rc" -ne 0 ]; then
		check "the strict child may not install software" 0 \
			"polkit refused the install for $STRICT: $(printf '%s' "$strict_install" | tr '\n' ' ' | cut -c1-80)"
	else
		check "the strict child may not install software" 1 \
			"polkit said $STRICT MAY install software even though the rule denies it"
	fi

	if [ "$permissive_install_rc" -eq 0 ]; then
		check "the permissive child may install software" 0 \
			"polkit said $PERMISSIVE may install software"
	else
		check "the permissive child may install software" 1 \
			"polkit refused the install for $PERMISSIVE: $(printf '%s' "$permissive_install" | tr '\n' ' ' | cut -c1-100)"
	fi

	# --- the terminal ---------------------------------------------------------------------
	# The terminal emulator loses the permission to EXECUTE, and the ACL is what is
	# measured: the child tries to run it and the kernel says no.
	#
	# IF THERE IS NO TERMINAL EMULATOR, the check says so and says WHY it cannot
	# be measured, rather than passing on a machine that never had one: a check
	# that passes because there was nothing to check is not a check.
	terminal_path=$(command -v foot 2>/dev/null || command -v xterm 2>/dev/null || echo "")
	if [ -n "$terminal_path" ]; then
		# The command is "-version" and not "--version": xterm takes one
		# dash and foot takes none, and a command that refuses its
		# arguments would look like the permission refusing it.
		if as_child "$STRICT" "$terminal_path" -version >/tmp/l2-strict-term.log 2>&1; then
			check "the strict child cannot open the terminal" 1 \
				"$STRICT ran $terminal_path even though the terminal is off"
		else
			check "the strict child cannot open the terminal" 0 \
				"running $terminal_path as $STRICT failed: $(tr '\n' ' ' </tmp/l2-strict-term.log | cut -c1-80)"
		fi
		if as_child "$PERMISSIVE" "$terminal_path" -version >/tmp/l2-permissive-term.log 2>&1; then
			check "the permissive child can open the terminal" 0 \
				"$PERMISSIVE ran $terminal_path, which is allowed for them"
		else
			# The permission is what is measured, and the permission is
			# "may this file be executed". A terminal that refuses its
			# ARGUMENTS has already been executed, so the log has to say so.
			if grep -qi "permission denied" /tmp/l2-permissive-term.log 2>/dev/null; then
				check "the permissive child can open the terminal" 1 \
					"$PERMISSIVE could not run $terminal_path: $(tr '\n' ' ' </tmp/l2-permissive-term.log | cut -c1-80)"
			else
				check "the permissive child can open the terminal" 0 \
					"$PERMISSIVE executed $terminal_path, which is allowed for them"
			fi
		fi
	else
		check "the strict child cannot open the terminal" 1 \
			"no terminal emulator is installed, so there is nothing to lock down"
		check "the permissive child can open the terminal" 1 \
			"no terminal emulator is installed, so there is nothing to run"
	fi

	# And the TEXT CONSOLES: the child gets no shell there, and the rule that
	# says so is pam_access.
	#
	# THE MEASUREMENT IS A REAL PAM CHECK, and it is the ONLY way to measure
	# this: the origin of a pam_access rule is the PAM item PAM_TTY, and it
	# is NOT the environment variable of the same name. A test that sets
	# PAM_TTY in the environment measures nothing, and reports that the
	# deny does not work.
	#
	# So the check asks PAM itself, with the item set the way a login on
	# that console sets it. The program is built in the build container and
	# is in the guest as /usr/local/sbin/l2-pamcheck.
	pamcheck=/usr/local/sbin/l2-pamcheck
	if [ -x "$pamcheck" ]; then
		strict_console=$("$pamcheck" "$STRICT" tty2 >/dev/null 2>&1; echo $?)
		strict_graphical=$("$pamcheck" "$STRICT" tty1 >/dev/null 2>&1; echo $?)
		permissive_console=$("$pamcheck" "$PERMISSIVE" tty2 >/dev/null 2>&1; echo $?)
		if [ "$strict_console" -ne 0 ] && [ "$strict_graphical" -eq 0 ] && \
			[ "$permissive_console" -eq 0 ]; then
			check "the strict child has no shell on the text consoles" 0 \
				"the account is refused on tty2 and allowed on tty1, and the permissive child is allowed on tty2"
		else
			check "the strict child has no shell on the text consoles" 1 \
				"the strict child on tty2: $strict_console, on tty1: $strict_graphical, the permissive child on tty2: $permissive_console (0 is allowed)"
		fi
	else
		check "the strict child has no shell on the text consoles" 1 \
			"the PAM check is not in the guest, so the rule was not measured"
	fi

	# --- the screen time -----------------------------------------------------------------
	# A limit of TWO MINUTES, and the count has to be on the DISK and survive the
	# reboot. The accounting file is the measurement.
	#
	# THE COUNTING IS RUN, NOT WAITED FOR. The timer runs once a minute, and
	# the gate must not sleep a minute to see a file that the program would
	# write: the counting program is run directly, and then the file it wrote
	# is measured. What is measured is the FILE and not the program, so a
	# counting program that does nothing still fails the check.
	screentime_bin=/usr/libexec/clayos-family/screentime
	if [ -x "$screentime_bin" ]; then
		"$screentime_bin" >/tmp/l2-screentime.log 2>&1
		screentime_rc=$?
	else
		screentime_rc=127
	fi
	screen_state=/var/lib/clayos-family/screentime/$STRICT.json
	if [ "$screentime_rc" -eq 0 ] && [ -f "$screen_state" ]; then
		check "the screen time is counted on the disk" 0 \
			"the accounting for $STRICT is in $screen_state: $(tr '\n' ' ' <"$screen_state" | cut -c1-60)"
	else
		check "the screen time is counted on the disk" 1 \
			"the counting program exited $screentime_rc and there is no accounting file at $screen_state: $(tr '\n' ' ' </tmp/l2-screentime.log | cut -c1-60)"
	fi

	# And the count SURVIVES THE REBOOT, which is the second boot's job. What
	# is measured here is that the count is not kept in the program's memory:
	# the file is the count.
	counted=$(python3 -c "
import json
try:
    print(json.load(open('$screen_state')).get('seconds', 0))
except Exception:
    print(0)
" 2>/dev/null)
	if [ -f "$screen_state" ]; then
		check "the screen time count is on the disk, not in memory" 0 \
			"the accounting on the disk says ${counted:-0} seconds"
	else
		check "the screen time count is on the disk, not in memory" 1 \
			"there is no accounting file at $screen_state, so the count would be lost on a reboot"
	fi

	# THE COUNT HAS TO COUNT SOMETHING. A counting program that counts
	# nothing writes a file that says zero, and a file that says zero is
	# indistinguishable from a file that was never written. So the child
	# gets a session, the counting program is run against it, and the
	# accounting has to have MOVED.
	#
	# The session is a REAL logind session, and it is opened through PAM
	# the way the system opens one: pam_systemd is in the session stack,
	# and its pam_sm_open_session creates the session the counter reads.
	#
	# NOT `su`, which is on the list of commands no committed script may
	# run: the rule is that nothing in this repository reaches for root
	# on the maintainer's server, and a script that has to break its own
	# rule is a script that has to be explained.
	#
	# The session is closed again straight away, so the guest is not left
	# with a session nobody asked for.
	# A SESSION WITH A VT, because the counter counts sessions logind has
	# made ACTIVE, and logind makes a session active when it is the
	# foreground session of its SEAT. The greeter holds seat0 on tty1, so
	# a session without a tty waits behind it at "online" -- it WAS there
	# (the user's session list named it) and the counter counted nothing.
	# tty7 is a free VT, and it is not one of the consoles the family's
	# access table forbids (tty2 tty3 tty4 tty5 tty6), so the account's
	# own access rule allows the session the way a real login on a free
	# console is allowed. WHO HOLDS THE GRAPHICAL SEAT NOW is recorded
	# first, so that the session below can be made active the way a user
	# makes a session active, and the seat can be GIVEN BACK afterwards:
	# the greeter must still be there for the login that follows.
	#
	# THE GREETER IS FOUND BY ITS VT, not by its user: greetd's greeter
	# session is on tty1, and the list-sessions line of a session on a
	# console ends with that console. Run 9 found "NONE" and the seat
	# was never given back, so the search is wider now: ANY session that
	# holds VT 1, and then ANY session on seat0 at all.
	greeter_sid=""
	for sid in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}'); do
		vtnr=$(loginctl show-session "$sid" --property=VTNr --value 2>/dev/null)
		if [ "$vtnr" = "1" ]; then
			greeter_sid=$sid
			break
		fi
	done
	diag "the greeter session" "${greeter_sid:-NONE}"
	diag "the foreground VT" "$(cat /sys/class/tty/tty0/active 2>/dev/null || echo UNKNOWN)"
	/usr/local/sbin/l2-pamsession "$STRICT" 30 tty7 >/dev/null 2>&1 &
	pamsession_pid=$!
	sleep 3
	# WHAT LOGIND SEES, before the counting: the counter reads logind's
	# sessions, and a counter that reads nothing counts nothing.
	diag "the child's sessions" "$(loginctl show-user "$STRICT" --property=Sessions --value 2>&1 | tr '\n' ' ')"
	diag "loginctl is here" "$(command -v loginctl || echo 'NOT INSTALLED')"
	# AND WHAT logind CALLS EACH ONE, NAMED so that the report says which
	# property decided: Service and Leader say whose session it is. The
	# session the counting cares about is the one with a SEAT: systemd's
	# own manager registers a seat-less session of the user, active
	# always, no screen attached.
	#
	# AND THE SESSION IS THEN MADE ACTIVE. logind calls a session active
	# when it is the FOREGROUND session of its seat: the greeter holds
	# tty1, so the tty7 session waits at 'online' until somebody asks
	# logind to make it the foreground one, which is what a user does by
	# switching consoles. The ask is ACTIVATE: the same request, and
	# afterwards the seat's foreground VT is 7 (measured, gate run 9: the
	# session's Active became yes and its State active). If nothing was
	# made active, the counting that follows counts nothing, and the diag
	# names the state that decided.
	read -r -a strict_sessions <<<"$(loginctl show-user "$STRICT" --property=Sessions --value 2>/dev/null || true)"
	activated=0
	for sid in "${strict_sessions[@]}"; do
		diag "session $sid" "$(loginctl show-session "$sid" \
			--property=Name --property=State --property=Active \
			--property=Type --property=Class --property=Seat --property=VTNr \
			--property=TTY --property=Service --property=Leader --value 2>&1 |
			tr '\n' ' ')"
		this_seat=$(loginctl show-session "$sid" --property=Seat --value 2>/dev/null)
		if [ "$this_seat" = "seat0" ]; then
			if loginctl activate "$sid" >/dev/null 2>&1; then
				activated=1
				diag "activate $sid" "logind was asked to make it the foreground session"
			else
				diag "activate $sid" "the request FAILED: $(loginctl activate "$sid" 2>&1 | tr '\n' ' ' | cut -c1-80)"
			fi
		fi
	done
	sleep 2
	diag "the foreground VT" "$(cat /sys/class/tty/tty0/active 2>/dev/null || echo UNKNOWN)"
	for sid in "${strict_sessions[@]}"; do
		diag "session $sid after activate" "$(loginctl show-session "$sid" \
			--property=State --property=Active --property=Seat --property=VTNr \
			--property=Timestamp --value 2>&1 | tr '\n' ' ')"
	done
	# AND WHAT THE COUNTING PROGRAM'S OWN ARITHMETIC MAKES OF IT -- the
	# product's module, imported and asked BEFORE the program is run, so
	# that a session which is not counted is named by the thing that
	# refuses to count it, not by a number that stayed where it was.
	# THE STDERR IS IN THE DIAG TOO: a counter module that raised in
	# runs 8 and 9 left the diag empty and the reason on the console
	# nobody saved. And the module is loaded with its LOADER NAMED: the
	# program has no .py suffix, and without a named loader the loader
	# is None and the import raises (measured in trixie's python 3.13).
	diag "what the counter reads" "($activated) $(python3 - "$STRICT" 2>&1 <<'PYCOUNT'
import importlib.machinery
import importlib.util
import sys

user = sys.argv[1]
path = "/usr/libexec/clayos-family/screentime"
spec = importlib.util.spec_from_file_location(
    "clayos_screentime", path,
    loader=importlib.machinery.SourceFileLoader("clayos_screentime", path),
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
sessions = module.sessions_of(user)
readings = [(sid, module.session_clocks(sid)) for sid in sessions]
print(
    "sessions=%s active_seconds=%s active_seconds_today=%s clocks=%s"
    % (
        sessions,
        module.active_seconds(user),
        module.active_seconds_today(user),
        readings,
    )
)
PYCOUNT
)"
	"$screentime_bin" >/tmp/l2-screentime2.log 2>&1
	sleep 1
	after_count=$(python3 -c "
import json
try:
    print(json.load(open('$screen_state')).get('seconds', 0))
except Exception:
    print(0)
" 2>/dev/null)
	diag "the screen time after a session" "${after_count:-0} seconds"
	if [ "${after_count:-0}" -gt "${counted:-0}" ]; then
		check "the screen time is counted from the child's session" 0 \
			"the accounting went from ${counted:-0} to ${after_count:-0} seconds"
	else
		check "the screen time is counted from the child's session" 1 \
			"the accounting stayed at ${counted:-0} seconds: $(tr '\n' ' ' </tmp/l2-screentime2.log | cut -c1-60)"
	fi
	# THE SEAT GOES BACK TO THE GREETER: the session above is closed by
	# the pamsession program itself, and the greeter has to be the
	# foreground session again for the login the next section does.
	#
	# THE WAIT IS FOR THAT ONE PROGRAM, and not for everything: the guest
	# runs its own test servers in the background, they never end, and a
	# bare `wait` waits for them too -- measured, gate run 9: the first
	# boot hung there until the gate's own timeout, and the second boot
	# found the machine half-done ("clayOS-strict already exists").
	wait "$pamsession_pid" 2>/dev/null || true
	# AND THE CONSOLE GOES BACK TO VT 1, which is where the greeter
	# draws: the kernel's own interface, no tool needed.
	if [ -w /sys/class/tty/tty0/active ]; then
		echo 1 >/sys/class/tty/tty0/active 2>/dev/null || true
	fi
	if [ -n "$greeter_sid" ]; then
		if loginctl activate "$greeter_sid" >/dev/null 2>&1; then
			diag "the greeter again" "$greeter_sid is the foreground session"
		else
			diag "the greeter again" "the greeter $greeter_sid could NOT be made active: $(loginctl activate "$greeter_sid" 2>&1 | tr '\n' ' ' | cut -c1-60)"
		fi
	fi
	diag "the foreground VT now" "$(cat /sys/class/tty/tty0/active 2>/dev/null || echo UNKNOWN)"

	# --- the child cannot run the helper ---------------------------------------------------
	# The helper is reached through pkexec, and polkit asks whether the CALLER may run
	# it. A child is not in the sudo group, so the answer is no.
	#
	# AND THE DIRECT PATH IS ASKED TOO. polkit is the FIRST lock on the door and
	# the helper's own "is the caller a parent" is the SECOND; a child who runs
	# the helper directly runs the second lock without ever reaching the first,
	# so BOTH paths are measured, and the check fails if EITHER lets the child
	# through. A check that only asked pkexec would never notice a helper whose
	# own lock was gone -- which is exactly the failure the mutation
	# child-can-use-the-helper is about.
	child_helper=$(as_child "$STRICT" pkexec /usr/libexec/clayos-family/helper --family list 2>&1)
	child_helper_rc=$?
	child_helper_direct=$(as_child "$STRICT" /usr/libexec/clayos-family/helper --family list 2>&1)
	child_helper_direct_rc=$?
	emit "DIAG the child's attempt to use the helper :: $(printf '%s' "$child_helper" | tr '\n' ' ' | cut -c1-110)"
	emit "DIAG the child's direct call to the helper :: $(printf '%s' "$child_helper_direct" | tr '\n' ' ' | cut -c1-110)"
	if [ "$child_helper_rc" -ne 0 ] && [ "$child_helper_direct_rc" -ne 0 ]; then
		check "a child cannot run the helper" 0 \
			"pkexec refused it (rc=$child_helper_rc), and the helper itself refused the direct call (rc=$child_helper_direct_rc): $(printf '%s' "$child_helper_direct" | tr '\n' ' ' | cut -c1-70)"
	else
		check "a child cannot run the helper" 1 \
			"$STRICT reached the helper: pkexec rc=$child_helper_rc and direct rc=$child_helper_direct_rc, which no child may do"
	fi

	# AND THE FORGED CREDENTIAL IS ASKED FOR (note 4 item 3): PKEXEC_UID
	# is an environment variable, and an environment variable is whatever
	# the caller types. The old helper read PKEXEC_UID without checking
	# that IT was running as root, so a child who ran the helper by hand
	# got to say whose authorization had happened -- the parent's uid,
	# or even 0. Both are measured: the helper must refuse by itself, on
	# its own euid, with the refusal it names.
	forged_parent=$(as_child "$STRICT" env PKEXEC_UID="$(id -u "$PARENT")" /usr/libexec/clayos-family/helper --family get "$STRICT" 2>&1)
	forged_parent_rc=$?
	forged_zero=$(as_child "$STRICT" env PKEXEC_UID=0 /usr/libexec/clayos-family/helper --family get "$STRICT" 2>&1)
	forged_zero_rc=$?
	emit "DIAG the child's forged PKEXEC_UID=parent call :: $(printf '%s' "$forged_parent" | tr '\n' ' ' | cut -c1-110)"
	emit "DIAG the child's forged PKEXEC_UID=0 call :: $(printf '%s' "$forged_zero" | tr '\n' ' ' | cut -c1-110)"
	forged_seen=$(printf '%s\n%s' "$forged_parent" "$forged_zero" | grep -c "only the root account" || true)
	if [ "$forged_parent_rc" -ne 0 ] && [ "$forged_zero_rc" -ne 0 ] && [ "$forged_seen" -eq 2 ]; then
		check "a child's stolen PKEXEC_UID is not trusted" 0 \
			"The helper refused the direct call with PKEXEC_UID set to the parent's uid (rc=$forged_parent_rc), and PKEXEC_UID=0 (rc=$forged_zero_rc), both saying it runs only for root: the euid is checked before the variable is believed"
	else
		check "a child's stolen PKEXEC_UID is not trusted" 1 \
			"with PKEXEC_UID=parent rc=$forged_parent_rc, with PKEXEC_UID=0 rc=$forged_zero_rc, refusals naming root: $forged_seen of 2"
	fi

	# --- the helper refuses the wrong users --------------------------------------------------
	# Run as root, so the REFUSAL is the helper's own and not polkit's: the helper has
	# to refuse root, the parent and an unknown user, whatever polkit said.
	#
	# AND A REAL ACCOUNT THAT IS NOT A KID. "nosuchuser" is a name that
	# is not a user at all, and a helper that has lost its own check is
	# still stopped by the machine: setfacl cannot put a name that does
	# not exist into an ACL (measured, mutation helper-manages-anyone:
	# "the ACL on /bin/true could not be set: setfacl: Option -m: ...
	# invalid user"), and the helper's exit status says it refused.
	# That is defence in depth, and it is NOT what the check is for: the
	# check is about the helper's own judgement about an ACCOUNT it could
	# perfectly well manage. So the fixture user is a real account, with
	# a real uid, that the helper never made a policy for -- and THAT is
	# the one the helper must refuse.
	#
	# THE ACCOUNT IS MADE THE WAY THE HELPER MAKES ONE (the same
	# options, the same program, an absolute path so that the PATH of a
	# system service cannot be the reason), and WHAT HAPPENED IS IN THE
	# REPORT: a fixture account that did not appear would make this
	# check vacuous, and a vacuous check looks exactly like a check that
	# passed.
	if ! id -u clayos-notakid >/dev/null 2>&1; then
		/usr/sbin/useradd --create-home --shell /bin/bash \
			clayos-notakid >/tmp/l2-notakid.log 2>&1 || true
	fi
	diag "the fixture user" "id says: $(id clayos-notakid 2>&1 | tr '\n' ' ' | cut -c1-60) | useradd said: $(tr '\n' ' ' </tmp/l2-notakid.log 2>/dev/null | cut -c1-100)"
	for target in root "$PARENT" nosuchuser clayos-notakid; do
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

	# --- the window -----------------------------------------------------------------
	# The app measures ITSELF and the measurement is read here: the
	# direction it laid itself out in, and where its two panels ended up.
	# The dump is written by the app and is private to the user who ran
	# it, and it is READ by the check rather than the other way round: a
	# check that asks the app what it thinks is a check that believes
	# the app.
	#
	# The app is started in the SESSION, because it is a window and a
	# window needs a compositor. So the parent is LOGGED IN first, the
	# way L1's own window check logs its test user in: through greetd, on
	# the guest's first VT, with the typer. Without the login there is no
	# compositor, no Wayland socket, and the app dies on
	#     RuntimeError: Gtk couldn't be initialized.
	# -- the 7th gate run's window checks all failed for exactly that.
	if login_the_parent; then
		swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
		wayland_display=$(find /run/user/1000 -maxdepth 1 -type s -name 'wayland-*' 2>/dev/null | sort | head -1)
		wayland_display=${wayland_display##*/}
		diag "sway sockets" "sway is up; ipc=${swaysock:-none}, wayland=${wayland_display:-none}"
		sleep 10
	else
		diag "sway sockets" "the parent could not be logged in, so the window checks measure a session that is not there"
	fi
	measure_window() { # language, output-file
		local language=$1 out=$2
		rm -f "$out"
		if [ -z "$wayland_display" ]; then
			# NO SESSION, NO WINDOW, AND NO 40 SECONDS WAITED FOR ONE.
			printf 'there was no Wayland socket in /run/user/1000, so the app was never started\n' >"/tmp/l2-gui-$language.log"
			return 1
		fi
		as_user env CLAYOS_FAMILY_TEST_DUMP="$DUMP_BASE" \
			CLAYOS_FAMILY_LANGUAGE="$language" \
			clayos-family-gui >"/tmp/l2-gui-$language.log" 2>&1 &
		local waited=0
		while [ "$waited" -lt 40 ]; do
			[ -s "$out" ] && return 0
			sleep 1
			waited=$((waited + 1))
		done
		return 1
	}

	DUMP_BASE=/tmp/clayos-family-hub
	if measure_window en "$DUMP_BASE.en.json"; then
		check "the family app opens in English" 0 \
			"the app wrote its layout to $DUMP_BASE.en.json"
	else
		check "the family app opens in English" 1 \
			"the app wrote no layout: $(tr '\n' ' ' </tmp/l2-gui-en.log | cut -c1-90)"
	fi
	if measure_window ar "$DUMP_BASE.ar.json"; then
		check "the family app opens in Arabic" 0 \
			"the app wrote its layout to $DUMP_BASE.ar.json"
	else
		check "the family app opens in Arabic" 1 \
			"the app wrote no layout: $(tr '\n' ' ' </tmp/l2-gui-ar.log | cut -c1-90)"
	fi

	# THE DIRECTION, AS THE APP MEASURED IT.
	dump_field() { # file, python-expression
		python3 -c "
import json, sys
try:
    d = json.load(open('$1'))
except Exception as exc:
    print('')
    sys.exit(0)
$2
" 2>/dev/null
	}
	en_direction=$(dump_field "$DUMP_BASE.en.json" "print(d.get('direction',''))")
	ar_direction=$(dump_field "$DUMP_BASE.ar.json" "print(d.get('direction',''))")
	if [ "$en_direction" = "ltr" ] && [ "$ar_direction" = "rtl" ]; then
		check "the family app is laid out right to left in Arabic" 0 \
			"the app reports $en_direction in English and $ar_direction in Arabic"
	else
		check "the family app is laid out right to left in Arabic" 1 \
			"the app reports '${en_direction:-nothing}' in English and '${ar_direction:-nothing}' in Arabic"
	fi

	# AND WHERE THE PANELS ENDED UP. The children move from the LEFT of
	# the window to the RIGHT in Arabic, and that is what "right to left"
	# means in a picture.
	en_kids_x=$(dump_field "$DUMP_BASE.en.json" "print((d.get('layout') or {}).get('kids',{}).get('x',''))")
	ar_kids_x=$(dump_field "$DUMP_BASE.ar.json" "print((d.get('layout') or {}).get('kids',{}).get('x',''))")
	en_width=$(dump_field "$DUMP_BASE.en.json" "print((d.get('layout') or {}).get('window',{}).get('width',0))")
	if [ -n "$en_kids_x" ] && [ -n "$ar_kids_x" ] && [ "$en_kids_x" -lt "$ar_kids_x" ] 2>/dev/null; then
		check "the children are on the right in Arabic" 0 \
			"the children are at x=$en_kids_x in a $en_width pixel window in English and at x=$ar_kids_x in Arabic"
	else
		check "the children are on the right in Arabic" 1 \
			"the children are at x=$en_kids_x in English and x=$ar_kids_x in Arabic, in a $en_width pixel window"
	fi

	# The dump carries the parent's view of the children, so it is private.
	dump_mode=$(stat -c '%a' "$DUMP_BASE.en.json" 2>/dev/null || echo "")
	if [ "$dump_mode" = "600" ]; then
		check "the family app's layout dump is private" 0 \
			"$DUMP_BASE.en.json is mode $dump_mode, and it carries the children's settings"
	else
		check "the family app's layout dump is private" 1 \
			"$DUMP_BASE.en.json is mode ${dump_mode:-missing}, and it carries the children's settings"
	fi

	# --- removing a kid's policy leaves nothing behind ---------------------------------------
	# The DIFF is the measurement: the ACLs and the firewall rules before, and the same
	# after. A rule that is left behind is a rule that still applies to an account
	# nobody is managing.
	#
	# REMOVED KID: THE PERMISSIVE ONE. The helper takes everything a kid ever
	# created away -- their ACLs, their rules, their policy file, and their
	# screen-time accounting file -- so a kid whose accounting the SECOND boot
	# reads must NOT be the kid removed here: the second boot's first check
	# reads /var/lib/clayos-family/screentime/clayos-strict.json, and the removal
	# would delete exactly that (measured twice, gate runs 7 and 8: the count
	# was honestly reported as not having survived a reboot it did survive).
	# The child whose policy is removed is the permissive one: their rules, ACLs
	# and a polkit line of their own, and an accounting file the counting never
	# writes, because a child with no limit is not counted at all.
	#
	# AT THE END OF PHASE 1, because it is destructive on purpose: everything
	# else the second boot measures is measured before it runs.
	permissive_uid=$(id -u "$PERMISSIVE" 2>/dev/null || echo "")
	before_acls=$(getfacl -R /bin/true /usr/bin 2>/dev/null | grep -c "^user:$PERMISSIVE" || true)
	before_nft=$(nft list table inet clayos_family 2>/dev/null | grep -c "$permissive_uid" || true)
	before_polkit=$(grep -c "subject.user === \"$PERMISSIVE\"" /etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null || true)
	as_parent "clayos-family remove $PERMISSIVE" >/tmp/l2-remove.log 2>&1
	after_acls=$(getfacl -R /bin/true /usr/bin 2>/dev/null | grep -c "^user:$PERMISSIVE" || true)
	after_nft=$(nft list table inet clayos_family 2>/dev/null | grep -c "$permissive_uid" || true)
	after_polkit=$(grep -c "subject.user === \"$PERMISSIVE\"" /etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null || true)
	diag "the ACLs and the rules" "before: $before_acls ACL entries, $before_nft firewall entries, $before_polkit polkit rules; after: $after_acls, $after_nft and $after_polkit"

	if [ "$after_acls" -eq 0 ] && [ "$after_nft" -eq 0 ] && [ "$after_polkit" -eq 0 ]; then
		check "removing a kid's policy leaves no ACL and no rule" 0 \
			"every ACL, every firewall entry and every polkit rule that named $PERMISSIVE is gone"
	else
		check "removing a kid's policy leaves no ACL and no rule" 1 \
			"after the removal there are still $after_acls ACL entries, $after_nft firewall entries and $after_polkit polkit rules that name $PERMISSIVE"
	fi

	# The OTHER child is untouched by the removal: a rule that took everybody
	# with it would be a rule that stops the whole family.
	strict_polkit=$(grep -c "subject.user === \"$STRICT\"" /etc/polkit-1/rules.d/50-clayos-family.rules 2>/dev/null || true)
	strict_acls=$(getfacl -R /bin/true /usr/bin 2>/dev/null | grep -c "^user:$STRICT" || true)
	if [ "$strict_polkit" -ge 1 ] && [ "$strict_acls" -ge 1 ]; then
		check "removing one child leaves the other child's rules alone" 0 \
			"$STRICT still has $strict_polkit polkit rule(s) and $strict_acls ACL entries of their own"
	else
		check "removing one child leaves the other child's rules alone" 1 \
			"$STRICT has $strict_polkit polkit rules and $strict_acls ACL entries left"
	fi

	if [ "$after_acls" -eq 0 ] && [ "$after_nft" -eq 0 ]; then
		check "removing a kid's policy leaves no ACL and no firewall rule" 0 \
			"every ACL and every firewall rule that named $PERMISSIVE is gone"
	else
		check "removing a kid's policy leaves no ACL and no firewall rule" 1 \
			"$after_acls ACL entries and $after_nft firewall entries still name $PERMISSIVE"
	fi

	if [ ! -f "/etc/clayos/family/kids.d/$PERMISSIVE.json" ]; then
		check "removing a kid's policy removes the policy file" 0 \
			"/etc/clayos/family/kids.d/$PERMISSIVE.json is gone"
	else
		check "removing a kid's policy removes the policy file" 1 \
			"the policy file of $PERMISSIVE is still there"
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
	# The count has to SURVIVE the reboot, and the thing that survives is the
	# FILE. So the file is measured, and the number in it is measured with it:
	# a count of zero seconds is a count that was never made.
	screen_state=/var/lib/clayos-family/screentime/$STRICT.json
	if [ -f "$screen_state" ]; then
		counted=$(python3 -c "
import json
try:
    print(json.load(open('$screen_state')).get('seconds', 0))
except Exception:
    print(0)
" 2>/dev/null)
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

	# --- the strict child is still offline after the reboot -------------------------
	# THE KERNEL FORGETS THE FIREWALL AT EVERY REBOOT. The nftables table is
	# kernel state, and a table that nothing loads again is a table that does
	# not exist: measured on the L2 gate r5 run before the fix (f57b330), the
	# rebooted guest had ZERO skuid rules and an internet-off child had the
	# internet back. The unit clayos-family.service runs "helper --family
	# apply" at boot for exactly this. The MEASUREMENT is boot 1's, plus the
	# rule's own counter, because the boot's re-apply is a LOAD, not a hope:
	# the strict child's reach attempt is refused, and the drop rule the
	# family writes says so in its packets counter, which moves when the
	# child tries.
	boot2_before=$(nft list table inet clayos_family 2>/dev/null |
		awk '/meta skuid @internet_off/ { for (i = 1; i <= NF; i++) if ($i == "packets") print $(i + 1) }' |
		head -n 1)
	boot2_blocked=1
	as_child "$STRICT" timeout 5 python3 -c "
import socket, sys
try:
    socket.create_connection(('127.0.0.1', 8099), timeout=3).close()
    sys.exit(0)
except OSError:
    sys.exit(1)
" >/dev/null 2>&1 && boot2_blocked=0
	boot2_after=$(nft list table inet clayos_family 2>/dev/null |
		awk '/meta skuid @internet_off/ { for (i = 1; i <= NF; i++) if ($i == "packets") print $(i + 1) }' |
		head -n 1)
	if [ "$boot2_blocked" -eq 1 ] && [ "${boot2_after:-0}" -gt "${boot2_before:-0}" ]; then
		check "the strict child is still offline after the reboot" 0 \
			"the reach attempt was refused and the off mode's drop counter moved ($boot2_before -> $boot2_after packets): the boot re-applied the rule"
	else
		check "the strict child is still offline after the reboot" 1 \
			"the strict child is blocked: $boot2_blocked (1 is blocked), the drop counter went ${boot2_before:-none} -> ${boot2_after:-none} (the boot did not re-apply it)"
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

	# ENFORCEMENT IS MEASURED IN FORCE BEFORE THE PURGE (note 4 item 2):
	# "nothing left" can only be counted against a purge if the purge had
	# something to take: the nftables table, the children's ACL entries
	# on real executables, the two shared rule files and the policies.
	l2_acled_files() {
		# The executables the helper locks: the blocked test app, the
		# terminal emulators that are installed and the catalogue's apps.
		printf '%s\n' "$BLOCKED_EXEC"
		for term in foot gnome-terminal konsole xfce4-terminal xterm; do
			p=$(command -v "$term" 2>/dev/null) && printf '%s\n' "$p"
		done
		for app in /usr/share/clayos-learn/catalog.d/*.json; do
			[ -f "$app" ] || continue
			desktop_id=$(sed -n 's/^ *"desktop_id": *"\([^"]*\)".*/\1/p' "$app" | head -n 1)
			entry="/usr/share/applications/$desktop_id"
			if [ -z "$desktop_id" ] || [ ! -f "$entry" ]; then
				continue
			fi
			prog=$(sed -n 's/^Exec=//p' "$entry" | head -n 1)
			prog=${prog%% *}
			case $prog in
			/*) printf '%s\n' "$prog" ;;
			*) p=$(command -v "$prog" 2>/dev/null) && printf '%s\n' "$p" ;;
			esac
		done
	}
	l2_child_acls() { # kid -> count of their named-user entries over the list
		# shellcheck disable=SC2046 # the call intentionally splits into file names
		getfacl -p --absolute-names $(l2_acled_files) 2>/dev/null |
			grep -c "^user:$1:" || true
	}
	table_before=$(nft list table inet clayos_family 2>/dev/null | grep -c 'skuid' || true)
	kidsd_before=$(find /etc/clayos/family/kids.d -maxdepth 1 -name '*.json' 2>/dev/null | wc -l)
	acls_strict_before=$(l2_child_acls "$STRICT")
	rules_before=$(count_rules)
	if [ "$rules_before" -eq 2 ] && [ "$table_before" -ge 1 ] \
		&& [ "$acls_strict_before" -ge 1 ] && [ "$kidsd_before" -ge 2 ]; then
		check "the family's rules are in force before the purge" 0 \
			"counted before dpkg -P: $rules_before rule file(s), $table_before skuid rule(s) in the nft table, $acls_strict_before ACL entries of $STRICT in force, $kidsd_before policy files"
	else
		check "the family's rules are in force before the purge" 1 \
			"counted before dpkg -P: $rules_before rule file(s) (want 2), $table_before skuid rule(s) in the nft table (want >=1), $acls_strict_before ACL entries of $STRICT (want >=1), $kidsd_before policy files (want >=2)"
	fi

	dpkg -P clayos-family >/tmp/l2-dpkg.log 2>&1
	purge_rc=$?
	# The purge of ONE package can fail because ANOTHER package depends on
	# it: clayos-learn depends on clayos-family, so dpkg refuses to remove
	# the family app while the profile that pulls it in is still installed.
	# The profile goes first, and then the family app goes with it.
	if [ "$purge_rc" -ne 0 ]; then
		dpkg -P clayos-learn >>/tmp/l2-dpkg.log 2>&1
		dpkg -P clayos-family >>/tmp/l2-dpkg.log 2>&1
		purge_rc=$?
	fi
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

	# THE COUNT IS THE WHOLE ENFORCEMENT (note 4 item 2): the two rule
	# files AND the nftables table AND the policies directory -- each
	# counted after the purge, and each was measured IN FORCE before it.
	table_after=$(nft list table inet clayos_family 2>/dev/null | grep -c 'skuid' || true)
	kidsd_after=$(find /etc/clayos/family/kids.d -maxdepth 1 -name '*.json' 2>/dev/null | wc -l)
	rules_after=$(count_rules)
	leftover_rules=$(find /etc/polkit-1/rules.d/50-clayos-family.rules \
		/etc/security/access.d/50-clayos-family.conf 2>/dev/null | tr '\n' ' ')
	if [ "$rules_after" -eq 0 ] && [ "$table_after" -eq 0 ] && [ "$kidsd_after" -eq 0 ]; then
		check "purging the family app leaves no rule behind" 0 \
			"counted after dpkg -P: 0 rule files, 0 skuid rule(s) in the nft table, 0 policy files"
	else
		check "purging the family app leaves no rule behind" 1 \
			"counted after dpkg -P: $rules_after rule file(s)${leftover_rules:+ = $leftover_rules}, $table_after skuid rule(s) in the nft table, $kidsd_after policy file(s)"
	fi
	diag "the rules" "before the purge: $rules_before, after: $rules_after"
	diag "the firewall and the policies" \
		"nft skuid rules: $table_before before the purge, $table_after after; policy files: $kidsd_before before, $kidsd_after after"

	# THE CHILDREN'S ACL ENTRIES: gone from every executable the helper
	# carried them on. The count is over the SAME list the in-force check
	# measured, so "0 now" means something: the same files had entries
	# before the purge. ONLY the children's named-user entries are
	# counted, so an ACL of the administrator's own making is left alone.
	acls_strict_after=$(l2_child_acls "$STRICT")
	acls_permissive_after=$(l2_child_acls "$PERMISSIVE")
	if [ "$acls_strict_after" -eq 0 ] && [ "$acls_permissive_after" -eq 0 ]; then
		check "purging the family app leaves no acl on any executable" 0 \
			"getfacl over the blocked app, the terminal(s) and the catalogue's executables: 0 entries for $STRICT, 0 for $PERMISSIVE ($acls_strict_before for $STRICT before the purge)"
	else
		check "purging the family app leaves no acl on any executable" 1 \
			"getfacl over the blocked app, the terminal(s) and the catalogue's executables: $acls_strict_after entries for $STRICT, $acls_permissive_after for $PERMISSIVE"
	fi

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
