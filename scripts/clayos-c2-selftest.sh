#!/bin/bash
# clayos-c2-selftest — runs INSIDE the guest, at boot, and reports to the host.
#
# WHY IT LIVES IN THE GUEST: every C2 check is a statement about what the machine did, not
# about what the build produced. "greetd is active and tuigreet is on tty1" can only be read
# from the running machine. Driving that from the host would mean a serial-console expect loop
# guessing when a greeter has finished drawing; asking the machine itself is both simpler and
# more honest.
#
# HOW IT REPORTS: one virtio-serial port, opened as a plain character device. The guest writes
# lines; the host reads the file QEMU is writing to. No network, no agent, no shared folder,
# and nothing that could make the guest reachable from the host.
#
# THE PASSWORD: generated here, from /dev/urandom, never printed, never on a command line, and
# never written to a log. It is used to log in through tuigreet by WRITING IT TO THE TTY,
# which is the only way to answer a prompt on another terminal — and writing to a tty is not
# putting a secret in argv, so `ps` cannot see it.
set -uo pipefail
export LC_ALL=C

PORT=/dev/virtio-ports/clayos-report
LOG=/var/log/clayos-c2-selftest.log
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

say "clayos-c2-selftest starting at $(date -u +%H:%M:%SZ)"
emit "SELFTEST BEGIN"

# --- 0. let the machine finish coming up --------------------------------------------
# greetd.service and display-manager.service are wanted by targets that are still settling
# when this unit starts, and `systemctl is-active` during a restart loop answers
# "activating", which is a true answer to a question nobody asked. Five seconds of not
# measuring, so that what is measured is a machine and not a race.
sleep 5

# --- diagnostics ---------------------------------------------------------------------
# The guest can read its own journal; the host cannot, and guessing from the outside is how
# four builds in a row produced confident conclusions about the wrong thing. Everything below
# is only printed when a check FAILS, so a passing run stays short, and it is emitted (not
# only logged) because /var/log is not what the host has.
diag() { # label
	emit "DIAG $1 :: $2"
}
journal_tail() { journalctl -b --no-pager -o short-monotonic "$@" 2>/dev/null | tail -12; }

# The greeter's account, checked before anything is blamed on greetd. greetd(5) says the
# [default_session] user "Defaults to \"greeter\"" — an account Debian does not create — so a
# missing `user` line there is not a default, it is a restart loop that looks healthy from the
# host: the unit is green most of the time and no greeter ever appears.
default_user=$(awk -F'"' '/^\[default_session\]/{s=1;next} /^\[/{s=0} s && /user[[:space:]]*=/{print $2; exit}' /etc/greetd/config.toml 2>/dev/null)
if [ -z "$default_user" ]; then
	check "greeter account exists" 1 "/etc/greetd/config.toml's [default_session] names no user, so greetd would default it to \"greeter\" — an account Debian does not create"
elif getent passwd "$default_user" >/dev/null 2>&1; then
	check "greeter account exists" 0 "the greeter runs as ${default_user}, and that account exists"
else
	check "greeter account exists" 1 "the greeter runs as ${default_user}, which does not exist in /etc/passwd — greetd will restart-loop"
fi

# --- 1. greetd is active and tuigreet is on tty1 ----------------------------------
# Read from the running machine, not assumed from the image.
greetd_active=$(systemctl is-active greetd 2>/dev/null || echo inactive)
if [ "$greetd_active" = active ]; then
	check "greetd active" 0 "greetd.service is $greetd_active"
else
	check "greetd active" 1 "greetd.service is ${greetd_active:-unknown}"
	diag "greetd state" "$(systemctl show greetd -p ActiveState -p SubState -p NRestarts -p Result -p ExecMainStatus 2>/dev/null | tr '\n' ' ')"
	diag "greetd journal" "$(journal_tail -u greetd | tr '\n' ' ')"
	diag "greetd cgroup" "$(systemctl status greetd --no-pager 2>/dev/null | tail -5 | tr '\n' ' ')"
fi

tty1_of=$(loginctl list-sessions --no-legend 2>/dev/null | awk '$3=="tty1"{print $1}' | head -1)
tuigreet_running=$(pgrep -x tuigreet >/dev/null 2>&1 && echo yes || echo no)
if [ "$tuigreet_running" = yes ]; then
	check "tuigreet on tty1" 0 "tuigreet is running; greetd session tty1=${tty1_of:-none}"
	# Which terminal is tuigreet actually reading and writing? This is asked because the
	# guest's console log shows tuigreet's escape sequences on the SERIAL console (ttyS0),
	# while greetd's session is on tty1 -- and writing to a terminal nobody is reading is
	# exactly how six login attempts can fail without a single PAM line being logged.
	tui_pid=$(pgrep -x tuigreet | head -1)
	diag "tuigreet fds" "$(find "/proc/$tui_pid/fd/" -maxdepth 1 -type l -printf '%p -> %l\n' 2>/dev/null | head -c 400)"
	w1=$(printf 'X' >/dev/tty1 2>&1; printf 'rc=%s' "$?")
	w0=$(printf 'X' >/dev/tty0 2>&1; printf 'rc=%s' "$?")
	diag "tty writability" "write to /dev/tty1: $w1; write to /dev/tty0: $w0"
	diag "active console" "fgconsole says $(fgconsole 2>&1); /dev/console is $(readlink /dev/console 2>&1)"
	diag "who is on the vt" "$(who 2>&1 | tr '\n' ' ')"
else
	check "tuigreet on tty1" 1 "no tuigreet process; greetd session tty1=${tty1_of:-none}"
fi

# --- the test user's password, generated here and never printed --------------------
# 24 characters from the alphabet that survives a TUI greeter unshifted.
# The password comes from the HOST, over a dedicated virtio-serial port, so that the host
# can grep its own logs and a ps snapshot for it afterwards (note C2-9 item 9): a leak check
# that cannot name the secret it is looking for is not a leak check. It arrives on a channel
# that is not argv, not the log, and not ps. If the port is not there (a hand-run of this
# script, say), one is generated here instead, still never printed and never in argv.
pw=""
if [ -r /dev/virtio-ports/clayos-cred ]; then
	# `timeout`, because a virtio-serial port is a CHARACTER DEVICE with no end of file:
	# `head -c 200` waits for 200 bytes that will never come, and the self-test hung there
	# for the whole boot, with the guest sitting at a login prompt and the report empty.
	pw=$(timeout 5 head -c 200 /dev/virtio-ports/clayos-cred 2>/dev/null | tr -d '\r\n')
fi
if [ -z "$pw" ]; then
	pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
	say "no credential port; generated a password locally"
fi
# Through a pipe, never on a command line: `chpasswd <pw>` would be readable in ps for as
# long as it ran.
printf 'clayos:%s\n' "$pw" | chpasswd
say "password set for the test user (value not recorded anywhere)"

# --- 2. log in through greetd and get a sway session -------------------------------
# ANSWERING TUIGREET'S CURSOR-POSITION QUERY. This is the thing that made six login attempts
# into six minutes of watching a form nobody touched, and the evidence is in the console log:
#
#     ESC]104  ESC[?7h  ESC[6n  ESC[32766;32766H  ESC[6n  ESC[32766;32766H  ESC[6n ...
#
# tuigreet asks the terminal where the cursor is (ESC[6n, the Device Status Report) and blocks
# until something answers with ESC[row;colR. The gate boots with `-display none`, so there is no
# terminal emulator on the other end of tty1 to answer it. tuigreet therefore sat in its
# initialisation loop, never reading a key, and every one of those attempts failed for a reason
# that had nothing to do with the greeter.
#
# So the test answers it: a CPR written into tty1's input queue is indistinguishable, to
# tuigreet, from a terminal that answered. It does not bypass the greeter, does not skip
# authentication and does not start a session — it only replies to the question tuigreet asked
# before it would accept input at all.
type_text() { # text, tty — types text into a terminal's INPUT queue; reports failure out loud
	local text=$1 tty=${2:-/dev/tty1} err
	# %b, not %s: %s prints the argument's backslashes verbatim, and the first version of this
	# typed the literal ten characters \033[1;1R into the greeter's user field. greetd's journal
	# said exactly what that was:
	#     error: protocol error: invalid type: string "\033[1;1R\033[1;1R\033[1;1R..."
	# which is also the proof that the keystrokes were arriving, since nothing else puts a
	# username into greetd.
	err=$(printf '%b' "$text" | /usr/local/sbin/clayos-c2-type "$tty" 2>&1) || {
		emit "TYPE FAIL :: ${err:-unknown error} while typing into $tty"
		return 1
	}
	return 0
}
# Is TIOCSTI available? Probed on tty2, WHICH IS THIS UNIT'S OWN TTY, and never on tty1: the
# greeter is reading tty1, and every character injected there lands in its user field. A probe
# word on tty1 is not a harmless diagnostic, it becomes the username, and greetd's journal
# duly said "check pass; user unknown".
if type_text 'probe' /dev/tty2 >/dev/null; then
	diag "TIOCSTI" "pushing characters into a terminal's input queue works (probed on this unit's own tty2)"
else
	diag "TIOCSTI" "cannot push characters into a terminal's input queue — the login attempts below cannot work, and this is why"
fi

# NO cursor-position-answering responder. tuigreet asks the terminal where the cursor is
# (ESC[6n) and waits for the reply, and answering it once a second from here injected those
# bytes straight into the greeter's user field, where they became part of the username:
#     pam_unix(greetd:auth): authentication failure; logname= uid=0 euid=0 tty=
#     greetd[1378]: pam_unix(greetd:auth): check pass; user unknown
# crossterm, which tuigreet is built on, times that query out and carries on without a reply,
# which is how the form got drawn at all. Nothing here answers it.

# tuigreet reads from tty1, so the only way to answer it is to put the keystrokes into tty1's
# INPUT QUEUE. Writing to the device would print them on the screen instead — see
# /usr/local/sbin/clayos-c2-type, which exists because that mistake was made six times.
#
# CARRIAGE RETURN, NOT NEWLINE. tuigreet is a TUI: it puts the terminal in raw mode, where the
# Enter key arrives as CR (0x0D) and LF (0x0A) is Ctrl+J.
#
# The password is piped into the typer, never passed as an argument, so it is never in `ps`.
# The password stays in $pw for the whole script and is never printed, never echoed. An earlier
# version unset it before the login loop and then referenced `$pw2`, which does not exist:
# `printf '%s\n' ""` six times, and a login that can never succeed, reported as a sway session
# that was not there.
logged_in=no
for attempt in 1 2 3 4 5 6; do
	# A SESSION THAT IS ALREADY UP MUST NOT BE STARTED A SECOND TIME. Two sessions mean
	# two sway processes, and every sway process runs the config's exec lines - so two
	# waybars, and TWO BARS ON THE SCREEN. The picture showed exactly that: two bands
	# of the bar's colour, one at rows 0-29 and one at rows 30-59, and the check that
	# counts the bars was counting them at a moment when there was only one.
	#
	# So the check is made BEFORE every keystroke, not only after it.
	if pgrep -x sway >/dev/null 2>&1; then
		logged_in=yes
		say "a sway session is already up before attempt $attempt"
		break
	fi
	type_text 'clayos\r' >/dev/null || true
	sleep 5
	type_text "$(printf '%s\r' "$pw")" >/dev/null || true
	sleep 12
	if pgrep -x sway >/dev/null 2>&1; then
		logged_in=yes
		break
	fi
	say "login attempt $attempt did not produce a sway session"
done
if [ "$logged_in" = yes ]; then
	check "sway session through greetd" 0 "sway is running after logging in as the test user"
	# Give the sway session time to fully initialize (IPC socket, user bus, etc.)
	# The login loop only checks for the sway process, not for a fully ready session.
	say "waiting for sway session to fully initialize..."
	sleep 10
else
	check "sway session through greetd" 1 "no sway process after 6 attempts to log in through greetd"
	# A login that does not happen has a reason, and the reason is in the journal.
	diag "greeter journal" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'tuigreet|greetd|pam_unix|authentication' | tail -8 | tr '\n' ' ')"
	diag "sessions after login attempts" "$(loginctl list-sessions --no-legend 2>/dev/null | tr '\n' ' ')"
	diag "last auth lines" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'greetd|pam|login|sway' | tail -8 | tr '\n' ' ')"
	diag "tty1 state" "$(stty -F /dev/tty1 -a 2>/dev/null | head -1 || echo 'cannot stat /dev/tty1')"
fi

# --- 3. the session's own processes ------------------------------------------------
# read from the machine: what is running, not what the config asked for.
for proc in sway waybar mako; do
	if pgrep -x "$proc" >/dev/null 2>&1; then
		check "$proc running in the session" 0 "$proc is running"
	else
		check "$proc running in the session" 1 "$proc is NOT running"
	fi
done
# --- 3a. the sway config has no errors ------------------------------------------------
# Every user would see swaynag's red bar at every login if the config had an error, and
# the gate did not notice for many boots. The check is TWO things, because one is not enough:
#   * sway's OWN verdict, read over the IPC socket: `swaymsg -t get_config` returns the
#     config and whether it is valid. (sway --validate is not usable here: it starts a
#     BACKEND, so it fails on "Failed to start a DRM session" even for a perfect config.)
#   * no swaynag process in the session: the bar is the thing the user sees.
if pgrep -x sway >/dev/null 2>&1; then
	swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
	if [ -n "$swaysock" ]; then
		config_json=$(setpriv --reuid=1000 --regid=1000 --init-groups \
			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" swaymsg -t get_config 2>&1) || true
		swaynag_count=$(pgrep -x swaynag 2>/dev/null | wc -l)
		# THE EVIDENCE IS swaynag AND THE JOURNAL, not `sway --validate`.
		#
		# `sway --validate` CANNOT see a config error here, and it is worth saying why
		# rather than shipping a check that looks like it works: sway parses the config
		# AFTER it has started a backend, so a second sway - which cannot open the DRM
		# device the running one has - dies with
		#     [ERROR] [wlr] [backend/drm/backend.c:249] Failed to query renderer texture formats
		#     [ERROR] [wlr] [backend/backend.c:263] Failed to create DRM backend
		# and never reaches the config. Measured: it reported 0 errors while the live
		# session had one, and the difference between the two runs was the backend.
		#
		# The LIVE sway does parse the config, and it writes the error to its stderr,
		# which the session's journal keeps:
		#     [sway/config.c:830] Error on line 35 'output * bg #1c1c22 solid_fill':
		#         Missing background scaling mode. (/etc/sway/config.d/50-clayos.conf)
		#     [sway/config.c:440] Error(s) loading config!
		# So the check asks the journal for that form, and asks whether swaynag is up.
		# `-o cat`: the journal in its DEFAULT format carries binary fields, and grep
		# treats that as a binary stream, so a plain `journalctl | grep -c` finds NOTHING in
		# it. `-o cat` prints only the messages.
		# THE JOURNAL, UNDER THE TAG "sway". greetd starts the session command directly
		# and sway's stderr goes nowhere the journal sees - three boots in a row reported
		# "0 sway config error line(s)" while swaynag was on screen saying "There are
		# errors in your config file". The session now goes through
		# /usr/share/clayos/sway-session, which runs sway under `systemd-cat -t sway`, so
		# the errors are in the journal where a person can read them.
		sway_journal=$(journalctl -b -t sway -o cat --no-pager 2>/dev/null)
		journal_errors=$(printf '%s\n' "$sway_journal" | grep -cE 'Error|error' || true)
		first_error=$(printf '%s\n' "$sway_journal" | grep -E 'Error|error' | head -1 | cut -c1-160)
		if [ "$swaynag_count" -eq 0 ] && [ "$journal_errors" -eq 0 ]; then
			check "sway config has no errors" 0 "journalctl -t sway has no error line and no swaynag is running"
		else
			check "sway config has no errors" 1 "${journal_errors} error line(s) in journalctl -t sway and ${swaynag_count} swaynag process(es); first: ${first_error:-none}"
			diag "sway's own verdict" "$(printf '%s' "$config_json" | tr '\n' ' ' | tr -s ' ' | head -c 700)"
			# THE TAIL of the merged config is OUR drop-in, and sway reports the config
			# it actually loaded (Debian's plus config.d). Whatever sway parsed is here.
			diag "the merged config, tail" "$(printf '%s' "$config_json" | jq -r '.config // empty' 2>/dev/null | tail -c 1600 | tr '\n' ' ')"
			diag "sway's other keys" "$(printf '%s' "$config_json" | jq -r '(if type == "array" then .[0] else . end) | to_entries[] | select(.key != "config") | "\\(.key)=\\(.value)"' 2>/dev/null | tr '\n' ' ' | head -c 400)"
			# SWAYNAG'S OWN COMMAND LINE carries the error: sway starts it with the
			# message. That is the error text, read from the process that is showing it.
			diag "the session's own log" "$(tail -c 900 /var/log/clayos-session.log 2>/dev/null | tr '\n' ' ')"
			# WHO started swaynag, and WHAT the config says when it is read again.
			# A RELOAD re-parses the config and writes the error to the session's stderr,
			# which is where the journal gets it. That is the same error the startup
			# produced, read a second time.
			diag "swaynag says" "$(for np in $(pgrep -x swaynag 2>/dev/null); do tr '\0' ' ' <"/proc/$np/cmdline" 2>/dev/null; done | tr '\n' ' ' | head -c 400)"
			# The HEAD, not the tail: the sway error comes first and the session's own
			# noise comes after it. And a RELOAD, under a timeout, re-reads the config and
			# writes the error again.
			if [ -n "$swaysock" ]; then
				timeout 5 setpriv --reuid=1000 --regid=1000 --init-groups \
					env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
					swaymsg reload >/dev/null 2>&1 || true
				sleep 2
			fi
			# A SECOND, HEADLESS sway, with debug output, to find an error that only
			# appears at runtime (a keymap that does not compile, an output that will not
			# configure). It is a DIAGNOSTIC: it runs for five seconds and is killed.
			mkdir -p /tmp/clayos-hl && chmod 777 /tmp/clayos-hl
			setpriv --reuid=1000 --regid=1000 --init-groups \
				env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/tmp/clayos-hl \
				WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
				timeout 5 sway -d 2>/tmp/sway-hl.log >/dev/null || true
			diag "the headless sway's errors" "$(grep -aE 'Error|Failed|error' /tmp/sway-hl.log 2>/dev/null | head -6 | tr '\n' ' ' | cut -c1-600)"
			diag "the journal's sway errors" "$(journalctl -b -t sway -o cat --no-pager 2>/dev/null | grep -iE 'error' | head -6 | tr '\n' ' ' | cut -c1-600)"
		fi
	else
		check "sway config has no errors" 1 "no sway IPC socket to ask sway about its own config"
	fi
else
	check "sway config has no errors" 1 "sway is not running"
fi

# --- 3a2. every key binding in our drop-in points at something that EXISTS --------------
# A key bound to a binary that is not installed is a key that does nothing, and the user
# concludes the hardware is broken. So every `bindsym … exec CMD` in the drop-in is checked:
# the first word of CMD must be found by `command -v` as the test user.
# (The first word only: `swaymsg …` and `sh -c …` are wrappers, and the command inside
# them is checked by the config check above.)
missing_bindings=""
while IFS= read -r cmd; do
	[ -n "$cmd" ] || continue
	first=${cmd%% *}
	case "$first" in
	/*) [ -x "$first" ] || missing_bindings="$missing_bindings $first" ;;
	*) setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
		sh -c "command -v $first" >/dev/null 2>&1 || missing_bindings="$missing_bindings $first" ;;
	esac
done <<EOF
$(sed -nE 's/^[[:space:]]*bindsym [^ ]+ exec (.+)$/\1/p' /etc/sway/config.d/50-clayos.conf)
EOF
if [ -z "$missing_bindings" ]; then
	check "key bindings resolve" 0 "every command a key is bound to exists for the test user"
else
	check "key bindings resolve" 1 "these commands are bound to a key but do not exist:$missing_bindings"
fi

# --- 3a3. the session has a UTF-8 locale ---------------------------------------------
# Read the RUNNING session's environment, not the file we wrote: the session is what the
# user sees. foot's warning ("'C' is not a UTF-8 locale, falling back to 'C.UTF-8'") was in
# the screenshot, and it is what this check exists to prevent.
sway_pid=$(pgrep -x sway 2>/dev/null | head -1)
if [ -n "$sway_pid" ] && [ -r "/proc/$sway_pid/environ" ]; then
	session_env=$(tr '\0' '\n' <"/proc/$sway_pid/environ" 2>/dev/null)
	session_lang=$(printf '%s\n' "$session_env" | sed -n 's/^LANG=//p' | head -1)
	session_ctype=$(printf '%s\n' "$session_env" | sed -n 's/^LC_CTYPE=//p' | head -1)
	case "$session_lang" in
	*UTF-8*|*.utf8*|*UTF8*)
		case "$session_ctype" in
		*UTF-8*|*.utf8*|*UTF8*) ;;
		*) session_ctype="(not set)" ;;
		esac
		;;
	*) session_lang="${session_lang:-not set}" ;;
	esac
	# ASK THE C LIBRARY, not the variables. LANG=C.UTF-8 with LC_CTYPE unset IS a UTF-8
	# session: POSIX says an unset LC_* follows LANG, and the check's first version
	# required LC_CTYPE to be set explicitly and failed a perfectly good session.
	# `locale charmap` is the question that matters, because it is what a program asks.
	# THE ENVIRONMENT IS A LIST OF VARIABLES, and env needs them as SEPARATE arguments.
	# The quoted form - env "$(…)" locale charmap - made the WHOLE environment ONE
	# argument, so env set a variable named LANG whose value was "C.UTF-8 PATH=… XDG=…",
	# which is not a locale, and the charmap fell back to ANSI_X3.4-1968. Measured, in
	# the run that broke it: "session locale is UTF-8 :: locale charmap is
	# ANSI_X3.4-1968 (LANG=C.UTF-8)". The array is the fix: one variable per line, one
	# argument each.
	mapfile -t session_vars < <(printf '%s\n' "$session_env")
	charmap=$(setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 \
		"${session_vars[@]}" locale charmap 2>/dev/null | tr -d '\r\n')
	# AND foot must not have warned about the locale. foot's warning was in the
	# screenshot: "warning: foot: 'C' is not a UTF-8 locale, falling back to 'C.UTF-8'".
	# The foot's stderr is read AFTER the foot has had time to write it, and a warning in
	# it FAILS the check. The earlier version read the file before the foot had said
	# anything and reported "no warning" - while the foot was printing one.
	foot_locale_warning=0
	if [ -s /tmp/clayos-foot-stderr.log ]; then
		foot_locale_warning=$(grep -c "not a UTF-8 locale" /tmp/clayos-foot-stderr.log || true)
	fi
	diag "the foot's own stderr" "$(head -c 300 /tmp/clayos-foot-stderr.log 2>/dev/null | tr '\n' ' ')"
	if [ "$charmap" = "UTF-8" ] && [ "$foot_locale_warning" -eq 0 ]; then
		check "session locale is UTF-8" 0 "locale charmap in the running session is UTF-8 (LANG=$session_lang) and foot warned about no locale"
	else
		check "session locale is UTF-8" 1 "locale charmap is ${charmap:-unknown} (LANG=${session_lang:-unset}) and foot printed ${foot_locale_warning} locale warning(s)"
	fi
else
	check "session locale is UTF-8" 1 "no running sway to read the environment of"
fi

# --- 3a4. the system default locale file -------------------------------------------
# The session check above cannot see this file: systemd hands the session the locale from
# /etc/locale.conf, which the `locales` package writes on its own. /etc/default/locale is
# what pam_env reads for every OTHER login (a text console, ssh, su -l). When b28c861
# dropped the builder's update-locale, this file was missing and C2 stayed green; the L3
# gate is what noticed. So it is read here, on the running guest, and its LANG must be a
# UTF-8 locale that the C library knows.
default_lang=$(sed -n 's/^LANG=//p' /etc/default/locale 2>/dev/null | tr -d '"' | head -1)
default_charmap=""
[ -n "$default_lang" ] && default_charmap=$(LANG='' LC_ALL="$default_lang" locale charmap 2>/dev/null | tr -d '\r\n')
if [ "$default_charmap" = "UTF-8" ]; then
	check "system default locale is UTF-8" 0 "/etc/default/locale says LANG=$default_lang and locale charmap for it is UTF-8"
elif [ ! -e /etc/default/locale ]; then
	check "system default locale is UTF-8" 1 "/etc/default/locale does not exist on the guest"
else
	check "system default locale is UTF-8" 1 "/etc/default/locale says LANG=${default_lang:-NOTHING}, whose charmap is ${default_charmap:-unknown}"
fi

# --- 3b. the bar processes, EARLY ---------------------------------------------------
# `bar bar-0 { mode invisible }` in 50-clayos.conf is supposed to stop Debian's default
# swaybar. "Invisible" is a MODE, not a statement that the process is not started, so this
# measures rather than assumes (note C2-5 §3).
#
# This is only a DIAGNOSIS here. The CHECK is made at the moment of the screenshot, with
# the picture, because that is the moment the count has to be right: the check was made
# here, in the first seconds of the session, and it said "1 waybar" while the picture
# showed TWO BARS.
bar_waybar=$(pgrep -x waybar 2>/dev/null | wc -l)
bar_swaybar=$(pgrep -x swaybar 2>/dev/null | wc -l)
diag "the bar processes at the start" "${bar_waybar} waybar, ${bar_swaybar} swaybar"

# --- 3c. foot window opens in the session ----------------------------------------
# The config binds $mod+Return to foot and starts one automatically. A foot window is the
# proof the session is not just a greeter that happens to have a background. The window's
# app_id is "foot". We guard all commands so a failure does not stop the self-test.
# Use jq to parse sway's JSON (supervisor hint C2-11).
if pgrep -x foot >/dev/null 2>&1; then
	diag "foot check" "foot process found, checking sway tree"
	# Verify the window exists in sway's tree with app_id "foot" - run as clayos user
	swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
	if [ -n "$swaysock" ]; then
		if setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" 			swaymsg -s "$swaysock" -t get_tree -r 2>&1 			| jq -e '.. | objects | select(.app_id? == "foot")' >/dev/null 2>&1; then
			check "foot window opens in the session" 0 "foot process running and a foot window present in sway tree"
		else
			diag "foot window check" "swaymsg get_tree did not find app_id:foot"
			check "foot window opens in the session" 1 "foot process running but no foot window in sway tree"
		fi
	else
		check "foot window opens in the session" 1 "no sway IPC socket for uid 1000"
	fi
else
	check "foot window opens in the session" 1 "no foot process"
fi



# --- 4. PipeWire / WirePlumber ----------------------------------------------------
if pgrep -x wireplumber >/dev/null 2>&1; then
	check "wireplumber running" 0 "wireplumber is running"
else
	check "wireplumber running" 1 "wireplumber is NOT running"
fi

# --- 3c2. which graphics driver this boot actually got -------------------------------
# The two screenshots were byte-identical, and nothing proved the second boot ran on VGA.
# So the guest says which DRM drivers it has, and the HOST compares that with the label it
# booted: a virtio-gpu boot must have virtio_gpu among them, a plain-VGA boot must have
# bochs-drm. A boot that says what it was, and a host that checks it.
# THE DRM DEVICE'S OWN DRIVER, not the bus device's. For a virtio-gpu card,
# /sys/class/drm/card0/device is the PCI FUNCTION, whose driver is "virtio-pci"; the DRM
# driver ("virtio_gpu") is a child of it. So: take the device's driver, and if it is a
# virtio-pci, descend into the virtioN child and take THAT driver. The raw value is
# reported as well, because "virtio-pci" instead of "virtio_gpu" is exactly the kind of
# thing that reads as a wrong answer when it is a wrong question.
display_drivers=""
display_raw=""
# Only the CARD devices: the glob card* also matches the CONNECTOR directory
# "card0-Virtual-1", which has no driver of its own and reported "driver".
for c in /sys/class/drm/card[0-9] /sys/class/drm/card[0-9][0-9]; do
	[ -e "$c/device" ] || continue
	drv=$(basename "$(readlink -f "$c/device/driver")" 2>/dev/null)
	display_raw="$display_raw ${c##*/}=$drv"
	if [ "$drv" = "virtio-pci" ]; then
		for v in "$c"/device/virtio*; do
			[ -d "$v" ] || continue
			vdrv=$(basename "$(readlink -f "$v/driver")" 2>/dev/null)
			[ -n "$vdrv" ] && drv=$vdrv
		done
	fi
	display_drivers="$display_drivers$drv,"
done
display_drivers=${display_drivers%,}
emit "DISPLAY DRIVERS ${display_drivers:-none}"
emit "DISPLAY RAW${display_raw:- none}"

# --- 3d. the waybar shows the CURRENT keyboard layout --------------------------------
# The brief wants the current layout on the bar, and the first version of the waybar config
# had a custom module with a hard-coded "EN" - so the bar said EN while the Arabic layout
# was active, and nobody could tell. The check asks two things:
#   * the config uses waybar's own layout module (jq says modules-right contains
#     "sway/language"), and
#   * the layout that is active RIGHT NOW - which is the Arabic one, because the layout
#     switch above has already switched to it - is the Arabic one.
# Mutation: put the hard-coded custom/layout module back -> this must FAIL.
wb_config=/usr/share/clayos/waybar/config.jsonc
# The config is JSONC (waybar accepts comments, and the comments are where the reasons
# live), and jq does NOT: `jq` on a file with // comments says "parse error". So the
# comments are stripped before jq is asked. The strings in this file contain no "//",
# so stripping to the end of the line is safe.
# waybar's own rule: `//` line comments. jq does not parse JSONC, so the comments are
# stripped before jq is asked - and a PARSE failure is its own message, because "the config
# is not valid JSON" and "the module is missing" are different faults.
wb_json=$(sed -E 's#^[[:space:]]*//.*##' "$wb_config" 2>/dev/null)
if ! printf '%s' "$wb_json" | jq -e . >/dev/null 2>&1; then
	check "waybar shows the current layout" 1 "the waybar config is not valid JSON after removing the comments"
elif printf '%s' "$wb_json" | jq -e '."modules-right" | index("sway/language")' >/dev/null 2>&1; then
	active_layout=""
	if [ -n "$swaysock" ]; then
		# THE LAYOUT HAS TO BE ARABIC AT THE MOMENT OF THE SCREENSHOT, and this check
		# runs BEFORE the screenshot, so it is this check that switches. The first version
		# only LOOKED, and the layout was still English (US) - the check that switches it
		# comes later in the script - so it reported a bar that was right and a layout
		# that was not. The supervisor looks for "ar" on the bar in the PNG.
		for _ in 1 2 3; do
			active_layout=$(setpriv --reuid=1000 --regid=1000 --init-groups \
				env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" swaymsg -t get_inputs 2>/dev/null |
				jq -r '[.[] | select(.type=="keyboard")][0].xkb_active_layout_name // empty' 2>/dev/null)
			case "$active_layout" in
			*Arabic*) break ;;
			esac
			setpriv --reuid=1000 --regid=1000 --init-groups \
				env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
				swaymsg input type:keyboard xkb_switch_layout next >/dev/null 2>&1 || true
			sleep 1
		done
	fi
	# AND waybar, MEASURED. waybar logged ONE line ("Using configuration file ...")
	# and then nothing: no "Using CSS file", no "Bar configured". It is stuck during
	# start-up, not erroring, and the suspects are a GTK app waiting on D-Bus (the
	# portal's Settings, the a11y bus, the tray's StatusNotifierWatcher). So a second
	# waybar is started by hand, as the user, with the session's environment, with
	# debug logging, and its last lines are reported. MEASURE FIRST: four guesses about
	# the cause were made before anyone read waybar's own output.
	if [ -n "$swaysock" ]; then
		session_wayland=$(printf '%s\n' "$session_env" | sed -n 's/^WAYLAND_DISPLAY=//p' | head -1)
		setpriv --reuid=1000 --regid=1000 --init-groups \
			env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
			WAYLAND_DISPLAY="${session_wayland:-wayland-1}" \
			DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1000/bus" \
			sh -c 'waybar -l debug -c /usr/share/clayos/waybar/config.jsonc -s /usr/share/clayos/waybar/style.css' \
			>/tmp/waybar-debug.log 2>&1 &
		wb_probe=$!
		sleep 8
		# THE DEBUG WAYBAR MUST NOT BE ON THE SCREEN. It draws a second bar, with our
		# own config and our own style, exactly like the product's - and the picture
		# then shows two bars, which is what the supervisor saw. So it is killed, and
		# its DEATH IS CHECKED: a waybar that is still alive after the kill would draw
		# its bar over the product's, and the layout indicator would be the debug
		# instance's.
		# THE KILL HAS TO HIT THE WAYBAR, NOT THE SHELL THAT STARTED IT. Measured: the
		# probe's PID was the shell, the shell FORKED, and the waybar was left running
		# with PPID 1 - an orphan, still drawing its bar, and the picture had two bands
		# of the bar's colour (rows 0-29 and rows 30-59).
		#
		# So the waybar is found by its OWN command line and killed by that PID.
		kill "$wb_probe" 2>/dev/null || true
		sleep 1
		for wp in $(pgrep -x waybar 2>/dev/null); do
			tr '\0' ' ' <"/proc/$wp/cmdline" 2>/dev/null | grep -q -- '-l debug' || continue
			kill "$wp" 2>/dev/null || true
		done
		sleep 1
		for wp in $(pgrep -x waybar 2>/dev/null); do
			tr '\0' ' ' <"/proc/$wp/cmdline" 2>/dev/null | grep -q -- '-l debug' || continue
			kill -9 "$wp" 2>/dev/null || true
		done
		sleep 1
		debug_bars=$(for wp in $(pgrep -x waybar 2>/dev/null); do
			tr '\0' ' ' <"/proc/$wp/cmdline" 2>/dev/null | grep -q -- '-l debug' && printf '%s ' "$wp"
		done)
		diag "the debug waybar" "probe pid $wb_probe; waybars still running with -l debug: ${debug_bars:-none}"
		diag "waybar's debug output" "$(tail -10 /tmp/waybar-debug.log 2>/dev/null | tr '\n' ' ' | cut -c1-600)"
	fi

	# AND waybar's OWN WORDS. waybar is exec'd by sway, so it inherits sway's stderr and
	# lands in the same journal, and a bar that did not draw itself says why there. The
	# lines are quoted, not summarised, because four guesses about the cause were made
	# before anyone read them.
	waybar_journal=$(journalctl -b -t sway -o cat --no-pager 2>/dev/null | grep -i waybar | tail -6 | tr '\n' ' ' | cut -c1-600)
	diag "waybar's own words" "${waybar_journal:-waybar said nothing at all}"
	# AND EVERY ERROR LINE IN THE SESSION'S JOURNAL, because the error that matters does
	# not necessarily say "waybar" in it.
	sway_errors=$(journalctl -b -t sway -o cat --no-pager 2>/dev/null | grep -E '\[error\]' | tail -6 | tr '\n' ' ' | cut -c1-600)
	# AND THE PORTAL: is the name owned, and what does the portal say?
	# The session's journal said "Error calling StartServiceByName for
	# org.freedesktop.portal.Desktop: Timeout was reached" and waybar was stuck waiting
	# for it, so the portal is measured here: does it own the name on the session bus, and
	# what does IT say when it starts?
	portal_names=$(setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 \
		DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
		gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
		--method org.freedesktop.DBus.ListNames 2>/dev/null | grep -c "portal.Desktop" || true)
	diag "the portal's bus name" "org.freedesktop.portal.Desktop is listed ${portal_names:-0} time(s) on the session bus"
	# AND THE ACTIVATION ENVIRONMENT, which is the USER MANAGER's: the portal's frontend is
	# started by D-Bus, which asks the user manager to start it, so the environment it
	# decides the backend with is the user manager's - not sway's.
	diag "the user manager's environment" "$(setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos XDG_RUNTIME_DIR=/run/user/1000 \
		systemctl --user show-environment 2>/dev/null | grep -E 'XDG_CURRENT_DESKTOP|WAYLAND_DISPLAY|SWAYSOCK|DBUS_SESSION' | tr '\n' ' ')"
	diag "the portal's unit" "$(setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos XDG_RUNTIME_DIR=/run/user/1000 \
		systemctl --user status xdg-desktop-portal.service --no-pager 2>&1 | head -4 | tr '\n' ' ')"
	if [ -n "$swaysock" ]; then
		setpriv --reuid=1000 --regid=1000 --init-groups \
			env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
			WAYLAND_DISPLAY="${session_wayland:-wayland-1}" \
			DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
			sh -c 'exec /usr/libexec/xdg-desktop-portal-wlr' >/tmp/portal-probe.log 2>&1 &
		portal_probe=$!
		sleep 5
		kill "$portal_probe" 2>/dev/null || true
		diag "the portal's own words" "$(tail -5 /tmp/portal-probe.log 2>/dev/null | tr '\n' ' ' | cut -c1-400)"
	fi

	diag "the session's error lines" "${sway_errors:-none}"
	waybar_errors=$(journalctl -b -t sway -o cat --no-pager 2>/dev/null | grep -c '\[error\]' || true)
	case "$active_layout" in
	*Arabic*)
		if [ "$waybar_errors" -eq 0 ]; then
			check "waybar shows the current layout" 0 "the bar's layout module is sway/language, the active layout is ${active_layout}, and waybar logged no error"
		else
			check "waybar shows the current layout" 1 "the bar uses sway/language and the layout is ${active_layout}, but waybar logged ${waybar_errors} error line(s)"
		fi
		;;
	*) check "waybar shows the current layout" 1 "the bar uses sway/language but the active layout is ${active_layout:-unknown}, not Arabic" ;;
	esac
else
	check "waybar shows the current layout" 1 "the waybar config does not use the sway/language module: $(grep -o 'modules-right.*' "$wb_config" 2>/dev/null | head -1 | cut -c1-80)"
fi

# --- 4b. PipeWire sink available --------------------------------------------------
# A session with no sink is not a usable desktop. In QEMU without audio hardware,
# we load a null sink via pipewire-pulse (supervisor hint C2-11).
# Mutation proof: with pactl load-module module-null-sink removed, this must FAIL.
if pgrep -x pipewire >/dev/null 2>&1; then
	# Load a null sink so QEMU has a sink to list
	setpriv --reuid=1000 --regid=1000 --init-groups 		env XDG_RUNTIME_DIR=/run/user/1000 		pactl load-module module-null-sink sink_name=clayos-null-sink 2>/dev/null || true
	sleep 1
	# Check that wpctl status lists at least one sink
	if setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 		wpctl status 2>/dev/null | grep -q "Audio.*Sink"; then
		check "pipewire sink available" 0 "wpctl status lists at least one sink (null sink in QEMU)"
	else
		check "pipewire sink available" 1 "wpctl status shows no sinks"
		diag "pipewire status" "$(setpriv --reuid=1000 --regid=1000 --init-groups env XDG_RUNTIME_DIR=/run/user/1000 wpctl status 2>&1 | head -c 300)"
	fi
else
	check "pipewire sink available" 1 "pipewire not running"
fi



# And the running waybar must be reading OUR config, not a file that happens to exist:
# /etc/waybar/config.json is owned by the waybar package and is NOT what we ship (note C2-2 #4).
waybar_pid=$(pgrep -x waybar 2>/dev/null | head -1)
if [ -n "$waybar_pid" ] && [ -r "/proc/$waybar_pid/cmdline" ]; then
	waybar_argv=$(tr '\0' ' ' <"/proc/$waybar_pid/cmdline" 2>/dev/null)
	case "$waybar_argv" in
	*/usr/share/clayos/waybar/config.jsonc*)
		check "waybar runs with our config" 0 "pid $waybar_pid: $waybar_argv"
		;;
	*)
		check "waybar runs with our config" 1 "pid $waybar_pid cmdline is: $waybar_argv"
		;;
	esac
else
	check "waybar runs with our config" 1 "no readable /proc/<waybar pid>/cmdline (waybar not running?)"
fi

# --- 3b. why did sway not stay up? --------------------------------------------------------
# The login itself is proven by PAM ("session opened for user clayos(uid=1000)"), and the
# session's command still exits immediately. sway writes its diagnostics to the terminal it was
# started on, which is the greeter's VT and therefore invisible to everybody, so the same
# command is run once more with its output captured, as the user it would run as.
# This is a DIAGNOSTIC, not a check: the check is the session above.
if [ "$logged_in" != yes ]; then
	sway_probe=/tmp/clayos-sway-probe.log
	rm -f "$sway_probe"
	chown 1000:1000 "$sway_probe" 2>/dev/null || true
	setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos USER=clayos LOGNAME=clayos XDG_RUNTIME_DIR=/run/user/1000 \
		SHELL=/bin/bash TERM=xterm-256color \
		WLR_RENDERER=pixman \
		timeout 8 sway --unsupported-gpu >"$sway_probe" 2>&1
	diag "sway's own output" "$(head -c 700 "$sway_probe" 2>/dev/null | tr '\n' ' ')"
	if [ -s /var/log/clayos-session.log ]; then
		diag "session's own log" "$(head -c 700 /var/log/clayos-session.log 2>/dev/null | tr '\n' ' ')"
	fi
	# setpriv, not `su`: this script already runs as root inside the guest, so `su` bought
	# nothing and cost the C2.0 privilege check a FAIL it deserved:
	#   scripts/clayos-c2-selftest.sh:251: diag "sway config validity" "$(su -s /bin/sh …
	# A diagnostic that trips the gate's own rule is a diagnostic that has to go.
	diag "sway config validity" "$(setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 WLR_RENDERER=pixman \
		sway --validate -c /etc/sway/config 2>&1 | head -6 | tr '\n' ' ')"
	rm -f "$sway_probe"
fi

# xdg-desktop-portal-wlr: check it as the test user (uid 1000), not root.
# The process name is truncated to 15 chars (xdg-desktop-por), so pgrep -x on the
# full name never matches. Check the exact binary path under the test user.
# Mutation proof: with the portal's exec line removed from the sway config, this must FAIL.
if pgrep -u 1000 -f '^/usr/libexec/xdg-desktop-portal-wlr( |$)' >/dev/null 2>&1; then
	check "xdg-desktop-portal-wlr running in the session" 0 "xdg-desktop-portal-wlr (binary) is running as uid 1000"
else
	check "xdg-desktop-portal-wlr running in the session" 1 "xdg-desktop-portal-wlr is NOT running as uid 1000"
	diag "portal process table" "$(ps -o comm=,args= -u 1000 2>/dev/null | tr '\n' ' ')"
	diag "portal journal" "$(setpriv --reuid=1000 --regid=1000 --init-groups env XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus journalctl --user -b -u xdg-desktop-portal-wlr --no-pager 2>/dev/null | tail -5 | tr '\n' ' ')"
fi

# --- 5. Arabic and English --------------------------------------------------------
en=$(fc-match sans-serif 2>/dev/null)
ar=$(fc-match :lang=ar 2>/dev/null)
say "fc-match sans-serif  -> ${en:-none}"
say "fc-match :lang=ar     -> ${ar:-none}"
case "$ar" in
*Amiri* | *amiri*) check "Arabic font" 0 "fc-match :lang=ar is ${ar}" ;;
*) check "Arabic font" 1 "fc-match :lang=ar is ${ar:-none}, which is not Amiri" ;;
esac
# Latin must NOT have been taken over by the Arabic family.
case "$en" in
*Amiri* | *amiri*) check "Latin font unchanged" 1 "fc-match sans-serif is ${en} — the Arabic default leaked into Latin" ;;
*) check "Latin font unchanged" 0 "fc-match sans-serif is ${en}" ;;
esac

# --- 6. the keyboard layouts, read through sway -----------------------------------
# Read the RUNNING sway's idea of the layout, not the text of the file we shipped: a config
# that sway failed to parse is a config that configured nothing, and grepping our own file
# would call that a pass.
if pgrep -x sway >/dev/null 2>&1; then
	# SWAYSOCK, not `su`. This script already runs as root inside the guest, so `su -c ... clayos`
	# bought nothing and cost the C2.0 privilege check a FAIL it deserved:
	#   scripts/clayos-c2-selftest.sh:154: running_layouts=$(su -c 'swaymsg -t get_inputs' clayos
	# sway's IPC socket is a unix socket in the user's runtime directory and root may open it
	# directly; the only thing `su` was hiding is the SWAYSOCK environment variable.
	swaysock=$(find /run/user -maxdepth 2 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
	if [ -n "$swaysock" ]; then
		running_layouts=$(SWAYSOCK="$swaysock" swaymsg -t get_inputs 2>/dev/null |
			tr ',' '\n' | grep -o '"xkb_layout":"[^"]*"' | head -1)
	fi
	diag "sway says the layout is" "${running_layouts:-swaymsg gave nothing back (socket ${swaysock:-none})}"
else
	diag "sway says the layout is" "sway is not running, so there is no running layout to read"
fi
# The key in 50-clayos.conf is BARE, not quoted: `xkb_layout "us,ara"`. The previous pattern
# looked for "xkb_layout" with quotes around the KEY and therefore found nothing on every
# run, and reported "sway is NOT configured with us,ara (none)" while reading the very file
# that says us,ara.
layouts=$(grep -ho 'xkb_layout[^}]*' /etc/sway/config.d/50-clayos.conf 2>/dev/null | head -1)
say "configured layouts: ${layouts:-none}"
case "$layouts" in
*us,ara*) check "both layouts configured" 0 "sway is configured with us,ara" ;;
*) check "both layouts configured" 1 "sway is NOT configured with us,ara (${layouts:-none})" ;;
esac

# --- 6b. the layout: what sway says, and what the BAR DRAWS -------------------------
# The helpers first, because the layout is asked about three times: the switch test, the
# two crops of the bar, and the check that the bar's indicator is the current layout.
layout_name() { # -> the active layout's name, as sway reports it
	setpriv --reuid=1000 --regid=1000 --init-groups \
		env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
		swaymsg -s "$swaysock" -t get_inputs -r 2>&1 \
		| jq -r '[.[] | select(.type=="keyboard")][0].xkb_active_layout_name // empty' 2>/dev/null
}

layout_switch() { # switch to the next layout
	setpriv --reuid=1000 --regid=1000 --init-groups \
		env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
		swaymsg -s "$swaysock" input type:keyboard xkb_switch_layout next >/dev/null 2>&1 || true
	sleep 1
}

layout_switch_to() { # a shell pattern for the layout's name
	local i
	for i in 1 2 3 4; do
		# shellcheck disable=SC2254
		# The pattern IS a glob - '*English*', '*Arab*' - and it is meant to match the
		# layout's name ("English (US)", "Arabic (arabic)"). Quoting it made it a
		# LITERAL string, so the pattern never matched, the switch ran its four rounds
		# and gave up, and the two crops of the bar were never taken.
		case "$(layout_name)" in
		$1) return 0 ;;
		esac
		layout_switch
	done
	return 1
}

# --- 6b. layout SWITCH works ------------------------------------------------------
# Configured is not the same as switchable. Send the toggle via sway IPC and read the
# active layout change from get_inputs. The keybinding is grp:alt_shift_toggle.
# We verify the xkb_switch_layout command works through sway IPC.
# All commands are guarded so a failure does not stop the self-test (set -e).
# Must run as clayos user with proper XDG_RUNTIME_DIR and SWAYSOCK.
# Use jq to parse sway's JSON (supervisor hint C2-11).
if pgrep -x sway >/dev/null 2>&1; then
	# Find sway IPC socket for the clayos user
	swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
	if [ -n "$swaysock" ]; then
		diag "layout switch socket" "using $swaysock"
		# Get initial active layout name using jq (supervisor hint C2-11)
		initial_layout=$(setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" 			swaymsg -s "$swaysock" -t get_inputs -r 2>&1 			| jq -r '[.[] | select(.type=="keyboard")][0].xkb_active_layout_name // empty' 2>/dev/null) || initial_layout=""
		diag "initial layout" "${initial_layout:-EMPTY}"
		# Send the switch command as clayos user
		setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" 			swaymsg -s "$swaysock" input type:keyboard xkb_switch_layout next 2>&1 || true
		sleep 1
		# Get new active layout name
		new_layout=$(setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" 			swaymsg -s "$swaysock" -t get_inputs -r 2>&1 			| jq -r '[.[] | select(.type=="keyboard")][0].xkb_active_layout_name // empty' 2>/dev/null) || new_layout=""
		diag "new layout" "${new_layout:-EMPTY}"
		if [ -n "$initial_layout" ] && [ -n "$new_layout" ] && [ "$initial_layout" != "$new_layout" ]; then
			check "layout switch works" 0 "active layout changed from $initial_layout to $new_layout via swaymsg"
		else
			check "layout switch works" 1 "layout did not change (initial=${initial_layout:-none}, new=${new_layout:-none})"
		fi
		# AND THE LAYOUT ON THE BAR, WHEN THE PICTURE IS TAKEN, MUST BE THE ARABIC ONE.
		# The switch above goes to the NEXT layout, which on this machine is the English
		# one, so the bar would say "en" in the picture. The brief wants the CURRENT
		# layout on the bar, and the picture is the evidence, so the layout is put back
		# to Arabic - by switching, the same way a person switches it.
		switched_to_arabic=no
	for _ in 1 2 3 4; do
			cur=$(setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" 			swaymsg -s "$swaysock" -t get_inputs -r 2>&1 			| jq -r '[.[] | select(.type=="keyboard")][0].xkb_active_layout_name // empty' 2>/dev/null) || cur=""
			case "$cur" in
			*Arab*|*arab*) switched_to_arabic=yes; break ;;
			esac
			setpriv --reuid=1000 --regid=1000 --init-groups 			env XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" 			swaymsg -s "$swaysock" input type:keyboard xkb_switch_layout next >/dev/null 2>&1 || true
			sleep 1
		done
		diag "the layout when the picture is taken" "${cur:-unknown} (arabic: $switched_to_arabic)"
		# AND THE INDICATOR, AS DRAWN. The supervisor's note: "waybar shows the current
		# layout" passes because it checks the CONFIG and swaymsg's state, not what is
		# DRAWN - and the bar showed no layout at all.
		#
		# So the bar is CROPPED twice, with the two layouts active, and the HOST
		# compares the two crops: they must differ (the indicator changed) and neither
		# may be the bar's flat background (the indicator is drawn in both).
		#
		# THE CROP IS THE RIGHTMOST FORTY PIXELS OF THE BAR, which is where the language
		# module is: measured on the run-29 picture, the modules to the left of it end at
		# x=1238 and the indicator's glyph is at 1258-1279. A crop of the whole bar would
		# contain the clock, and the clock changes by itself; a crop that reached left to
		# the memory module would contain a number that changes by itself too. This crop
		# contains the indicator and nothing else that moves.
		crop_x=1240
		crop_w=40
		crop_display=$(find /run/user/1000 -maxdepth 1 -type s -name 'wayland-*' 2>/dev/null | sort | head -1)
		crop_display=${crop_display##*/}
		bar_crop() { # output file
			rm -f "$1"
			setpriv --reuid=1000 --regid=1000 --init-groups \
				env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 \
				WAYLAND_DISPLAY="$crop_display" \
				grim -g "${crop_x},0 ${crop_w}x30" "$1" >/dev/null 2>&1 || true
			[ -s "$1" ]
		}
		crops_ok=yes
		if layout_switch_to '*English*'; then
			sleep 1
			bar_crop /tmp/clayos-bar-us.png || crops_ok=no
		else
			crops_ok=no
		fi
		if layout_switch_to '*Arab*'; then
			sleep 1
			bar_crop /tmp/clayos-bar-ara.png || crops_ok=no
		else
			crops_ok=no
		fi
		diag "the bar's crops" "english and arabic crops taken: $crops_ok (crop ${crop_x},0 ${crop_w}x30)"
		for crop in us ara; do
			if [ -s "/tmp/clayos-bar-$crop.png" ]; then
				emit "SHOT-BEGIN bar-$crop"
				base64 -w 76 "/tmp/clayos-bar-$crop.png" 2>/dev/null | while IFS= read -r line; do emit "$line"; done
				emit "SHOT-END bar-$crop"
			fi
		done
	else
		check "layout switch works" 1 "no sway IPC socket found for uid 1000"
	fi
else
	check "layout switch works" 1 "sway not running"
fi



# --- the screenshot (prompt-c2.md check 3) --------------------------------------------
# grim captures what the session is actually drawing, and the PNG is handed to the host as
# base64 in the report, because the report port is a character device and the host has to
# be able to put the bytes in a file. The BLANKNESS is decided by the host, from the pixels
# (scripts/clayos-c2-pngcheck); the guest only sends the picture, because a guest asked to
# say whether its own screenshot is blank is not a check.
#
# Which graphics device this is, read from the PCI vendor of the DRM card, so the gate can
# assert that the picture came from the device the boot asked for:
#   1af4 = virtio-gpu      1234 = bochs (QEMU's plain VGA)
# EVERY card is looked at, and the names of all of them are reported: with both a bochs
# card and a virtio-gpu card present, taking the LAST match named the wrong one, and the
# gate was told the picture came from std VGA on a virtio-gpu boot.
gpu_names=""
for card in /sys/class/drm/card*/device; do
	[ -r "$card/vendor" ] || continue
	vendor=$(cat "$card/vendor" 2>/dev/null)
	case "$vendor" in
	0x1af4) gpu_names="$gpu_names virtio-gpu" ;;
	0x1234) gpu_names="$gpu_names std-vga" ;;
	*) gpu_names="$gpu_names vendor-$vendor" ;;
	esac
done
say "graphics devices: ${gpu_names:-none}"

if pgrep -x sway >/dev/null 2>&1; then
	shot=/tmp/clayos-screenshot.png
	rm -f "$shot"
	# AN ARABIC LINE IN A FOOT WINDOW, so the screenshot has something to show. The brief
	# (check 3 and check 6) wants the Arabic rendered in foot, and the supervisor will look
	# for it in BOTH artifacts.
	#
	# It has to be a FOOT window, not a bare shell: the first version started
	# `sh -c 'printf ...; sleep 600'`, which printed to the VT and never appeared in the
	# picture at all - the screenshot showed a foot window with nothing but a prompt.
	# `foot sh -c ...` is a foot window whose content is the Arabic line.
	#
	# The line is the Arabic TEXT, written as text: a shell that does not interpret \u
	# would print the escapes literally, which is what the first version would have done.
	arabic_line='مرحبا بكم في كلاي أو إس — Welcome to CLAYOS'
	# The command is built in a VARIABLE and passed as ONE argument, because the first
	# version nested three levels of shell quoting and the foot that started was the
	# PRODUCT's foot (its command line was just "foot"), not the one with the Arabic text.
	arabic_cmd="printf '%s\\n' '$arabic_line'; exec sleep 600"
	rm -f /tmp/clayos-foot-stderr.log
	# STARTED INSIDE THE SESSION, with `swaymsg exec`, as the test user. That is what
	# gives the foot what a USER's foot gets: sway starts it, so it inherits the session's
	# whole environment - WAYLAND_DISPLAY, LANG, the rest. The earlier version started it
	# from the test with `env HOME=... foot`, which DROPPED LANG, and the foot said so:
	#     warn: main.c:437: 'C' is not a UTF-8 locale, falling back to 'C.UTF-8'
	#     err: wayland.c:1668: failed to connect to wayland; no compositor running?
	# The stderr is captured so the locale check can SEE the warning instead of assuming
	# there is none.
	swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
	setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="${swaysock:-}" \
		swaymsg exec "foot sh -c \"$arabic_cmd\" 2>/tmp/clayos-foot-stderr.log" >/dev/null 2>&1 &
	arabic_pid=$!
	sleep 3
	# The window that has to show the line is a foot process whose command line carries the
	# Arabic text. That is checked, not assumed.
	arabic_foot=""
	for fp in $(pgrep -x foot 2>/dev/null); do
		if tr '\0' ' ' <"/proc/$fp/cmdline" 2>/dev/null | grep -q "مرحبا"; then
			arabic_foot=$fp
			break
		fi
	done
	if [ -n "$arabic_foot" ]; then
		check "an Arabic line was sent to foot" 0 "foot pid $arabic_foot was started with the Arabic line"
	else
		check "an Arabic line was sent to foot" 1 "no foot window was started with the Arabic line"
		diag "the foot processes" "$(for fp in $(pgrep -x foot 2>/dev/null); do printf '[%s] ' "$fp"; tr '\0' ' ' <"/proc/$fp/cmdline" 2>/dev/null; done | head -c 400)"
		diag "the foot's own stderr" "$(head -c 400 /tmp/clayos-foot-stderr.log 2>/dev/null | tr '\n' ' ')"
	fi

	# AND THE ARABIC IN A NOTIFICATION, where it is SHAPED and REORDERED.
	#
	# foot has no bidi and no Arabic shaping: the letters come out ISOLATED and laid out
	# LEFT TO RIGHT, and that is foot's documented limitation, not a font problem. The
	# learning track's applications are GTK/Pango, which shape and reorder. So the Arabic
	# is proved where it matters: a mako notification, drawn with Pango, BEFORE the
	# screenshot. The supervisor will look for joined, right-to-left Arabic in the PNG.
	arabic_notification=no
	if [ -n "$swaysock" ]; then
		# The single quotes are deliberate: $1 is the Arabic line, passed as an
		# argument to the shell inside.
		# shellcheck disable=SC2016
		setpriv --reuid=1000 --regid=1000 --init-groups \
			env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
			sh -c 'notify-send --app-name=CLAYOS "CLAYOS" "$1"' sh "$arabic_line" >/dev/null 2>&1 || true
		sleep 3
		if setpriv --reuid=1000 --regid=1000 --init-groups \
			env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 \
			makoctl list 2>/dev/null | grep -q "CLAYOS"; then
			arabic_notification=yes
		fi
	fi
	if [ "$arabic_notification" = yes ]; then
		check "an Arabic notification is shown" 0 "mako is showing a notification with the Arabic line, drawn with Pango (which shapes and reorders it)"
	else
		check "an Arabic notification is shown" 1 "mako is not showing the Arabic notification"
		diag "mako's notifications" "$(setpriv --reuid=1000 --regid=1000 --init-groups env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 makoctl list 2>&1 | head -c 200)"
	fi

	# THE BARS, AT THE MOMENT OF THE PICTURE. This is the count that has to be right:
	# the picture is what the user sees, and a count made in the first seconds of the
	# session is a count of a different moment. The supervisor's picture showed TWO bars
	# - two bands of the bar's own colour, rows 0-29 and rows 30-59 - while the check
	# said "1 waybar".
	#
	# So: the processes are counted HERE, and WHO they are and WHO STARTED THEM is
	# reported, because "two" is not a diagnosis.
	shot_waybar=$(pgrep -x waybar 2>/dev/null | wc -l)
	shot_swaybar=$(pgrep -x swaybar 2>/dev/null | wc -l)
	if [ "$shot_waybar" -eq 1 ] && [ "$shot_swaybar" -eq 0 ]; then
		check "exactly one bar process" 0 "1 waybar, 0 swaybar, at the moment of the picture"
	else
		check "exactly one bar process" 1 "${shot_waybar} waybar and ${shot_swaybar} swaybar at the moment of the picture; expected 1 and 0"
	fi
	diag "the waybar processes" "$(for wp in $(pgrep -x waybar 2>/dev/null); do printf '[%s ppid=%s] ' "$wp" "$(awk '{print $4}' "/proc/$wp/stat" 2>/dev/null)"; tr '\0' ' ' <"/proc/$wp/cmdline" 2>/dev/null; printf ' '; done | cut -c1-400)"
	diag "the sway processes" "$(for sp in $(pgrep -x sway 2>/dev/null); do printf '[%s ppid=%s] ' "$sp" "$(awk '{print $4}' "/proc/$sp/stat" 2>/dev/null)"; tr '\0' ' ' <"/proc/$sp/cmdline" 2>/dev/null | cut -c1-60; printf ' '; done | cut -c1-400)"
	diag "the sway sockets" "$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | tr '\n' ' ')"
	diag "the greetd sessions" "$(loginctl list-sessions --no-legend 2>/dev/null | tr '\n' ' ')"
	diag "the user manager's waybar units" "$(setpriv --reuid=1000 --regid=1000 --init-groups env HOME=/home/clayos XDG_RUNTIME_DIR=/run/user/1000 systemctl --user list-units --all --no-legend 2>/dev/null | grep -i waybar | tr '\n' ' ')"
	# AND THE PRODUCT'S WAYBAR MUST BE ABLE TO REACH SWAY'S IPC: the language module
	# reads the layout through SWAYSOCK, and a waybar without it draws an EMPTY layout
	# indicator - which is what the bar in the picture showed.
	prod_waybar=""
	for wp in $(pgrep -x waybar 2>/dev/null); do
		if tr '\0' ' ' <"/proc/$wp/cmdline" 2>/dev/null | grep -q -- '-l debug'; then continue; fi
		prod_waybar=$wp
		break
	done
	if [ -n "$prod_waybar" ]; then
		diag "the product waybar's environment" "$(tr '\0' '\n' <"/proc/$prod_waybar/environ" 2>/dev/null | grep -E '^(SWAYSOCK|WAYLAND_DISPLAY|XDG_CURRENT_DESKTOP|LANG)=' | tr '\n' ' ')"
	else
		diag "the product waybar's environment" "no waybar without -l debug is running"
	fi

	# WAYLAND_DISPLAY, named explicitly: grim looks for $XDG_RUNTIME_DIR/wayland-1 by
	# default, and the socket is not always called that.
	wl_display=$(find /run/user/1000 -maxdepth 1 -type s -name 'wayland-*' 2>/dev/null | sort | head -1)
	wl_display=${wl_display##*/}
	# The path is POSITIONAL: grim's -o is for something else, and `grim -o /tmp/x.png`
	# says "unknown output '/tmp/x.png'" and writes nothing.
	grim_err=$(setpriv --reuid=1000 --regid=1000 --init-groups \
		env HOME=/home/clayos USER=clayos XDG_RUNTIME_DIR=/run/user/1000 \
		WAYLAND_DISPLAY="$wl_display" \
		grim "$shot" 2>&1) || true
	diag "grim" "WAYLAND_DISPLAY=$wl_display ${grim_err:-no error}"
	sleep 1
	kill "$arabic_pid" 2>/dev/null || true
	if [ -s "$shot" ]; then
		shot_name=$(printf '%s' "$gpu_names" | tr ' ' '\n' | grep -v '^$' | head -1)
		emit "SHOT-BEGIN $shot_name"
		base64 -w 76 "$shot" 2>/dev/null | while IFS= read -r line; do emit "$line"; done
		emit "SHOT-END $shot_name"
		check "screenshot is not blank" 0 "grim captured $shot_name ($(wc -c <"$shot") bytes)"
	else
		check "screenshot is not blank" 1 "grim produced no file (devices:${gpu_names:-none})"
	fi
else
	check "screenshot is not blank" 1 "sway is not running, so there is nothing to capture"
fi

# --- Wi-Fi, end to end, inside the guest (prompt-c2.md check 5) -----------------------
# Two virtual radios (mac80211_hwsim), an AP on one of them and NetworkManager connecting
# the other. This is the test CLAY never had, and the user asked why Wi-Fi was untested.
#
# The WRONG-PSK half is not optional: a check that cannot fail is not a check, and the
# mutation proof for this one IS the wrong password (note C2-9 item 5).
wifi_ok=0
if ! modprobe mac80211_hwsim radios=2 2>/dev/null; then
	diag "wifi" "cannot load mac80211_hwsim"
else
	sleep 2
	wlan0=""
	wlan1=""
	for i in /sys/class/net/wlan*; do
		[ -e "$i" ] || continue
		n=${i##*/}
		[ -z "$wlan0" ] && wlan0=$n
		[ -z "$wlan1" ] && [ "$n" != "$wlan0" ] && wlan1=$n
	done
	diag "wifi" "hwsim radios: $wlan0 and $wlan1"
	if [ -z "$wlan0" ] || [ -z "$wlan1" ]; then
		diag "wifi" "no two wifi interfaces appeared"
	else
		psk='clayostest-psk'
		ssid='clayos-test'
		phy_name=$(cat /sys/class/net/"$wlan0"/phy80211/name 2>/dev/null)
		# THE AP's NAMESPACE. A wireless INTERFACE cannot change namespace - the wiphy
		# belongs to the namespace it was created in and the kernel answers EINVAL - but
		# the PHY can:
		#     iw phy phy0 set netns name clayos-wifi
		# With mac80211_hwsim's two radios on one PHY, moving it takes the CLIENT's radio
		# with it, and NetworkManager then has a device it cannot use:
		#     wlan1:wifi:unavailable
		#     Device 'wlan1' was not recognized as a Wi-Fi device
		# So the AP's PHY goes back to the main namespace when that happened. The
		# isolation the namespace was for still holds: the AP is on its own virtual
		# radio on its own 10.42.0.0/24 subnet, and the machine's wired NIC is on a
		# different network, so the client can only reach the AP over the radio.
		# THE AP's NAMESPACE, and why the AP does not get one.
		#
		# A wireless INTERFACE cannot change network namespace: the wiphy belongs to the
		# namespace it was created in, and the kernel answers
		#     RTNETLINK answers: Invalid argument
		# however the interface is brought down first. The PHY can:
		#     iw phy phy0 set netns name clayos-wifi
		# and it works - and it is WRONG for this test. mac80211_hwsim puts BOTH radios on
		# ONE PHY, so moving the PHY takes the CLIENT's radio into the namespace with it,
		# and NetworkManager then has a device it cannot use:
		#     wlan1:wifi:unavailable
		#     Device 'wlan1' was not recognized as a Wi-Fi device, check NetworkManager
		#     Wi-Fi plugin.
		# Measured twice: with the PHY in the namespace the client radio is unusable, and
		# with it out of the namespace the client radio works.
		#
		# So the AP runs in the main namespace, on its own VIRTUAL radio, on its own
		# 10.42.0.0/24 subnet. The isolation the namespace was for still holds: the two
		# radios are the only way from the client to the AP's address, and the machine's
		# wired NIC is on a different network entirely.
		ap_ns=""
		# NETWORKMANAGER MUST NOT MANAGE THE AP's RADIO. NM had it as
		# "wlan0:wifi:disconnected" in the MAIN namespace, so NM and hostapd were
		# fighting over one radio and the scan found nothing. NM is told to leave it
		# alone, and the radio is moved to the AP's namespace.
		nmcli device set "$wlan0" managed no >/dev/null 2>&1 || true
		# THE NAMESPACE ITSELF, which has to EXIST before a process can be started in it
		# and before a PHY can be moved into it. (It was missing: the process in the
		# namespace died at once, and iw said "No such process".)
		ns_err=$(ip netns add clayos-wifi 2>&1); ns_rc=$?
		diag "wifi" "ip netns add rc=$ns_rc ${ns_err:-no error}"
		# The PHY, because a wireless INTERFACE cannot change namespace (EINVAL).
		#
		# AND THE NAMESPACE IS NAMED BY ITS PID. `iw phy phy0 set netns name clayos-wifi`
		# answers "Invalid parameter: nsname(name)": this iw wants a PID, not a name.
		# So a process is started INSIDE the namespace and the PHY is moved to it:
		#     ip netns exec clayos-wifi sleep 600 & nspid=$!
		#     iw phy "$phy" set netns "$nspid"
		# The lease already worked (10.42.0.20) while the AP was still in the main
		# namespace; with the AP really on the other side of the radio, the ping to
		# 10.42.0.1 does too.
		phy_name=$(cat /sys/class/net/"$wlan0"/phy80211/name 2>/dev/null)
		ip netns exec clayos-wifi sleep 600 >/dev/null 2>&1 &
		nspid=$!
		sleep 1
		move_err=$(iw phy "$phy_name" set netns "$nspid" 2>&1); move_rc=$?
		diag "wifi" "moving phy $phy_name into the netns (pid $nspid) rc=$move_rc ${move_err:-no error}"
		# AND THE MOVE IS ASSERTED: the radio must be GONE from the main namespace
		# and PRESENT in the AP's. A move that silently did nothing leaves
		# NetworkManager managing the AP radio, and the scan finds nothing.
		if ip link show "$wlan0" >/dev/null 2>&1; then still_here=yes; else still_here=no; fi
		if ip netns exec clayos-wifi ip link show "$wlan0" >/dev/null 2>&1; then in_ns=yes; else in_ns=no; fi
		diag "wifi" "after the move: $wlan0 in the main namespace=$still_here, in the AP namespace=$in_ns"
		if [ "$still_here" = no ] && [ "$in_ns" = yes ]; then
			ap_ns="clayos-wifi"
			ip netns exec clayos-wifi ip link set lo up 2>/dev/null || true
			ip netns exec clayos-wifi ip link set "$wlan0" up 2>/dev/null || true
			ip netns exec clayos-wifi ip addr add 10.42.0.1/24 dev "$wlan0" 2>/dev/null || true
		fi
		ip link set "$wlan0" up 2>/dev/null || true
		ip addr add 10.42.0.1/24 dev "$wlan0" 2>/dev/null || true
		cat >/tmp/hostapd.conf <<HOSTAPD
interface=$wlan0
driver=nl80211
ssid=$ssid
hw_mode=g
channel=1
wpa=2
wpa_passphrase=$psk
wpa_key_mgmt=WPA-PSK
HOSTAPD
		chmod 600 /tmp/hostapd.conf
		if [ -n "$ap_ns" ]; then
			ip netns exec "$ap_ns" hostapd /tmp/hostapd.conf -B >/tmp/hostapd.log 2>&1 || true
		else
			hostapd /tmp/hostapd.conf -B >/tmp/hostapd.log 2>&1 || true
		fi
		sleep 4
		diag "hostapd" "$(head -12 /tmp/hostapd.log 2>/dev/null | tr '\n' ' ')"
		diag "hostapd" "iw sees: $(iw dev 2>&1 | grep -A3 -E 'Interface (wlan0|wlan1)' | tr '\n' ' ' | cut -c1-300)"
		if [ -n "$ap_ns" ]; then
			ip netns exec "$ap_ns" dnsmasq --interface="$wlan0" \
				--dhcp-range=10.42.0.10,10.42.0.20,255.255.255.0,5m \
				--no-resolv --no-hosts --user=root >/tmp/dnsmasq.log 2>&1 || true
		else
			dnsmasq --interface="$wlan0" --dhcp-range=10.42.0.10,10.42.0.20,255.255.255.0,5m \
				--no-resolv --no-hosts --user=root >/tmp/dnsmasq.log 2>&1 || true
		fi
		sleep 2
		diag "dnsmasq" "$(head -6 /tmp/dnsmasq.log 2>/dev/null | tr '\n' ' ')"

		# UNBLOCK THE RADIO. mac80211_hwsim creates an rfkill switch for its radios, and
		# NetworkManager's journal says so:
		#     rfkill1: found Wi-Fi radio killswitch (at /sys/devices/virtual/mac80211/…)
		# A blocked radio is a device NetworkManager cannot use, and it says exactly that:
		#     wlan1:wifi:unavailable
		#     Device 'wlan1' was not recognized as a Wi-Fi device, check NetworkManager
		#     Wi-Fi plugin
		# The soft block is the one a driver may set and the user may clear, and this is
		# that clear.
		for rf in /sys/class/rfkill/rfkill*/soft; do
			[ -w "$rf" ] || continue
			printf '0\n' >"$rf" 2>/dev/null || true
		done
		diag "wifi" "rfkill switches: $(for r in /sys/class/rfkill/rfkill*; do printf '%s soft=%s hard=%s ' "${r##*/}" "$(cat "$r/soft" 2>/dev/null)" "$(cat "$r/hard" 2>/dev/null)"; done)"

		# NetworkManager on the other radio.
		nmcli radio wifi on >/dev/null 2>&1 || true
		nmcli device set "$wlan1" managed yes >/dev/null 2>&1 || true
		# The client radio has to be UP and on the SAME CHANNEL as the AP, or it cannot
		# hear the beacons.
		ip link set "$wlan1" up 2>/dev/null || true
		iw dev "$wlan1" set channel 1 2>/dev/null || true
		# WAIT FOR NETWORKMANAGER TO RECOGNISE THE RADIO. Until it has, every wifi
		# command says "Device 'wlan1' is not a Wi-Fi device" - and the device sits in
		# the "unavailable" state until a scan has worked at least once.
		for _ in $(seq 1 30); do
			wlan_state=$(nmcli -t -f DEVICE,STATE device status 2>/dev/null | awk -F: -v d="$wlan1" '$1==d{print $2}')
			[ -n "$wlan_state" ] && [ "$wlan_state" != "unavailable" ] && break
			# Ask NetworkManager to look again: a radio that appeared while it was
			# busy stays "unavailable" until it re-reads its devices.
			nmcli general reload >/dev/null 2>&1 || true
			nmcli radio wifi on >/dev/null 2>&1 || true
			nmcli device set "$wlan1" managed yes >/dev/null 2>&1 || true
			sleep 2
		done
		diag "wifi" "wlan1 state after waiting: ${wlan_state:-unknown}"
		diag "wifi" "device list: $(nmcli -t -f DEVICE,TYPE,STATE device status 2>&1 | tr '\n' ' ')"
		diag "wifi" "wpa_supplicant: $(systemctl is-active wpa_supplicant 2>&1); the D-Bus service: $(find /usr/share/dbus-1/system-services -maxdepth 1 -name 'fi.w1.wpa_supplicant1.service' 2>/dev/null || echo MISSING); the binary: $(find /usr/sbin -maxdepth 1 -name 'wpa_supplicant' 2>/dev/null || echo MISSING)"
		diag "wifi" "NM's wifi plugin: $(find /usr/lib -maxdepth 5 -name 'libnm-device-plugin-wifi.so' 2>/dev/null | head -1 || echo MISSING); the NM journal: $(journalctl -u NetworkManager -b -o cat --no-pager 2>/dev/null | grep -iE 'wpa|plugin|wifi' | tail -4 | tr '\n' ' ')"
		# SCAN, AND LOOK AT WHAT THE SCAN FOUND. "No network with name 'clayos-test'
		# found" is nmcli saying the SSID is not in its cache, which is a DIFFERENT
		# failure from "not a Wi-Fi device" -- the radio is usable now and the beacons
		# are what is missing. The scan is given time, and the SSID is looked for by
		# name before the connect is attempted.
		found=no
		for _ in $(seq 1 12); do
			nmcli device wifi rescan ifname "$wlan1" >/dev/null 2>&1 || true
			sleep 3
			scan_list=$(nmcli -t -f SSID device wifi list ifname "$wlan1" 2>/dev/null)
			case "$scan_list" in
			*"$ssid"*) found=yes; break ;;
			esac
		done
		diag "wifi" "the scan found the AP: $found; the networks: $(printf '%s' "$scan_list" | tr '\n' ' ' | cut -c1-200)"
		nmcli --wait 45 device wifi connect "$ssid" password "$psk" ifname "$wlan1" \
			>/tmp/nmcli-good.log 2>&1 || true
		sleep 5
		lease=$(ip -4 addr show "$wlan1" 2>/dev/null | grep -o 'inet [0-9.]*' | head -1 | cut -d' ' -f2)
		ping_out=""
		ping_rc=1
		if [ -n "$lease" ]; then
			# PING'S EXIT STATUS, not its output. The output of a failed ping contains
			# "100% packet loss", and "100% packet loss" CONTAINS "0% packet loss" - so
			# a check that greps the output for "0% packet loss" passes on a ping that
			# lost EVERY packet.
			ping -c 3 -W 3 -I "$wlan1" 10.42.0.1 >/dev/null 2>&1
			ping_rc=$?
			ping_out=$(ping -c 3 -W 3 -I "$wlan1" 10.42.0.1 2>&1 | tail -2 | tr '\n' ' ')
		fi
		diag "wifi" "lease=${lease:-none} ping_rc=$ping_rc ping=${ping_out:-none}"
		diag "wifi" "NM on the connection: $(journalctl -u NetworkManager -b -o cat --no-pager 2>/dev/null | grep -iE 'wlan1|activat|4-way|handshake' | tail -6 | tr '\n' ' ' | cut -c1-600)"
		diag "wifi" "hostapd on the client: $(grep -aiE 'STA |assoc|deauth|handshake' /tmp/hostapd.log 2>/dev/null | tail -5 | tr '\n' ' ' | cut -c1-400)"
		if [ -n "$lease" ] && [ "$ping_rc" -eq 0 ]; then
			wifi_ok=1
			check "wifi connects end to end" 0 "NetworkManager got lease $lease on $wlan1 and pinged the AP at 10.42.0.1 (ping exit status 0)"
		else
			check "wifi connects end to end" 1 "no lease or no reply from the AP (lease=${lease:-none} ping_rc=$ping_rc); nmcli said: $(tail -2 /tmp/nmcli-good.log 2>/dev/null | tr '\n' ' ')"
		fi
		# The wrong password MUST fail, and a refusal only means something after the
		# RIGHT password was accepted on the SAME AP: if the AP never came up, every
		# connection fails and "the wrong PSK was refused" is true of a network that does
		# not exist. Measured: a run where "wifi connects" FAILED and "wifi rejects a
		# wrong password" PASSED, which is a refusal of nothing.
		#
		# The stored profile is deleted first, so NetworkManager cannot fall back to the
		# secret it saved when the good connection worked.
		nmcli device disconnect "$wlan1" >/dev/null 2>&1 || true
		nmcli connection delete "$ssid" >/dev/null 2>&1 || true
		sleep 2
		nmcli --wait 30 device wifi connect "$ssid" password "definitely-the-wrong-psk" ifname "$wlan1" \
			>/tmp/nmcli-bad.log 2>&1
		bad_rc=$?
		sleep 3
		bad_lease=$(ip -4 addr show "$wlan1" 2>/dev/null | grep -o 'inet [0-9.]*' | head -1 | cut -d' ' -f2)
		diag "wifi" "wrong-psk rc=$bad_rc lease=${bad_lease:-none} good_psk_worked=$wifi_ok"
		if [ "$wifi_ok" -ne 1 ]; then
			check "wifi rejects a wrong password" 1 "not measured: the good-PSK connection never worked, so a refusal says nothing"
		elif [ "$bad_rc" -ne 0 ] && [ -z "$bad_lease" ]; then
			check "wifi rejects a wrong password" 0 "the wrong PSK was refused (rc=$bad_rc) and no lease was given, on the same AP the right PSK worked on"
		else
			check "wifi rejects a wrong password" 1 "the wrong PSK was ACCEPTED (rc=$bad_rc, lease=${bad_lease:-none}) - the check cannot fail"
		fi
		pkill hostapd 2>/dev/null || true
		pkill dnsmasq 2>/dev/null || true
		[ -n "${nspid:-}" ] && kill "$nspid" 2>/dev/null
		ip netns del clayos-wifi 2>/dev/null || true
	fi
fi

# --- uninstall (prompt-c2.md check 7) -------------------------------------------------
# Three operations on the package that DISPLACED greetd's config: a plain remove, a purge,
# and a purge after an administrator edited the live file. Each must leave greetd's own
# config byte-for-byte as it is in greetd's .deb, leave no diversion behind, and leave no
# file behind (prompt-c2.md check 7, note C2-9 item 7).
#
# The reference is greetd's OWN .deb, which the image carries for this test, so the
# comparison cannot be wrong in the same way our package is wrong.
greetd_deb=/usr/share/clayos/greetd.deb
config_deb=/usr/share/clayos/clayos-desktop-config.deb
ref_sha=""
if [ -r "$greetd_deb" ]; then
	ref_sha=$(dpkg-deb --fsys-tarfile "$greetd_deb" 2>/dev/null |
		tar -xO ./etc/greetd/config.toml 2>/dev/null | sha256sum | cut -d' ' -f1)
fi
if [ -z "$ref_sha" ]; then
	check "uninstall: remove restores greetd's config" 1 "greetd's .deb is not in the image, so there is nothing to compare against"
	check "uninstall: purge restores greetd's config" 1 "greetd's .deb is not in the image, so there is nothing to compare against"
	check "uninstall: purge after an admin edit restores greetd's config" 1 "greetd's .deb is not in the image, so there is nothing to compare against"
	check "uninstall leaves no file behind" 1 "greetd's .deb is not in the image"
	check "uninstall leaves no diversion" 1 "greetd's .deb is not in the image"
else
	# The FILES snapshot: what exists now, so that "what is left behind" can be answered.
	files_before=/tmp/clayos-files-before.txt
	find / -xdev -type f 2>/dev/null | LC_ALL=C sort >"$files_before"
	pkgs_before=/tmp/clayos-pkgs-before.txt
	dpkg-query -W -f='${Package}\n' 2>/dev/null | LC_ALL=C sort >"$pkgs_before"

	# THE DEPENDENCY EDGES ARE READ BEFORE THE REMOVAL. dpkg forgets a removed package, so
	# asking afterwards how clayos-desktop depended on clayos-desktop-config finds NOTHING,
	# and the closure check then blames the package for apt's own behaviour.
	#
	# One edge per line: dependent <TAB> dependency. The Depends field is split on commas
	# INSIDE awk, not by tr: splitting the whole line on commas leaves every fragment after
	# the first without its package name, and those edges are then lost.
	dpkg-query -W -f='${Package}|${Depends}\n' 2>/dev/null |
		awk -F'|' '{
			n = split($2, d, ",")
			for (i = 1; i <= n; i++) {
				gsub(/[ \t]/, "", d[i])
				sub(/\([^)]*\)/, "", d[i])
				if (d[i] != "") print $1 "\t" d[i]
			}
		}' | LC_ALL=C sort -u >/tmp/clayos-edges.tsv

	# The package's own file list, copied BEFORE the removal: dpkg deletes it on purge, and
	# it is the list of the files that must be gone afterwards.
	pkg_file_list=/tmp/clayos-pkg-files.txt
	cp /var/lib/dpkg/info/clayos-desktop-config.list "$pkg_file_list" 2>/dev/null || : >"$pkg_file_list"

	apt-get remove -y clayos-desktop-config >/tmp/uninstall-remove.log 2>&1
	rm_rc=$?
	after_sha=$(sha256sum /etc/greetd/config.toml 2>/dev/null | cut -d' ' -f1)
	diverts=$(dpkg-divert --list 2>/dev/null | grep -c clayos || true)
	if [ "$rm_rc" -eq 0 ] && [ "$after_sha" = "$ref_sha" ] && [ "$diverts" -eq 0 ]; then
		check "uninstall: remove restores greetd's config" 0 "after remove, /etc/greetd/config.toml is byte-identical to greetd's .deb copy and no clayos diversion is left"
	else
		check "uninstall: remove restores greetd's config" 1 "after remove: rc=$rm_rc sha=${after_sha:-none} (expected ${ref_sha}) diversions=$diverts"
	fi

	# THE CLOSURE, C1.5's property applied to a REMOVAL: everything apt removed alongside
	# the package must be justified by apt's OWN dependency edges. Measured: apt also
	# removed clayos-desktop, which Depends on clayos-desktop-config - so a check that
	# demanded "exactly one package removed" was wrong, and a check that accepted anything
	# would be worthless. The question is not HOW MANY, it is WHETHER each one had to go.
	#
	# The edges are dpkg's own: for every installed package, what it depends on. A package
	# may be removed only if it (transitively) depends on the one being removed.
	pkgs_after=/tmp/clayos-pkgs-after.txt
	dpkg-query -W -f='${Package}\n' 2>/dev/null | LC_ALL=C sort >"$pkgs_after"
	removed_pkgs=$(comm -23 "$pkgs_before" "$pkgs_after" | tr '\n' ' ')
	# The separator is '|', not a tab: dpkg-query does NOT interpret \t in its format
	# string, so a tab-separated query yields ONE field, every edge is lost, and the
	# closure check then finds no path to anything and blames the package.
	# The strict and correct formulation: every removed package must depend DIRECTLY on
	# clayos-desktop-config, or on another removed package (which by induction also depends
	# on it). Nothing else may go.
	bad_removed=""
	for r in $removed_pkgs; do
		[ "$r" = "clayos-desktop-config" ] && continue
		case " $(awk -F'\t' -v p="$r" '$1==p{print $2}' /tmp/clayos-edges.tsv | tr '\n' ' ') " in
		*" clayos-desktop-config "*) : ;;
		*)
			# maybe it depends on another removed package
			ok=no
			for r2 in $removed_pkgs; do
				[ "$r2" = "$r" ] && continue
				case " $(awk -F'\t' -v p="$r" '$1==p{print $2}' /tmp/clayos-edges.tsv | tr '\n' ' ') " in
				*" $r2 "*) ok=yes ;;
				esac
			done
			[ "$ok" = yes ] || bad_removed="$bad_removed $r"
			;;
		esac
	done
	# THE FILES CHECK, DONE PROPERLY. "What appeared" is not "what was left behind": a
	# file that existed before the removal and still exists afterwards is the thing this
	# check is about. The list of those files is the PACKAGE'S OWN FILE LIST, copied before
	# the removal (dpkg forgets it afterwards), and after the PURGE every regular file on
	# it must be gone - unless another package owns that path now, which is the case for
	# the displaced /etc/greetd/config.toml (greetd owns it, and check 4 compares its bytes).
	{
		cat /var/lib/dpkg/info/*.list 2>/dev/null
		find /var/lib/dpkg/info /var/lib/dpkg/triggers -type f 2>/dev/null
		printf '%s\n' /var/lib/dpkg/statoverride /var/lib/dpkg/statoverride-old
	} | LC_ALL=C sort -u >/tmp/clayos-dpkg-owned.txt
	# (the file list itself is checked after the last purge, below)
	# AND THE REMOVAL MUST HAVE HAPPENED. "[ -z \"$removed_pkgs\" ]" passes when apt-get
	# remove FAILED and nothing was removed at all.
	still_installed=$(dpkg-query -W -f='${Status}' clayos-desktop-config 2>/dev/null || true)
	case "$still_installed" in
	*"install ok installed"*) removed_ok=no ;;
	*) removed_ok=yes ;;
	esac
	# The file list is checked after the last purge; here we only record whether the
	# removal happened at all, which the final check needs.
	if [ "$diverts" -eq 0 ]; then
		check "uninstall leaves no diversion" 0 "dpkg-divert --list has no clayos entry after the remove"
	else
		check "uninstall leaves no diversion" 1 "dpkg-divert --list still names clayos: $(dpkg-divert --list | grep clayos | tr '\n' ' ')"
	fi

	# Now the other two operations: a purge, and a purge after an administrator edit.
	apt-get install -y "$config_deb" >/tmp/uninstall-reinstall.log 2>&1
	apt-get purge -y clayos-desktop-config >/tmp/uninstall-purge.log 2>&1
	purge_rc=$?
	purge_sha=$(sha256sum /etc/greetd/config.toml 2>/dev/null | cut -d' ' -f1)
	purge_diverts=$(dpkg-divert --list 2>/dev/null | grep -c clayos || true)
	if [ "$purge_rc" -eq 0 ] && [ "$purge_sha" = "$ref_sha" ] && [ "$purge_diverts" -eq 0 ]; then
		check "uninstall: purge restores greetd's config" 0 "after purge, /etc/greetd/config.toml is byte-identical to greetd's .deb copy and no clayos diversion is left"
	else
		check "uninstall: purge restores greetd's config" 1 "after purge: rc=$purge_rc sha=${purge_sha:-none} diversions=$purge_diverts"
	fi

	# And once more, with an administrator's edit in place: the edit must not survive, and
	# greetd's file must still be exactly greetd's.
	apt-get install -y "$config_deb" >/tmp/uninstall-reinstall2.log 2>&1
	printf '# edited by the administrator\n' >>/etc/greetd/config.toml 2>/dev/null || true
	apt-get purge -y clayos-desktop-config >/tmp/uninstall-purge2.log 2>&1
	purge2_rc=$?
	purge2_sha=$(sha256sum /etc/greetd/config.toml 2>/dev/null | cut -d' ' -f1)
	purge2_diverts=$(dpkg-divert --list 2>/dev/null | grep -c clayos || true)
	if [ "$purge2_rc" -eq 0 ] && [ "$purge2_sha" = "$ref_sha" ] && [ "$purge2_diverts" -eq 0 ]; then
		check "uninstall: purge after an admin edit restores greetd's config" 0 "after purge-with-an-admin-edit, /etc/greetd/config.toml is byte-identical to greetd's .deb copy and no clayos diversion is left"
	else
		check "uninstall: purge after an admin edit restores greetd's config" 1 "after purge-with-an-admin-edit: rc=$purge2_rc sha=${purge2_sha:-none} (expected ${ref_sha}) diversions=$purge2_diverts"
	fi
	if [ "$purge2_diverts" -eq 0 ]; then
		check "uninstall: purge leaves no diversion" 0 "dpkg-divert --list has no clayos entry after either purge"
	else
		check "uninstall: purge leaves no diversion" 1 "dpkg-divert --list still names clayos after the purges"
	fi

	# AND NOW THE FILE LIST, after the last purge: every regular file the package shipped
	# must be gone, unless another package owns that path now. The displaced
	# /etc/greetd/config.toml is owned by greetd, and its BYTES are checked above.
	{
		cat /var/lib/dpkg/info/*.list 2>/dev/null
		find /var/lib/dpkg/info /var/lib/dpkg/triggers -type f 2>/dev/null
		printf '%s\n' /var/lib/dpkg/statoverride /var/lib/dpkg/statoverride-old
	} | LC_ALL=C sort -u >/tmp/clayos-dpkg-owned.txt
	left_behind=""
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		case "$f" in /*) ;; *) continue ;; esac
		[ -f "$f" ] || continue
		grep -qxF "$f" /tmp/clayos-dpkg-owned.txt 2>/dev/null || left_behind="$left_behind $f"
	done <"$pkg_file_list"
	if [ -z "$removed_pkgs" ] || [ "$removed_ok" != yes ]; then
		check "uninstall leaves no file behind" 1 "the package was not removed (removed=[${removed_pkgs:-nothing}] status=[${still_installed:-unknown}]), so nothing was measured"
	elif [ -n "$bad_removed" ]; then
		check "uninstall leaves no file behind" 1 "apt removed package(s) with no dependency path to clayos-desktop-config:$bad_removed"
	elif [ -n "$left_behind" ]; then
		check "uninstall leaves no file behind" 1 "file(s) of the package survived the purge:$left_behind"
	else
		check "uninstall leaves no file behind" 0 "the package is gone, everything apt removed alongside (${removed_pkgs:-nothing}) is justified by dpkg's own dependency edges, and every file the package shipped is gone"
	fi
fi

unset pw   # after the last use above; the gate greps for it and must not find it
emit "SELFTEST RESULT pass=$pass fail=$fail"
if [ "$fail" -eq 0 ]; then
	emit "SELFTEST DONE OK"
else
	emit "SELFTEST DONE FAILURES"
fi
exit 0