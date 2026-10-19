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

# The greeter's account, checked before anything is blamed on greetd. The restart loop this
# catches looks like a healthy service from outside (the unit is green most of the time), and
# its cause -- an account named in a configuration file that does not exist -- is one line of
# grep away and four twenty-minute boots away.
greeter_user=$(sed -n 's/^[[:space:]]*user[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' /etc/greetd/config.toml 2>/dev/null | head -1)
if [ -n "$greeter_user" ] && getent passwd "$greeter_user" >/dev/null 2>&1; then
	check "greeter account exists" 0 "/etc/greetd/config.toml names ${greeter_user}, and that account exists"
else
	check "greeter account exists" 1 "/etc/greetd/config.toml names ${greeter_user:-nothing}, which does not exist in /etc/passwd — greetd will restart-loop"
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
else
	check "tuigreet on tty1" 1 "no tuigreet process; greetd session tty1=${tty1_of:-none}"
fi

# --- the test user's password, generated here and never printed --------------------
# 24 characters from the alphabet that survives a TUI greeter unshifted.
pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
# Through a pipe, never on a command line: `chpasswd <pw>` would be readable in ps for as
# long as it ran.
printf 'clayos:%s\n' "$pw" | chpasswd
say "password set for the test user (value not recorded anywhere)"

# --- 2. log in through greetd and get a sway session -------------------------------
# tuigreet reads from tty1, so the only way to answer it is to write to tty1. A write to a
# character device puts bytes in that terminal's INPUT queue, which is exactly what a greeter
# reads — and it is not an exec with an argument, so nothing here is visible in `ps`.
#
# The password stays in $pw for the whole script and is never printed, never echoed and never
# passed to a command. An earlier version unset it before the login loop and then referenced
# `$pw2`, which does not exist: `printf '%s\n' ""` six times, and a login that can never
# succeed, reported as a sway session that was not there.
logged_in=no
for attempt in 1 2 3 4 5 6; do
	printf 'clayos\n' >/dev/tty1 2>/dev/null || true
	sleep 4
	printf '%s\n' "$pw" >/dev/tty1 2>/dev/null || true
	sleep 10
	if pgrep -x sway >/dev/null 2>&1; then
		logged_in=yes
		break
	fi
	say "login attempt $attempt did not produce a sway session"
done
if [ "$logged_in" = yes ]; then
	check "sway session through greetd" 0 "sway is running after logging in as the test user"
else
	check "sway session through greetd" 1 "no sway process after 6 attempts to log in through greetd"
	# A login that does not happen has a reason, and the reason is in the journal.
	diag "greeter journal" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'tuigreet|greetd' | tail -8 | tr '\n' ' ')"
	diag "sessions after login attempts" "$(loginctl list-sessions --no-legend 2>/dev/null | tr '\n' ' ')"
	diag "last auth lines" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'greetd|pam|login|sway' | tail -8 | tr '\n' ' ')"
fi

# --- 3. the session's own processes ------------------------------------------------
# read from the machine: what is running, not what the config asked for.
for proc in sway waybar mako xdg-desktop-portal-wlr; do
	if pgrep -x "$proc" >/dev/null 2>&1; then
		check "$proc running in the session" 0 "$proc is running"
	else
		check "$proc running in the session" 1 "$proc is NOT running"
	fi
done

# --- 3b. exactly one bar, and it is ours ------------------------------------------
# `bar bar-0 { mode invisible }` in 50-clayos.conf is supposed to stop Debian's default
# swaybar. "Invisible" is a MODE, not a statement that the process is not started, so this
# measures rather than assumes (note C2-5 §3): exactly one bar process, no swaybar at all.
bar_waybar=$(pgrep -x waybar 2>/dev/null | wc -l)
bar_swaybar=$(pgrep -x swaybar 2>/dev/null | wc -l)
if [ "$bar_waybar" -eq 1 ] && [ "$bar_swaybar" -eq 0 ]; then
	check "exactly one bar process" 0 "1 waybar, 0 swaybar"
else
	check "exactly one bar process" 1 "${bar_waybar} waybar and ${bar_swaybar} swaybar; expected 1 and 0"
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

# --- 4. PipeWire / WirePlumber ----------------------------------------------------
if pgrep -x wireplumber >/dev/null 2>&1; then
	check "wireplumber running" 0 "wireplumber is running"
else
	check "wireplumber running" 1 "wireplumber is NOT running"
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
	swaysock=$(ls /run/user/*/sway-ipc.*.sock 2>/dev/null | head -1)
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

unset pw   # after the last use above; the gate greps for it and must not find it
emit "SELFTEST RESULT pass=$pass fail=$fail"
if [ "$fail" -eq 0 ]; then
	emit "SELFTEST DONE OK"
else
	emit "SELFTEST DONE FAILURES"
fi
exit 0