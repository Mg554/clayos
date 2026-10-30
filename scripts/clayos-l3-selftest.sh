#!/bin/bash
# clayos-l3-selftest — runs INSIDE the guest, at boot, and reports to the host.
#
# WHAT IT MEASURES, and why the guest is the only place: every L3 check is a
# statement about what the machine DID — an app launched, a window drew, a
# child was refused — and not about what the build produced. The reporting,
# the password port, the login through greetd and the two boots on the SAME
# disk are all C2/L1/L2's own harness, reused and not reinvented.
#
# THE SUPERVISOR NOTE 2 ITEM D CORRECTIONS, BUILT IN:
#   1. the Arabic launches use the locale the image REALLY generates
#      (note 14: LC_MESSAGES=ar_JO.UTF-8 - the locale clayos-base's own
#      postinst generates - plus LANGUAGE=ar, the child's own choice,
#      per app; LC_ALL cleared), and the app is PROVEN to have got it:
#      the gate reads the app's OWN /proc/<pid>/environ, which the
#      kernel wrote, not anything this script hopes.
#   2. nothing is launched as root: apps open inside a sway session the way
#      L1 opens the hub, and the child's language comes from the Family
#      policy that this boot created through the CLI.
#   3. grim crops to the app's OWN window rectangle, read from sway's tree;
#      a missing screenshot is a FAIL, never a pass, and the host's
#      clayos-c2-pngcheck decides whether the pixels are one flat colour.
#   4. the Arabic-UI check selects the app BY ITS PID in the accessibility
#      tree; Qt apps get QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1; an empty tree
#      is a FAIL with its reason, not a pass.
#   5. the network check is L2's: the permissive child (internet on) reaches
#      the test host FIRST, then the off-internet child is refused, and the
#      nftables counter — not a curl exit code — is the measurement.
#   6. the Family toggle is measured on the permission the kernel gives:
#      exec as the strict child returns 126 from the KERNEL before any app
#      code runs, and the same binary execs for the permissive child.
#   7. the gate counts: the host knows the full name list, so a check that
#      silently never ran fails by name.
#
# THE ARABIC CARRIER, HONESTLY. The system default stays C.UTF-8; nothing is
# forced onto every user. What is measured is the case the product exists
# for, a child whose Family policy says language=ar: the app is launched
# with that child's language, and must show it or say why it cannot. What is
# not wired yet is that the session launcher applies the child's policy
# language by itself; that is recorded NOT finished in the L3 report, and
# until it exists this launch is exactly the work the launcher will do.
#
# TWO PHASES, TWO BOOTS, ON THE SAME DISK:
#   phase 1  the catalogue, the launches, the Arabic proof, the per-child
#            Family toggle and the network rule.
#   phase 2  the second boot of the same disk: clayos-learn-apps is purged
#            in the guest, the purge leaves nothing, and the hub still
#            opens with the catalogue gone.
set -uo pipefail
export LC_ALL=C

report_port=/dev/virtio-ports/clayos-report
[ -e "$report_port" ] || report_port=/dev/clayos-report
cred_port=/dev/virtio-ports/clayos-cred
[ -e "$cred_port" ] || cred_port=/dev/clayos-cred

# A Debian login gives a user /usr/local/games:/usr/games in PATH (/etc/profile);
# this selftest runs from a systemd unit, which does not. r4 measured the cost:
# "the entry's Exec line names gcompris-qt and that binary is not on this machine",
# while /usr/games/gcompris-qt was in the image. The LAUNCH still goes through
# sway's own environment, so the session's PATH is what that check measures.
PATH=$PATH:/usr/local/games:/usr/games
USER_NAME=clayos
USER_UID=1000
STRICT=clayos-strict
PERMISSIVE=clayos-permissive

MARKER=/var/lib/clayos-l3-phase1-done
PURGE_LOG=/var/log/clayos-l3-purge.log
BLOCKED_ID=org.kde.kbruch.desktop

emit() { printf '%s\n' "$1" >>"$report_port" 2>/dev/null; }
# THE SAME SHAPE THE SHARED PARSER SPEAKS. c2-parse-report.sh's regex is
# "^CHECK (PASS|FAIL|HUMAN) " and nothing else (measured on the r3 report: L3's
# old "CHECK <name> 0 :: ..." shape made the parser answer MISSING for
# checks that ARE in the file -- "the guest never reported this check" for
# a reported PASS, which is a wrong-reason FAIL). The name is what follows
# the verdict word, and a FAIL for a name wins over a PASS, exactly what
# L1/L2/C2's guest reports emit.
check() { if [ "$2" -eq 0 ]; then emit "CHECK PASS $1 :: $3"; else emit "CHECK FAIL $1 :: $3"; fi; }
# NOTE 17 item 2: a HUMAN check is a question the guest itself cannot answer —
# the Arabic screenshot is for a human to read, not a pass and not a fail.
check_human() { emit "CHECK HUMAN $1 :: $2"; }
diag() { emit "DIAG $1 :: $2"; }
say() { emit "SAY $1"; }

# --- the apps and what their toolkits can give the accessibility tree ---------------
# Columns: desktop_id | binary from the entry's Exec line | a11y toolkit | own .mo files.
# "none" means the toolkit has no accessibility tree (tkinter, SDL); the
# gate REPORTS that instead of quietly passing the Arabic check.
# "qml-bare" is measured, not guessed: r9 walked gcompris's tree and it held
# exactly 3 nodes, "gcompris-qt | GCompris" — and its own catalogue is a Qt
# translation (gcompris_ar.qm in /usr/share/gcompris-qt/translations, measured:
# there is NO gcompris*.mo in locale/ar), so a script can only compare pixels.
# The 4th column lists the app's OWN .mo files measured in the image
# (locale/ar/LC_MESSAGES); the Arabic proof passes only when an AT-SPI name of
# the app's pid is one of THEIR msgstrs — r9's «اضبط اللغة...» (Configure
# Language) and «أغلق» (Close) are KF framework words and were a wrong-reason
# PASS for kbruch, kgeography, kturtle and marble.
APPS=(
	"org.kde.gcompris.desktop|gcompris-qt|qml-bare|gcompris_ar.qm"
	"tuxpaint.desktop|tuxpaint|none|tuxpaint.mo"
	"org.kde.ktouch.desktop|ktouch|qt|ktouch.mo"
	"org.kde.kturtle.desktop|kturtle|qt|kturtle.mo"
	"org.kde.kbruch.desktop|kbruch|qt|kbruch.mo"
	"org.kde.kgeography.desktop|kgeography|qt|kgeography.mo"
	"org.thonny.Thonny.desktop|thonny|none|-"
	"org.kde.marble.desktop|marble|qt|marble.mo marble-behaim.mo marble-maps.mo"
)

say "the machine is coming up"
sleep 5

# --- 1. the test password, from the host, over its own port --------------------------
pw=""
if [ -r "$cred_port" ]; then
	# THE GUARD IS THE MEASUREMENT TOO. The chardev backend is a file, and
	# a guest read with no input wired through NEVER answers: the r2 run
	# hung on head's open read here, and its LAST selftest line was exactly
	# "SAY the machine is coming up" (two of them, on both boots) -- the
	# gate's 79 fails were the run stopping at the password, not failing
	# them. timeout 5 (L1/L2's measured pattern) answers the FAIL check
	# and lets the rest of the run measure what it can.
	pw=$(timeout 5 head -c 200 "$cred_port" 2>/dev/null | tr -d '\r\n')
fi
if [ -z "$pw" ]; then
	pw=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)
	check "the test password arrives on its own port" 1 \
		"the credential port gave nothing (empty or unwired input); the run generates its own password locally and keeps measuring"
else
	check "the test password arrives on its own port" 0 "read from ${cred_port}"
fi
# THE PASSWORD IS SET FOR THE USER THE GREETER ASKS ABOUT. r3's greeter
# journal said pam_authenticate: AUTH_ERR six times, because NO ONE set the
# password: the fixture here writes the CHILDREN's passwords through the
# family CLI, but the LOGIN user's own password was never set (L1, L2 and
# C2's selftests each chpasswd their test user right after reading the
# credential; this one did not). Through a pipe, never on a command line:
# `chpasswd <pw>` on the command line would be readable in ps for as long
# as it runs, which the L3.9 checks mark as a leak.
printf '%s:%s\n' "$USER_NAME" "$pw" | chpasswd

phase=1
if [ -f "$MARKER" ]; then phase=2; fi
say "phase $phase"

# --- 2. tools and locale -------------------------------------------------------------
missing_tools=""
for tool in swaymsg jq grim setpriv python3; do
	command -v "$tool" >/dev/null 2>&1 || missing_tools="$missing_tools $tool"
done
if [ -z "$missing_tools" ]; then
	check "the guest has the tools the L3 checks need" 0 "swaymsg, jq, grim, setpriv and python3 are all installed"
else
	check "the guest has the tools the L3 checks need" 1 "missing:$missing_tools"
	emit "SELFTEST END"
	exit 1
fi

# THE LANGUAGE CARRIER AND THE DECLARED LOCALE. Note 14 (supersedes note 4
# item 5's "the carrier is LANGUAGE=ar alone"): measured on trixie's glibc
# 2.41, dcigettext.c ignores LANGUAGE under a C or C.<encoding> process
# locale, so LANGUAGE=ar alone cannot carry Arabic to the gettext apps. The
# product ships ONE Arabic locale, the Debian way: clayos-base's postinst
# enables ar_JO.UTF-8 in /etc/locale.gen and runs locale-gen; the SYSTEM
# default stays C.UTF-8; an Arabic child gets LC_MESSAGES=ar_JO.UTF-8 and
# LANGUAGE=ar, LC_ALL cleared (measured at every launch below). What is
# checked here:
#   (1) /etc/locale.gen's enabled lines are EXACTLY the product's one
#       declaration, and locale -a is exactly C, C.utf8, POSIX and
#       ar_JO.utf8 — nothing else. An extra locale (the mutation
#       extra-locale-line enables en_US.UTF-8 in the postinst) fails here
#       by name;
#   (2) /etc/default/locale still says C.UTF-8.
gen_expected='ar_JO.UTF-8 UTF-8'
if [ ! -f /etc/locale.gen ]; then
	check "the locales the product declares are generated and the default stays C.UTF-8" 1 \
		"/etc/locale.gen does not exist on this guest: the declared locale never got enabled, so an Arabic child has no carrier"
else
	gen_enabled=$(grep -vE '^[[:space:]]*(#|$)' /etc/locale.gen | tr -d '\r')
	locales_got=$(locale -a 2>/dev/null | tr -d '\r' | tr '[:upper:]' '[:lower:]' | sort -u | tr '\n' ' ' | sed 's/[[:space:]]*$//')
	locales_want='ar_jo.utf8 c c.utf8 posix'
	default_locale=$(sed -n 's/^LANG=//p' /etc/default/locale 2>/dev/null | tr -d '"' | head -1)
	if [ "$gen_enabled" = "$gen_expected" ] && [ "$locales_got" = "$locales_want" ] && [ "${default_locale:-}" = "C.UTF-8" ]; then
		check "the locales the product declares are generated and the default stays C.UTF-8" 0 \
			"/etc/locale.gen's enabled line(s): [$gen_enabled] exactly; locale -a: $locales_got exactly; /etc/default/locale says $default_locale — the one locale is shipped by clayos-base's postinst (note 14 item 1), the default is untouched"
	else
		check "the locales the product declares are generated and the default stays C.UTF-8" 1 \
			"plan: enabled [$gen_expected], locales [$locales_want], LANG=C.UTF-8; measured: enabled [$(printf '%s' "$gen_enabled" | tr '\n' '|')], locales [$locales_got], LANG=${default_locale:-NOTHING} — the guest generates a locale the product does not declare (the extra-locale-line mutation shape) or lost the one it does"
	fi
fi

# --- 3. log in through greetd and get a sway session (L1's flow) ----------------------
type_text() { # text, tty
	printf '%b' "$1" | /usr/local/sbin/clayos-c2-type "${2:-/dev/tty1}" >/dev/null 2>&1
}

logged_in=no
for attempt in 1 2 3 4 5 6; do
	if pgrep -x sway >/dev/null 2>&1; then
		logged_in=yes
		say "a sway session is already up before attempt $attempt"
		break
	fi
	type_text "$USER_NAME\r"
	sleep 5
	type_text "$(printf '%s\r' "$pw")"
	sleep 12
	if pgrep -x sway >/dev/null 2>&1; then
		logged_in=yes
		break
	fi
	say "login attempt $attempt did not produce a sway session"
done
if [ "$logged_in" = yes ]; then
	check "a sway session is up for the test" 0 "sway is running after logging in as the test user"
else
	check "a sway session is up for the test" 1 "no sway process after 6 attempts to log in through greetd"
	diag "greeter journal" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'tuigreet|greetd|pam_unix|authentication' | tail -8 | tr '\n' ' ' | cut -c1-400)"
	emit "SELFTEST END"
	exit 1
fi
sleep 8

swaysock=$(find /run/user/1000 -maxdepth 1 -type s -name 'sway-ipc.*.sock' 2>/dev/null | sort | head -1)
wl_display=$(find /run/user/1000 -maxdepth 1 -type s -name 'wayland-*' 2>/dev/null | sort | head -1)
if [ -n "$swaysock" ] && [ -n "$wl_display" ]; then
	check "the session has its own IPC sockets" 0 "sway ipc and wayland-1 sockets are both in /run/user/1000"
else
	check "the session has its own IPC sockets" 1 \
		"sway ipc=${swaysock:-none} wayland=${wl_display:-none} — a launch without them is a guess"
fi

as_user() { # command... — L1's own helper, verbatim
	setpriv --reuid="$USER_UID" --regid="$USER_UID" --init-groups \
		env HOME="/home/$USER_NAME" USER="$USER_NAME" LOGNAME="$USER_NAME" \
		XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
		WAYLAND_DISPLAY="${wl_display##*/}" DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus "$@"
}
# WAYLAND_DISPLAY: grim is a Wayland client; r5 "grim failed or wrote nothing" for
# every window sway had just reported. The session bus: AT-SPI lives on the USER's
# bus, which a root process without this address never sees.

window_rect_of() { # app-pid -> "x=.. y=.. w=.. h=..", from sway's OWN tree
	local want=$1
	window_tree >/tmp/l3-tree.json 2>/dev/null || true
	jq -r --argjson want "$want" '
		[ .. | objects
		  | select(.pid? == $want and (.rect.width // 0) > 2) ]
		| .[0] // empty
		| if . == null then empty
		  elif .rect then "x=\(.rect.x) y=\(.rect.y) w=\(.rect.width) h=\(.rect.height)"
		  else empty end
	' /tmp/l3-tree.json 2>/dev/null | head -1
}
window_tree() {
	as_user swaymsg -t get_tree 2>/dev/null
}

wait_for_window() { # app-pid, seconds; a tree grows on the first frame, so WAIT
	local want=$1 limit=${2:-25} waited=0 rect
	while [ "$waited" -lt "$limit" ]; do
		rect=$(window_rect_of "$want")
		if [ -n "$rect" ]; then
			printf '%s' "$rect"
			return 0
		fi
		sleep 1
		waited=$((waited + 1))
	done
	return 1
}

window_title_of() { # app-pid -> the window's title in sway's tree ("": none)
	local want=$1
	window_tree >/tmp/l3-tree.json 2>/dev/null || true
	jq -r --argjson want "$want" '
		[ .. | objects
		  | select(.pid? == $want and (.rect.width // 0) > 2) ]
		| .[0] // empty
		| .name // empty
	' /tmp/l3-tree.json 2>/dev/null | head -1
}

# NOTE 13 §1: the first window is often a SPLASH. r10's -ar.png for gcompris
# (logo, mascot, "Made by KDE") and tuxpaint ("Tux Paint", "Version: 0.9.34")
# were screens with NO UI text, and an enumerated Arabic proof PASS sat on
# them. Which window shows the app's UI is MEASURED from sway's tree: the
# splash ends and the main window either changes the TITLE (this pid's own
# .name) or its RECT, and one of the two moves now. The output SAYS which.
wait_main_window() { # app-pid -> "title ... -> ..." or "neither changed in ..."
	local pid=$1 base_title base_rect title rect waited=0
	base_title=$(window_title_of "$pid")
	base_rect=$(window_rect_of "$pid")
	while [ "$waited" -lt 45 ]; do
		sleep 3
		waited=$((waited + 3))
		title=$(window_title_of "$pid")
		rect=$(window_rect_of "$pid")
		if [ "$title" != "$base_title" ] && [ -n "$title" ]; then
			printf 'the main window is here by its TITLE after %ds: [%s] -> [%s]' "$waited" "${base_title:-(nothing)}" "$title"
			return 0
		fi
		if [ "$rect" != "$base_rect" ] && [ -n "$rect" ]; then
			printf 'the main window is here by its RECT after %ds: [%s] -> [%s]' "$waited" "${base_rect:-(nothing)}" "$rect"
			return 0
		fi
	done
	printf 'neither title nor rect changed in 45 s (sampled: title=[%s] rect=[%s])' "${base_title:-(nothing)}" "${base_rect:-(nothing)}"
	return 0
}

app_binary() { # desktop_id -> the binary its OWN Exec line names (field codes dropped)
	sed -n 's/^Exec=//p' "/usr/share/applications/$1" 2>/dev/null |
		head -1 | sed 's/ %[^ ]*//g' | awk '{print $1}'
}

# START an app IN the session, as the user, and get its REAL pid. swaymsg exec
# does not answer with the client's pid, so sway runs a small launcher that
# writes its own $$ and then execs the app: exec keeps the SAME pid, so the
# file holds the pid of the process that becomes the app.
# r4 measured two faults in the old inline form: sway starts the command
# ASYNCHRONOUSLY, so the pidfile was read before it existed ("the exec line
# started nothing"), and the escaped \$\$ reached the file as a literal "$$".
# A launcher FILE needs no escaping, and the pidfile is WAITED for.
start_in_session() { # pidfile, env-assignments..., binary — ONE assignment per argument:
	# r5 passed "A=1 LANGUAGE=ar" as one, %q kept it whole, and the app got
	# A="1 LANGUAGE=ar" and no LANGUAGE at all.
	local pidfile=$1 launcher=/tmp/l3-launch.sh waited=0
	shift
	rm -f "$pidfile"
	{
		printf '#!/bin/sh\n'
		printf 'echo $$ > %s\n' "$pidfile"
		printf 'exec env'
		printf ' %q' "$@"
		# The app's own stderr, so a launch that shows no window can say why.
		printf ' >/tmp/l3-app-stderr.log 2>&1\n'
	} >"$launcher"
	chmod 755 "$launcher"
	as_user swaymsg exec "$launcher" >/tmp/l3-swaymsg.out 2>&1
	while [ "$waited" -lt 10 ]; do
		if [ -s "$pidfile" ] && grep -qx '[0-9][0-9]*' "$pidfile"; then
			cat "$pidfile"
			return 0
		fi
		sleep 1
		waited=$((waited + 1))
	done
	return 1
}

stop_pid() { # pid — by PID, never a pattern (the house rule)
	# The app must be GONE before the next one starts. r7's Thonny "Arabic
	# screenshot" was a Tux Paint window still on screen over Thonny's rect,
	# and the not-one-colour check passed on the wrong app's pixels. sway's
	# kill is a polite request; the pid is waited for, then TERM, then KILL.
	[ -n "$1" ] || return 0
	local waited=0
	as_user swaymsg "[pid=$1]" kill >/dev/null 2>&1 || true
	while kill -0 "$1" 2>/dev/null && [ "$waited" -lt 8 ]; do sleep 1; waited=$((waited + 1)); done
	if kill -0 "$1" 2>/dev/null; then
		kill -TERM "$1" 2>/dev/null; sleep 2
		kill -0 "$1" 2>/dev/null && kill -KILL "$1" 2>/dev/null
		say "pid $1 ignored sway's kill and was TERMinated"
	fi
}

# The window under test is FOCUSED before its rect is read and cropped, so the
# crop is that window's own pixels and nothing floats over it.
focus_window() { # pid -> rect after focusing
	as_user swaymsg "[pid=$1]" focus >/dev/null 2>&1 || true
	sleep 1
	window_rect_of "$1"
}

# AT-SPI, selected BY PID, as the user (the a11y bus is the user's). Prints
# "APP-ARABIC <name>", "FRAMEWORK-ARABIC <name>", "PID-FOUND-EMPTY saw: <first
# names>" or "PID-NOT-IN-TREE <pids>".
# The APP-ARABIC/FRAMEWORK-ARABIC split is note 11 item A: r9's proof passed
# on FRAMEWORK words («اضبط اللغة...», «أغلق») and the app's own menu stayed
# English in the same screenshot. argv[2] is this app's own .mo files; an
# Arabic AT-SPI name passes ONLY when it is one of THEIR msgstrs.
cat >/tmp/l3-a11y.py <<'PYEOF'
import sys, gettext, os
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi
pid = int(sys.argv[1])
own_files = [f for f in sys.argv[2].split() if f.endswith(".mo")]
ARABIC = (0x0600, 0x06FF)

# NOTE 13 §3: a string that is ALSO a msgstr of any OTHER app's .mo in the
# image's Arabic catalogue (e.g. «مساعدة», which the KF framework catalogues
# ship too) is not proof of THIS app's catalogue. Proof set = own - everyone else.
def arabic_msgstrs(path):
    with open(path, "rb") as fh:
        catalog = gettext.GNUTranslations(fh)._catalog or {}
    return {str(t).strip() for t in catalog.values()
            if isinstance(t, str) and any(ARABIC[0] <= ord(c) <= ARABIC[1] for c in t)}

LOCDIR = "/usr/share/locale/ar/LC_MESSAGES"
own_all = set()
own_stats = []
for mo in own_files:
    try:
        got = arabic_msgstrs(os.path.join(LOCDIR, mo))
        own_all |= got
        own_stats.append("%s: %d" % (mo, len(got)))
    except (OSError, ValueError) as e:
        own_stats.append("%s: UNREADABLE %s" % (mo, type(e).__name__))
others_all = set()
others_count = 0
for mo in sorted(os.listdir(LOCDIR)):
    if not mo.endswith(".mo") or mo in own_files:
        continue
    others_count += 1
    try:
        others_all |= arabic_msgstrs(os.path.join(LOCDIR, mo))
    except (OSError, ValueError):
        pass
own_all -= others_all
loaded = ["proof msgs: %s" % ", ".join(own_stats) if own_stats else "-",
          "after excluding %d shared Arabic strings from %d other .mo files: %d proof strings remain"
          % (len(others_all), others_count, len(own_all))]
seen = []
errors = []
framework_name = [None]
budget = [4000]

def has_arabic(text):
    return any(ARABIC[0] <= ord(c) <= ARABIC[1] for c in text)

def walk(node, depth):
    if depth > 14 or budget[0] <= 0:
        return None
    budget[0] -= 1
    try:
        name = (node.get_name() or "").strip()
        if name and len(seen) < 6 and name not in seen:
            seen.append(name[:24])
        if has_arabic(name):
            if name in own_all:
                return name[:60]
            if framework_name[0] is None:
                framework_name[0] = name[:40]
        # BY INDEX: PyGObject does not iterate an Atspi.Accessible
        for i in range(node.get_child_count()):
            got = walk(node.get_child_at_index(i), depth + 1)
            if got:
                return got
    except Exception as error:
        errors.append(type(error).__name__)
        return None
    return None

desktop = Atspi.get_desktop(0)
pids = []
for i in range(desktop.get_child_count()):
    app = desktop.get_child_at_index(i)
    try:
        app_pid = app.get_process_id()
    except Exception:
        app_pid = -1
    pids.append(str(app_pid))
    if app_pid == pid:
        got = walk(app, 0)
        if got:
            print("APP-ARABIC %s :: own-catalogue %s" % (got, "; ".join(loaded)))
        elif framework_name[0] is not None:
            print("FRAMEWORK-ARABIC %s :: own-catalogue %s" % (framework_name[0], "; ".join(loaded)))
        else:
            print("PID-FOUND-EMPTY %d nodes, saw: %s%s" % (
                4000 - budget[0], " | ".join(seen), (" ERRORS " + ",".join(sorted(set(errors)))) if errors else ""))
        sys.exit(0)
print("PID-NOT-IN-TREE " + ",".join(pids[:6]))
PYEOF
a11y_arabic() { # pid, this-app's own .mo files (space-separated)
	# NOTE 11 item D: r9's KTouch probe ran ONCE, about 2 s after the window
	# appeared, and read PID-NOT-IN-TREE while the app was still registering
	# on the a11y bus. The probe RETRIES until the pid is on the bus or the
	# budget is out, and the final output carries the elapsed time, so "not
	# in the tree" is measured, not assumed.
	local pid=$1 domain=$2 out="" i=0 elapsed=""
	# 15 tries measured: r11's ktouch was still off the a11y bus after the old
	# 10 s budget ("after 10s of retrying: PID-NOT-IN-TREE 725,669,808") --
	# give the bus 30 s before saying it never registers.
	while : ; do
		out="$(as_user python3 /tmp/l3-a11y.py "$pid" "${domain:--}" 2>&1 | tail -1)"
		case "$out" in
		PID-NOT-IN-TREE*)
			if [ "$i" -ge 15 ]; then
				elapsed=$((i * 2))
				printf 'after %ds of retrying: %s\n' "$elapsed" "$out"
				return 0
			fi
			sleep 2
			i=$((i + 1))
			;;
		*)
			printf '%s\n' "$out"
			return 0
			;;
		esac
	done
}

# NOTE 17 item 1: when the AT-SPI tree gives nothing for a pid (r14's KTouch
# is PID-NOT-IN-TREE after 30 s of retrying), fall back to the window TITLE
# from sway's OWN tree, tested against the SAME own-catalogue set -- this
# app's .mo files minus every Arabic string any OTHER .mo in the image
# ships -- so a title that is ONLY ktouch's own string is APP-ARABIC (PASS),
# a title shared with another .mo is FRAMEWORK-ARABIC (FAIL), and an empty
# title is the old PID-NOT-IN-TREE answer (FAIL). The python is stdlib-only
# (no gi): it loads .mo catalogues, not the a11y bus. L3_LOCDIR defaults to
# the image's LC_MESSAGES; the host proof overrides it with stub .mo files.
cat >/tmp/l3-title-arabic.py <<'PYEOF'
import sys, gettext, os
title = sys.argv[1]
own_files = [f for f in sys.argv[2].split() if f.endswith(".mo")]
ARABIC = (0x0600, 0x06FF)
def arabic_msgstrs(path):
    with open(path, "rb") as fh:
        catalog = gettext.GNUTranslations(fh)._catalog or {}
    return {str(t).strip() for t in catalog.values()
            if isinstance(t, str) and any(ARABIC[0] <= ord(c) <= ARABIC[1] for c in t)}
def has_arabic(text):
    return bool(text) and any(ARABIC[0] <= ord(c) <= ARABIC[1] for c in text)
LOCDIR = os.environ.get("L3_LOCDIR", "/usr/share/locale/ar/LC_MESSAGES")
own_all = set()
own_stats = []
for mo in own_files:
    try:
        got = arabic_msgstrs(os.path.join(LOCDIR, mo))
        own_all |= got
        own_stats.append("%s: %d" % (mo, len(got)))
    except (OSError, ValueError) as e:
        own_stats.append("%s: UNREADABLE %s" % (mo, type(e).__name__))
others_all = set()
others_count = 0
for mo in sorted(os.listdir(LOCDIR)):
    if not mo.endswith(".mo") or mo in own_files:
        continue
    others_count += 1
    try:
        others_all |= arabic_msgstrs(os.path.join(LOCDIR, mo))
    except (OSError, ValueError):
        pass
exclusive_own = own_all - others_all
loaded = ["proof msgs: %s" % ", ".join(own_stats) if own_stats else "-",
          "after excluding %d shared Arabic strings from %d other .mo files: %d proof strings remain"
          % (len(others_all), others_count, len(exclusive_own))]
if not title:
    print("NO-TITLE")
elif title in exclusive_own:
    print("APP-ARABIC %s :: own-catalogue %s" % (title[:60], "; ".join(loaded)))
elif has_arabic(title):
    print("FRAMEWORK-ARABIC %s :: own-catalogue %s" % (title[:60], "; ".join(loaded)))
else:
    print("NOT-ARABIC %s" % title[:60])
PYEOF
title_arabic() { # title, this-app's own .mo files (space-separated)
	# NOTE 17 item 1: the SAME exclusion as a11y_arabic -- own minus every
	# other .mo in LC_MESSAGES. Prints APP-ARABIC <title>, FRAMEWORK-ARABIC
	# <title>, NOT-ARABIC <title>, or NO-TITLE (empty). Stdlib-only: no AT-SPI bus is needed,
	# only the catalogue the build put in /usr/share/locale/ar/LC_MESSAGES.
	local title=$1 domain=$2
	[ -n "$title" ] || { printf 'NO-TITLE\n'; return 0; }
	as_user L3_LOCDIR="${L3_LOCDIR:-/usr/share/locale/ar/LC_MESSAGES}" \
		python3 /tmp/l3-title-arabic.py "$title" "${domain:--}" 2>&1 | tail -1
}

# --- PHASE 1 -------------------------------------------------------------------------
if [ "$phase" = 1 ]; then

	# --- the catalogue, read by the hub's OWN module -------------------------------------
	catalog_report=$(python3 - <<'PYEOF' 2>&1
import sys
sys.path.insert(0, "/usr/lib/python3/dist-packages")
from clayos_learn.catalog import load_catalogue
from pathlib import Path

expected = {
    "org.kde.gcompris.desktop": ["little", "explorers"],
    "tuxpaint.desktop": ["little", "explorers"],
    "org.kde.ktouch.desktop": ["explorers", "makers"],
    "org.kde.kturtle.desktop": ["explorers", "makers"],
    "org.kde.kbruch.desktop": ["explorers", "makers"],
    "org.kde.kgeography.desktop": ["explorers", "makers"],
    "org.thonny.Thonny.desktop": ["makers", "grownups"],
    "org.kde.marble.desktop": ["explorers", "makers"],
}
catalogue = load_catalogue(Path("/usr/share/clayos-learn/catalog.d"))
ids = {}
for entry in catalogue.entries:
    ids[entry.desktop_id] = entry
print("VALID %d REPORTED %d" % (len(catalogue.entries), len(catalogue.errors)))
for d in sorted(expected):
    if d not in ids:
        print("MISSING %s" % d)
    elif sorted(ids[d].groups) != sorted(expected[d]):
        print("GROUPS %s want=%s got=%s" % (
            d, sorted(expected[d]), sorted(ids[d].groups)))
    else:
        print("OK %s" % d)
for d in sorted(ids):
    if d not in expected:
        print("EXTRA %s" % d)
PYEOF
) || true
	diag "the catalogue, as the hub's own module reads it" \
		"$(printf '%s\n' "$catalog_report" | tr '\n' ' ' | cut -c1-460)"
	bad=$(printf '%s\n' "$catalog_report" | grep -cE '^(MISSING|GROUPS|EXTRA)' || true)
	if [ "$bad" -eq 0 ] && printf '%s\n' "$catalog_report" | grep -q '^VALID 8 '; then
		valid_line=$(printf '%s\n' "$catalog_report" | sed -n 's/^VALID //p')
		check "every L3 catalogue entry is valid in the right age groups" 0 \
			"$valid_line entries and 0 errors — the hub's own module, not this script's judgment"
	else
		check "every L3 catalogue entry is valid in the right age groups" 1 \
			"$(printf '%s\n' "$catalog_report" | grep -E '^(MISSING|GROUPS|EXTRA|VALID)' | head -2 | tr '\n' ' ' | cut -c1-200)"
	fi

	# --- the hub shows the entries, through the hub's own dumped layout --------------------
	# L1's mechanism, verbatim: the hub's test hook writes its layout, including
	# every entry it shows, and the gate reads the dump.
	DUMP_BASE=/tmp/clayos-learn-hub
	rm -f "$DUMP_BASE".*.json
	hub_dump_ok=no
	setpriv --reuid="$USER_UID" --regid="$USER_UID" --init-groups \
		env HOME="/home/$USER_NAME" USER="$USER_NAME" LOGNAME="$USER_NAME" \
		XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" WAYLAND_DISPLAY="${wl_display##*/}" \
		CLAYOS_LEARN_TEST_DUMP="$DUMP_BASE" clayos-learn \
		>/tmp/l3-hub.log 2>&1 &
	dump_hub_pid=$!
	hub_waited=0
	while [ "$hub_waited" -lt 40 ]; do
		[ -s "$DUMP_BASE.en.json" ] && { hub_dump_ok=yes; break; }
		sleep 1
		hub_waited=$((hub_waited + 1))
	done
	if [ "$hub_dump_ok" = yes ]; then
		missing=""
		for app in "${APPS[@]}"; do
			this_id=${app%%|*}
			# The dump's real shape (hub.py): .shown_by_group[<group>] is what the hub
			# SHOWS, .catalogue.entries[].groups is where the entry says it belongs.
			# r4/r5 read a top-level .entries that does not exist, so every id was
			# "missing" and after the purge "0 entries" passed on an empty read.
			# An id passes only when the groups that show it are exactly its own.
			jq -e --arg id "$this_id" '
				([.catalogue.entries[] | select(.desktop_id == $id) | .groups[]] | sort) as $want
				| ([.shown_by_group | to_entries[] | select(.value | index($id)) | .key] | sort) as $got
				| ($want | length) > 0 and $want == $got' "$DUMP_BASE.en.json" >/dev/null 2>&1 || missing="$missing ${this_id}"
		done
		seen_count=$(jq -r '[.shown_by_group[]] | add | unique | length' "$DUMP_BASE.en.json" 2>/dev/null)
		if [ -z "$missing" ]; then
			check "the hub shows every L3 entry under its group" 0 \
				"the hub's own dump shows $seen_count distinct entries, and each of the 8 L3 ids is shown in exactly its own groups"
		else
			check "the hub shows every L3 entry under its group" 1 \
				"the hub's dump ($seen_count distinct entries shown) does not show these in exactly their own groups:$missing"
		fi
	else
		check "the hub shows every L3 entry under its group" 1 \
			"the hub wrote no layout dump in 40s: $(tail -c 180 /tmp/l3-hub.log 2>/dev/null | tr '\n' ' ')"
	fi
	# The dump hub is a measurement tool, not a window for the child: it is
	# stopped by PID before the activation check starts its own Arabic hub.
	stop_pid "$dump_hub_pid"

	# --- activating a hub row opens the app in Arabic (AT-SPI, NOT start_in_session) ---
	# THE DEFECT THIS CHECK EXISTS FOR (L3 review C3): the hub's rows were two
	# Gtk.Labels and NO package had any launch code. This check does what a child
	# does -- it ACTIVATES the row in the accessibility tree -- and then reads the
	# kernel's own /proc/<pid>/environ of the app the HUB started. It never calls
	# start_in_session: that would start the app itself and prove nothing about
	# the hub.
	ACTIVATION_ID=org.kde.kbruch.desktop
	ACTIVATION_GROUP=explorers
	ACTIVATION_TITLE=$(jq -r --arg id "$ACTIVATION_ID" \
		'select(.desktop_id == $id) | .title.ar' \
		/usr/share/clayos-learn/catalog.d/*.json 2>/dev/null | head -1)
	ACTIVATION_BIN=$(app_binary "$ACTIVATION_ID")
	ACTIVATION_BIN_PATH=$(command -v "$ACTIVATION_BIN" 2>/dev/null || true)

	# The a11y probe: find the row by its Arabic title, then call do_action on
	# the row (or the nearest ancestor that exposes an action). It prints one
	# line: ACTIVATED <name> action=<n>, NO-ACTION-FOR-ROW ..., HUB-NOT-IN-TREE
	# ..., or NO-A11Y-BUS.
	cat >/tmp/l3-hub-activate.py <<'PYEOF'
import sys
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi

pid = int(sys.argv[1])
wanted = sys.argv[2]
budget = [8000]
seen = []


def text_of(node):
    try:
        return (node.get_name() or "").strip()
    except Exception:
        return ""


def role_of(node):
    try:
        return node.get_role_name() or "?"
    except Exception:
        return "?"


def action_of(node):
    # Atspi's Action interface: get_action_iface() is None for a node with no
    # actions; get_n_actions/do_action are its methods (there is no
    # get_action_count -- calling it raised, was caught, and nothing could ever
    # be activated: verify-l3 at 553e3d1).
    try:
        iface = node.get_action_iface()
    except Exception:
        return None
    if iface is None:
        return None
    try:
        count = iface.get_n_actions()
    except Exception:
        return None
    for index in range(count):
        try:
            if iface.do_action(index):
                return index
        except Exception:
            pass
    return None


def activate(node):
    # A label has no action; its row does. Walk UP, never sideways: the row
    # under the title is the one the child tapped, not the first row on the
    # screen.
    current = node
    for _ in range(10):
        if current is None:
            break
        index = action_of(current)
        if index is not None:
            return text_of(current) or text_of(node), index
        try:
            current = current.get_parent()
        except Exception:
            break
    return None


def walk(node, depth):
    if depth > 16 or budget[0] <= 0:
        return None
    budget[0] -= 1
    name = text_of(node)
    if name and len(seen) < 16 and name not in seen:
        seen.append("%s[%s]" % (name[:28], role_of(node)))
    if name == wanted or (wanted and wanted in name):
        got = activate(node)
        if got is not None:
            return got
    try:
        count = node.get_child_count()
    except Exception:
        count = 0
    for index in range(count):
        try:
            child = node.get_child_at_index(index)
        except Exception:
            continue
        if child is not None:
            got = walk(child, depth + 1)
            if got is not None:
                return got
    return None


try:
    desktop = Atspi.get_desktop(0)
except Exception as error:
    print("NO-A11Y-BUS %s" % type(error).__name__)
    sys.exit(0)

pids = []
for index in range(desktop.get_child_count()):
    app = desktop.get_child_at_index(index)
    try:
        app_pid = app.get_process_id()
    except Exception:
        app_pid = -1
    pids.append(str(app_pid))
    if app_pid != pid:
        continue
    got = walk(app, 0)
    if got is not None:
        print("ACTIVATED %s action=%d" % (got[0][:60], got[1]))
    else:
        print("NO-ACTION-FOR-ROW %s saw: %s" % (wanted, " | ".join(seen)))
    sys.exit(0)
print("HUB-NOT-IN-TREE pid=%d pids=%s" % (pid, ",".join(pids[:8])))
PYEOF

	activate_hub_row() { # hub-pid, row-title
		local pid=$1 title=$2 out="" i=0
		while [ "$i" -lt 15 ]; do
			out="$(as_user python3 /tmp/l3-hub-activate.py "$pid" "$title" 2>&1 | tail -1)"
			case "$out" in
			HUB-NOT-IN-TREE*)
				sleep 2
				i=$((i + 1))
				;;
			*)
				printf '%s\n' "$out"
				return 0
				;;
			esac
		done
		printf '%s\n' "$out"
	}

	pids_with_exe() { # program-path -> pids whose /proc/<pid>/exe is that program
		local want=$1 p exe
		for p in /proc/[0-9]*; do
			exe=$(readlink "$p/exe" 2>/dev/null) || continue
			[ -n "$exe" ] || continue
			if [ "$exe" = "$want" ] || [ "${exe##*/}" = "${want##*/}" ]; then
				printf '%s\n' "${p##*/}"
			fi
		done
	}

	ACTIVATION_DUMP=/tmp/clayos-learn-hub-activation
	rm -f "$ACTIVATION_DUMP".*.json
	setpriv --reuid="$USER_UID" --regid="$USER_UID" --init-groups \
		env HOME="/home/$USER_NAME" USER="$USER_NAME" LOGNAME="$USER_NAME" \
		XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" \
		WAYLAND_DISPLAY="${wl_display##*/}" \
		DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
		CLAYOS_LEARN_TEST_DUMP="$ACTIVATION_DUMP" \
		clayos-learn --language ar --group "$ACTIVATION_GROUP" \
		>/tmp/l3-hub-activation.log 2>&1 &
	activation_hub_pid=$!
	activation_hub_rect=$(wait_for_window "$activation_hub_pid" 40)
	activation_out=""
	activation_app_pid=""
	activation_language=""
	activation_lc_messages=""
	activation_lc_all=""
	activation_app_rect=""
	if [ -z "$activation_hub_rect" ]; then
		check "activating a hub row opens the app in Arabic" 1 \
			"the Arabic hub did not put a window in sway's tree in 40s: $(tail -c 180 /tmp/l3-hub-activation.log 2>/dev/null | tr '\n' ' ')"
	else
		if [ -z "$ACTIVATION_TITLE" ]; then
			activation_out="NO-ARABIC-TITLE-IN-THE-CATALOGUE-FOR-$ACTIVATION_ID"
		elif [ -z "$ACTIVATION_BIN_PATH" ]; then
			activation_out="NO-BINARY-NAMED-BY-$ACTIVATION_ID"
		else
			activation_out=$(activate_hub_row "$activation_hub_pid" "$ACTIVATION_TITLE")
		fi
		case "$activation_out" in
		ACTIVATED*)
			activation_waited=0
			while [ "$activation_waited" -lt 30 ]; do
				activation_app_pid=$(pids_with_exe "$ACTIVATION_BIN_PATH" | head -1)
				[ -n "$activation_app_pid" ] && break
				sleep 1
				activation_waited=$((activation_waited + 1))
			done
			if [ -n "$activation_app_pid" ]; then
				activation_env=$(tr '\0' '\n' <"/proc/$activation_app_pid/environ" 2>/dev/null)
				activation_language=$(printf '%s\n' "$activation_env" | grep -m1 '^LANGUAGE=' || true)
				activation_lc_messages=$(printf '%s\n' "$activation_env" | grep -m1 '^LC_MESSAGES=' || true)
				activation_lc_all=$(printf '%s\n' "$activation_env" | grep -m1 '^LC_ALL=' || true)
				activation_app_rect=$(wait_for_window "$activation_app_pid" 20)
			fi
			;;
		esac
		if [ -n "$activation_app_pid" ] \
			&& [ "$activation_language" = "LANGUAGE=ar" ] \
			&& [ "$activation_lc_messages" = "LC_MESSAGES=ar_JO.UTF-8" ] \
			&& [ -z "$activation_lc_all" ] \
			&& [ -n "$activation_app_rect" ]; then
			check "activating a hub row opens the app in Arabic" 0 \
				"AT-SPI said [$activation_out]; the hub started $ACTIVATION_ID as pid $activation_app_pid with $activation_language $activation_lc_messages and NO LC_ALL (the kernel's /proc/$activation_app_pid/environ), and its window is $activation_app_rect"
		else
			check "activating a hub row opens the app in Arabic" 1 \
				"AT-SPI said [$activation_out]; app pid=${activation_app_pid:-none} ${activation_language:-LANGUAGE=ABSENT} ${activation_lc_messages:-LC_MESSAGES=ABSENT} ${activation_lc_all:+$activation_lc_all (LC_ALL MUST BE ABSENT)} window=${activation_app_rect:-none} — activating the hub row did not start $ACTIVATION_ID with the Arabic carrier"
		fi
	fi
	stop_pid "$activation_app_pid"
	stop_pid "$activation_hub_pid"

	# --- the children, through the Family CLI (L2's way) ----------------------------------
	as_parent() { # command... — runs as root in the guest, which the helper needs
		script -qec "$*" /dev/null 2>&1
	}
	as_parent_with_password() { # password, command... — the password rides stdin
		local password=$1
		shift
		printf '%s\n' "$password" | script -qec "$*" /dev/null >/tmp/l3-family-add.log 2>&1
	}
	set_for() { # user, key, value
		as_parent "clayos-family set $1 $2 $3" >/tmp/l3-family-set.log 2>&1
	}

	as_parent_with_password "$pw" "clayos-family add $STRICT --group explorers --language en --password-stdin"
	strict_add_rc=$?
	as_parent_with_password "$pw" "clayos-family add $PERMISSIVE --group makers --language ar --password-stdin"
	permissive_add_rc=$?
	strict_uid=$(id -u "$STRICT" 2>/dev/null)
	permissive_uid=$(id -u "$PERMISSIVE" 2>/dev/null)
	if [ "$strict_add_rc" -eq 0 ] && [ "$permissive_add_rc" -eq 0 ] \
		&& [ -n "$strict_uid" ] && [ -n "$permissive_uid" ]; then
		check "the two children exist with their own languages" 0 \
			"clayos-family add created $STRICT (en/add rc $strict_add_rc) and $PERMISSIVE (ar/add rc $permissive_add_rc), uids $strict_uid and $permissive_uid"
		diag "the permissive child's policy" "$(as_parent "clayos-family get $PERMISSIVE" 2>&1 | tr '\n' ' ' | cut -c1-220)"
	else
		check "the two children exist with their own languages" 1 \
			"add rc $strict_add_rc/$permissive_add_rc, uids ${strict_uid:-NONE}/${permissive_uid:-NONE}: $(tail -c 180 /tmp/l3-family-add.log 2>/dev/null | tr '\n' ' ')"
	fi

	# --- the Family toggle, measured on the kernel's exec permission (D.6) -----------------
	# The blocked app is a REAL L3 catalogue app: that is the shelf the toggle
	# exists for. The strict child is refused by the KERNEL (exec says
	# Permission denied before any of the app's code runs); the permissive
	# child, whose policy allows the app, execs it.
	BLOCKED_BIN=$(app_binary "$BLOCKED_ID")
	block_bin_ok=no
	if [ -n "$BLOCKED_BIN" ] && command -v "$BLOCKED_BIN" >/dev/null 2>&1; then
		block_bin_ok=yes
	fi
	if [ "$block_bin_ok" = yes ]; then
		set_for "$STRICT" "app" "$BLOCKED_ID=blocked"
		set_for "$PERMISSIVE" "app" "$BLOCKED_ID=allowed"

		strict_out=$(setpriv --reuid="$strict_uid" --regid="$strict_uid" --init-groups \
			/bin/sh -c "exec $BLOCKED_BIN" 2>&1)
		strict_exec_rc=$?
		permissive_out=$(setpriv --reuid="$permissive_uid" --regid="$permissive_uid" --init-groups \
			env QT_QPA_PLATFORM=offscreen timeout 6 /bin/sh -c "exec $BLOCKED_BIN" 2>&1)
		permissive_exec_rc=$?

		if [ "$strict_exec_rc" -eq 126 ] && printf '%s' "$strict_out" | grep -q 'Permission denied'; then
			check "the strict child cannot run the blocked app" 0 \
				"$STRICT exec of $BLOCKED_BIN returned 126: shell says $(printf '%s' "$strict_out" | tail -1 | cut -c1-70) — the KERNEL refused, not the app"
		else
			check "the strict child cannot run the blocked app" 1 \
				"$STRICT exec of $BLOCKED_BIN returned $strict_exec_rc, not 126 with Permission denied: $(printf '%s' "$strict_out" | tail -1 | cut -c1-90)"
		fi

		case "$permissive_exec_rc" in
		0)
			permissive_work="the app exited on its own within 6s: $(printf '%s' "$permissive_out" | tail -1 | cut -c1-70)"
			;;
		124)
			permissive_work="it RAN for 6s and the timeout took it — 124 means the exec was allowed and the app was alive"
			;;
		*)
			permissive_work="exec returned $permissive_exec_rc: $(printf '%s' "$permissive_out" | tail -1 | cut -c1-90)"
			;;
		esac
		if [ "$permissive_exec_rc" -eq 0 ] || [ "$permissive_exec_rc" -eq 124 ]; then
			check "the permissive child can run the same app" 0 \
				"$PERMISSIVE exec of $BLOCKED_BIN — $permissive_work"
		else
			check "the permissive child can run the same app" 1 \
				"$PERMISSIVE exec of $BLOCKED_BIN — $permissive_work"
		fi
	else
		check "the strict child cannot run the blocked app" 1 \
			"$BLOCKED_ID's Exec line names ${BLOCKED_BIN:-NOTHING} and it is not on this machine"
		check "the permissive child can run the same app" 1 \
			"$BLOCKED_ID's Exec line names ${BLOCKED_BIN:-NOTHING} and it is not on this machine"
	fi

	# --- the wrapper AND the real program (Freebuff L3 review #1) ---------------------------
	# org.thonny.Thonny.desktop's Exec is the wrapper clayos-learn-apps ships
	# (/usr/libexec/clayos-learn-apps/thonny-first-run, L3's divert); the real
	# program is the entry's TryExec (/usr/bin/thonny). A parent who blocks
	# Thonny blocks BOTH: taking the permission away from the wrapper alone
	# leaves the real program executable, and a child who names it runs the
	# app the parent blocked. The measurement is the KERNEL's: the named ACL
	# entry getfacl prints for this child, and the exit code of exec'ing the
	# real program as that child (126 + "Permission denied" is the kernel,
	# before any of Thonny's code runs).
	THONNY_ID=org.thonny.Thonny.desktop
	THONNY_REAL=/usr/bin/thonny
	if [ -x "$THONNY_REAL" ]; then
		set_for "$STRICT" "app" "$THONNY_ID=blocked"
		thonny_acl=$(getfacl -cp "$THONNY_REAL" 2>/dev/null)
		# getfacl names the entry by account when the name resolves and by uid
		# when it does not; both are the same entry.
		thonny_entry=$(printf '%s\n' "$thonny_acl" |
			grep -E "^user:(${STRICT}|${strict_uid}):" | head -1)
		thonny_out=$(setpriv --reuid="$strict_uid" --regid="$strict_uid" --init-groups \
			timeout 6 /bin/sh -c "exec $THONNY_REAL" 2>&1)
		thonny_rc=$?
		if [ -n "$strict_uid" ] && printf '%s' "$thonny_entry" | grep -qE ':---$' \
			&& [ "$thonny_rc" -eq 126 ] \
			&& printf '%s' "$thonny_out" | grep -q 'Permission denied'; then
			check "a blocked Thonny leaves /usr/bin/thonny without execute for the strict child" 0 \
				"$THONNY_ID blocked for $STRICT: getfacl on $THONNY_REAL says '${thonny_entry}', and exec as $STRICT returned 126 ($(printf '%s' "$thonny_out" | tail -1 | cut -c1-60)) — the KERNEL refused the real program, not only the wrapper"
		else
			check "a blocked Thonny leaves /usr/bin/thonny without execute for the strict child" 1 \
				"$THONNY_ID blocked for $STRICT, but getfacl on $THONNY_REAL has '${thonny_entry:-NO ENTRY FOR $STRICT}' (whole ACL: $(printf '%s' "$thonny_acl" | tr '\n' ' ' | cut -c1-150)) and exec as $STRICT returned $thonny_rc: $(printf '%s' "$thonny_out" | tail -1 | cut -c1-70)"
		fi
	else
		check "a blocked Thonny leaves /usr/bin/thonny without execute for the strict child" 1 \
			"$THONNY_REAL is not on this machine, so the program $THONNY_ID's TryExec names cannot be locked down"
	fi

	# --- the network rule, L2's way (D.5) ---------------------------------------------------
	# The test host INSIDE the guest; the permissive child (internet on)
	# reaches it FIRST — otherwise "refused" would mean nothing — and the
	# off-internet child's refusal is measured with the SAME host, against the
	# nftables counter the family helper writes.
	HTTP_COUNT=/run/clayos-l3/http-count
	start_test_host() {
		install -d /usr/local/lib/clayos-l3 /run/clayos-l3
		cat >/usr/local/lib/clayos-l3/testhost.py <<'PYEOF'
import os, socket, socketserver, sys

HTTP_PORT = 8099
COUNT_FILE = "/run/clayos-l3/http-count"

class Quiet(socketserver.BaseRequestHandler):
	def handle(self):
		data = self.request.recv(1024)
		try:
			with open(COUNT_FILE, "a", encoding="utf-8") as f:
				f.write("HTTP\n")
		except OSError:
			pass
		self.request.sendall(
			b"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nclayos-l3-test-host")

def main():
	os.makedirs("/run/clayos-l3", exist_ok=True)
	open(COUNT_FILE, "w", encoding="utf-8").close()
	socketserver.TCPServer.allow_reuse_address = True
	with socketserver.TCPServer(("127.0.0.1", HTTP_PORT), Quiet) as httpd:
		httpd.serve_forever()

if __name__ == "__main__":
	sys.exit(main())
PYEOF
		chmod 755 /usr/local/lib/clayos-l3/testhost.py
		setsid python3 /usr/local/lib/clayos-l3/testhost.py >/var/log/clayos-l3-testhost.log 2>&1 &
		sleep 2
		python3 -c "
import socket, sys
try:
    with socket.create_connection(('127.0.0.1', 8099), timeout=3) as s:
        s.sendall(b'GET / HTTP/1.0\r\n\r\n')
        data = s.recv(64)
    sys.exit(0 if b'200' in data else 1)
except OSError:
    sys.exit(1)
"
	}
	if start_test_host; then
		check "the test host is running inside the guest" 0 \
			"an HTTP server on the guest's own loopback answered GET with 200"
	else
		check "the test host is running inside the guest" 1 \
			"the HTTP server on 127.0.0.1:8099 did not come up: $(tail -c 120 /var/log/clayos-l3-testhost.log 2>/dev/null)"
	fi

	set_for "$PERMISSIVE" "internet" "on"
	set_for "$STRICT" "internet" "off"
	permissive_reach=$(setpriv --reuid="$permissive_uid" --regid="$permissive_uid" --init-groups \
		python3 -c "
import socket, sys
try:
    with socket.create_connection(('127.0.0.1', 8099), timeout=5) as s:
        s.sendall(b'GET / HTTP/1.0\r\n\r\n')
        data = s.recv(64)
    print('REACHED' if b'200' in data else 'NOREPLY')
except OSError:
    print('REFUSED')
" 2>&1)
	count_before=$(grep -c '^HTTP' "$HTTP_COUNT" 2>/dev/null || echo 0)
	strict_reach=$(setpriv --reuid="$strict_uid" --regid="$strict_uid" --init-groups \
		python3 -c "
import socket, sys
try:
    with socket.create_connection(('127.0.0.1', 8099), timeout=5) as s:
        s.sendall(b'GET / HTTP/1.0\r\n\r\n')
        data = s.recv(64)
    print('REACHED' if b'200' in data else 'NOREPLY')
except OSError:
    print('REFUSED')
" 2>&1)
	count_after=$(grep -c '^HTTP' "$HTTP_COUNT" 2>/dev/null || echo 0)

	if [ "$permissive_reach" = "REACHED" ]; then
		if [ "$strict_reach" = "REFUSED" ] && [ "$count_after" -le "$count_before" ]; then
			check "the off-internet child cannot reach the test host" 0 \
				"the permissive child REACHED it first (so the refusal means something); the strict child got a refusal, and the counter did not move ($count_before -> $count_after)"
		else
			check "the off-internet child cannot reach the test host" 1 \
				"the strict child said $(printf '%s' "$strict_reach" | cut -c1-12) with the counter $count_before -> $count_after — the rule is not the one that refused"
		fi
	else
		check "the off-internet child cannot reach the test host" 1 \
			"the permissive child with internet ON could not even reach the test host ($(printf '%s' "$permissive_reach" | cut -c1-20)), so there is no baseline: $(tail -c 100 /tmp/l3-family-set.log 2>/dev/null)"
	fi

	# --- the launches: one language carrier, one launch, one window, one shot --------------
	# NOTE 15 (also note 14 step 2): r12's seven flat shots (kgeography en+ar, marble
	# en+ar, thonny en+ar, kbruch ar - the 1003/1212-byte PNGs) were the LOCK SCREEN.
	# The app loop had grown past the session's idle timeout: clayos-desktop-config
	# runs `swayidle -w timeout 600 'swaylock -f -c 000000'`, and grim photographs
	# whatever is on the screen - a locked session's screen IS black. The product is
	# right; the harness ran past it. Two harness rules (50-clayos.conf untouched):
	#   (a) THIS session's swayidle stops by PID before the loop (idle locking is
	#       C2's subject, not L3's), with the pid said in the log;
	#   (b) before EVERY grim, a live swaylock fails the shot check with the lock
	#       wording, never with "flat colour".
	sway_lock_verdict() { # pgrep-output -> "the screen is locked (swaylock pid N)" or ""
		local p=""
		p=$(printf '%s' "$1" | head -1)
		if [ -n "$p" ]; then
			printf 'the screen is locked (swaylock pid %s)' "$p"
		fi
	}
	idle_pid=$(pgrep -u "$USER_NAME" -x swayidle 2>/dev/null | head -1)
	if [ -n "$idle_pid" ]; then
		kill "$idle_pid" 2>/dev/null
		sleep 1
		left=$(pgrep -u "$USER_NAME" -x swayidle 2>/dev/null | tr '\n' ' ')
		if [ -n "$left" ]; then
			say "the session's swayidle was sent TERM as pid $idle_pid but is STILL RUNNING (${left}): the app loop continues under the live swaylock verdict below"
		else
			say "the session's swayidle stopped: was pid $idle_pid, none left; idle locking is C2's subject, not L3's (supervisor note 15)"
		fi
	else
		say "no swayidle process for $USER_NAME to stop: the session's idle locker was not running"
	fi

	apps_measured=0
	for app in "${APPS[@]}"; do
		IFS='|' read -r desktop_id bin toolkit domain <<<"$app"
		apps_measured=$((apps_measured + 1))
		bin_path=$(app_binary "$desktop_id")
		if [ -z "$bin_path" ] || ! command -v "$bin_path" >/dev/null 2>&1; then
			check "$desktop_id launches in the session in English" 1 \
				"the entry's Exec line names ${bin_path:-NOTHING} and that binary is not on this machine"
			check "$desktop_id launches in the language its child set (Arabic)" 1 \
				"the entry's Exec line names ${bin_path:-NOTHING} and that binary is not on this machine"
			check "$desktop_id the Arabic proof that its toolkit can give" 1 \
				"the launch failed before any Arabic could be measured"
			continue
		fi

		## English: the session's own environment, nothing forced --------------------
		eng_start=$SECONDS
		pid="$(start_in_session "/tmp/l3.pid" "QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1" "$bin_path")"
		rect=""
		main_note=""
		if [ -n "$pid" ]; then
			rect=$(wait_for_window "$pid" 25)
			if [ -n "$rect" ]; then
				# The shot must show the app's UI, not its splash (note 13 §1).
				main_note=$(wait_main_window "$pid")
				rect=$(focus_window "$pid")
			fi
		fi
		if [ -n "$pid" ] && [ -n "$rect" ]; then
			check "$desktop_id launches in the session in English" 0 \
				"pid $pid started in the session and its own window entered sway's tree at $rect"
			if [ "$desktop_id" = "org.thonny.Thonny.desktop" ]; then
				# note 17 item 3: an English child is untouched — the wrapper the
				# product ships for Thonny's launch may seed only a process whose
				# LANGUAGE starts with ar, and this launch ran the session's own
				# environment. Measured BEFORE the Arabic launch below exists.
				if [ -e "/home/$USER_NAME/.config/Thonny/configuration.ini" ]; then
					check "$desktop_id the English child is untouched" 1 \
						"/home/$USER_NAME/.config/Thonny/configuration.ini EXISTS after the English first run — the wrapper seeded where note 17 says it must never"
				else
					check "$desktop_id the English child is untouched" 0 \
						"no Thonny configuration exists after the English first run: the wrapper seeds an Arabic child only, and the first-run dialog this launch shows is Thonny's own English default"
				fi
			fi
			locked=$(sway_lock_verdict "$(pgrep -u "$USER_NAME" -x swaylock 2>/dev/null)")
			if [ -n "$locked" ]; then
				check "$desktop_id the English screenshot" 1 "$locked: the shot would be the lock screen"
			else
				shot=/tmp/l3-shot.png
				rm -f "$shot"
				geom=$(printf '%s' "$rect" | sed -n 's/.*x=\([-0-9]*\) y=\([-0-9]*\) w=\([0-9]*\) h=\([0-9]*\).*/\1,\2 \3x\4/p')
				if [ -n "$geom" ] && as_user grim -g "$geom" "$shot" 2>/dev/null && [ -s "$shot" ]; then
					emit "SHOT-BEGIN ${desktop_id}-en"
					while IFS= read -r line; do emit "$line"; done < <(base64 -w 76 "$shot" 2>/dev/null)
					emit "SHOT-END ${desktop_id}-en"
					check "$desktop_id the English screenshot" 0 \
						"grim cropped $(wc -c <"$shot") bytes to the app's own window rect $geom, sent to the host for the pixel count; the window this shot shows: $main_note"
				else
					check "$desktop_id the English screenshot" 1 \
						"grim failed or wrote nothing for rect ${geom:-UNKNOWABLE-from-$rect}"
				fi
			fi
		else
			why="the exec line started nothing"
			if [ -n "$pid" ]; then
				why="pid $pid started but no window entered sway's tree in 25s"
			fi
			check "$desktop_id launches in the session in English" 1 "$why"
			check "$desktop_id the English screenshot" 1 "there was no window to crop to: $why"
		fi
		[ -n "$pid" ] && stop_pid "$pid"

		## Arabic: the CHILD's own language, from the Family policy -------------------
		# L2's parser, verbatim: strip the pty's \r FIRST, then drop the key. r4's
		# `s/^language */p` was an unterminated s command, so every app read NOTHING.
		lang_line=$(as_parent "clayos-family get $PERMISSIVE" 2>/dev/null | tr -d '\r' | sed -n 's/^language *//p')
		pid_ar=""
		rect_ar=""
		if [ "$lang_line" = "ar" ]; then
			# NOTE 11 item C: tuxpaint refuses a second start within 30 s of the
			# first -- r9's Arabic launch, seconds after the English one, printed
			# "TuxPaint will not run before 30 seconds have elapsed since it was
			# last started" (kept by the launcher in /tmp/l3-app-stderr.log) and
			# never opened. The English start is the lock's reference point, so
			# the harness waits out the remainder; --nolockfile would change the
			# product's launch, and this is the product's own lock.
			if [ "$bin" = tuxpaint ]; then
				remain=$((eng_start + 36 - SECONDS))
				if [ "$remain" -gt 0 ]; then
					say "tuxpaint's own 30-second lock: waiting ${remain}s before the Arabic start (the English start was $SECONDS seconds ago, lock counted from it)"
					sleep "$remain"
				fi
			fi
			# NOTE 14: the carrier is the GENERATED locale plus the child's
			# language - LC_MESSAGES=ar_JO.UTF-8 and LANGUAGE=ar, LC_ALL
			# cleared (the empty assignment). No generated locale in the
			# image, no app can reach Arabic through glibc's gettext.
			pid_ar="$(start_in_session "/tmp/l3.pid" "QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1" "LC_ALL=" "LC_MESSAGES=ar_JO.UTF-8" "LANGUAGE=ar" "$bin_path")"
			rect_ar=""
			main_note_ar=""
			if [ -n "$pid_ar" ]; then
				rect_ar=$(wait_for_window "$pid_ar" 25)
				if [ -n "$rect_ar" ]; then
					# The Arabic shot is evidence: splash screenshots (r10's
					# gcompris and tuxpaint) hid the app's UI and passed on
					# nothing. Wait for the main window by ITS OWN movement.
					main_note_ar=$(wait_main_window "$pid_ar")
					rect_ar=$(focus_window "$pid_ar")
				fi
			fi
		fi
		if [ "$lang_line" != "ar" ]; then
			check "$desktop_id launches in the language its child set (Arabic)" 1 \
				"the permissive child's Family policy says language=${lang_line:-NOTHING} — an Arabic launch without the child's own language would be a guess, so none was made"
			check "$desktop_id the Arabic proof that its toolkit can give" 1 \
				"the Arabic launch was not attempted: ${lang_line:-no language} on the child"
		elif [ -z "$pid_ar" ]; then
			check "$desktop_id launches in the language its child set (Arabic)" 1 \
				"the exec line started nothing under the note-14 carrier (LC_MESSAGES=ar_JO.UTF-8 LANGUAGE=ar, LC_ALL cleared)"
			check "$desktop_id the Arabic proof that its toolkit can give" 1 \
				"there was no process to measure: $(tail -c 120 /tmp/l3-swaymsg.out 2>/dev/null | tr '\n' ' ')"
		elif [ -z "$rect_ar" ]; then
			check "$desktop_id launches in the language its child set (Arabic)" 1 \
				"pid $pid_ar started but no window entered sway's tree in 25s; the process is $(kill -0 "$pid_ar" 2>/dev/null && echo alive || echo gone), and its output ends: $(tail -c 160 /tmp/l3-app-stderr.log 2>/dev/null | tr '\n' ' ')"
			check "$desktop_id the Arabic proof that its toolkit can give" 1 \
				"no window means no user-visible Arabic, whatever the process carried"
		else
			got_locale=yes
			if [ -f "/proc/$pid_ar/environ" ]; then
				env_carrier=$(tr '\0' '\n' <"/proc/$pid_ar/environ" 2>/dev/null | grep -E '^(LANGUAGE|LC_MESSAGES|LC_ALL)=' | sort | tr '\n' '|')
				case "$env_carrier" in
				"LANGUAGE=ar|LC_ALL=|LC_MESSAGES=ar_JO.UTF-8|"*) got_locale=yes ;;
				*) got_locale=no ;;
				esac
			else
				env_carrier="<no /proc/$pid_ar/environ>"
				got_locale=no
			fi
			case "$got_locale:$toolkit" in
			yes:*)
				check "$desktop_id launches in the language its child set (Arabic)" 0 \
					"pid $pid_ar in sway's tree at $rect_ar with the window the shot really shows: $main_note_ar — and the app's OWN /proc/$pid_ar/environ carries the note-14 carrier verbatim: $env_carrier (LANGUAGE=ar and LC_MESSAGES=ar_JO.UTF-8, LC_ALL cleared; a real install can give exactly this because the locale itself is shipped by clayos-base)"
				;;
			no:*)
				check "$desktop_id launches in the language its child set (Arabic)" 1 \
					"the app's /proc/$pid_ar/environ does NOT carry the note-14 carrier (expected LANGUAGE=ar, LC_ALL=, LC_MESSAGES=ar_JO.UTF-8) — measured: $env_carrier"
				;;
			esac
			locked=$(sway_lock_verdict "$(pgrep -u "$USER_NAME" -x swaylock 2>/dev/null)")
			if [ -n "$locked" ]; then
				check "$desktop_id the Arabic screenshot" 1 "$locked: the shot would be the lock screen"
			else
			shot=/tmp/l3-shot-ar.png
			rm -f "$shot"
			geom=$(printf '%s' "$rect_ar" | sed -n 's/.*x=\([-0-9]*\) y=\([-0-9]*\) w=\([0-9]*\) h=\([0-9]*\).*/\1,\2 \3x\4/p')
			if [ -n "$geom" ] && as_user grim -g "$geom" "$shot" 2>/dev/null && [ -s "$shot" ]; then
				emit "SHOT-BEGIN ${desktop_id}-ar"
				while IFS= read -r line; do emit "$line"; done < <(base64 -w 76 "$shot" 2>/dev/null)
				emit "SHOT-END ${desktop_id}-ar"
				check "$desktop_id the Arabic screenshot" 0 \
					"grim cropped $(wc -c <"$shot") bytes to the app's own window rect $geom"
			else
				check "$desktop_id the Arabic screenshot" 1 \
					"grim failed or wrote nothing for rect ${geom:-UNKNOWABLE-from-$rect_ar}"
			fi
			fi

			## the Arabic UI, by THIS app's own catalogue (note 11 item A) ------------
			case "$toolkit" in
			none|qml-bare)
				case "$toolkit" in
				none)
					why="${bin}'s toolkit has no accessibility tree at all (tkinter, SDL)"
					;;
				qml-bare)
					why="${bin}'s QML surfaces almost nothing to AT-SPI (measured in the r9 work dir: its tree held 3 nodes, \"gcompris-qt | GCompris\"), and its own catalogue is a Qt translation (${domain}), not a .mo — so a script can only compare pixels"
					;;
				esac
				# note 13 §2, measured from the image's own thonny package:
				# languages.BASE_LANGUAGE_CODE="en_US" is the default of
				# "general.language", _compute_thonny_user_dir puts the file at
				# XDG_CONFIG_HOME/Thonny/configuration.ini, and no env carrier
				# (LANGUAGE/QT_*) is read for the UI language. What Thonny
				# speaks after this launch is measured here, from its own file.
				if [ "$desktop_id" = "org.thonny.Thonny.desktop" ]; then
					# note 13 §2 plus note 17 item 3: the UI language lives ONLY in
					# [general] language of $XDG_CONFIG_HOME/Thonny/configuration.ini
					# and no environment carrier reaches it. The wrapper
					# clayos-learn-apps ships seeds Thonny's OWN Arabic code here at an
					# Arabic child's FIRST run, so this launch has a machine answer.
					thonny_cfg=/home/$USER_NAME/.config/Thonny/configuration.ini
					thonny_locale=$(python3 -c 'import thonny, os; print(os.path.join(os.path.dirname(thonny.__file__), "locale"))' 2>/dev/null)
					ar_code=$(find "$thonny_locale" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort | sed -n 's/^\(ar[^/]*\)$/\1/p' | head -1)
					thonny_lang=""
					if [ -f "$thonny_cfg" ]; then
						thonny_lang=$(sed -n 's/^language[ ]*=[ ]*//p' "$thonny_cfg" | head -1)
						why="[general] language=${thonny_lang:-<blank>} in $thonny_cfg (measured after this Arabic launch)"
					else
						why="$thonny_cfg does not exist after this Arabic launch"
					fi
					diag "thonny's own language measure" "$(printf '%s' "$why" | cut -c1-200)"
				fi
				if [ "$desktop_id" = "org.thonny.Thonny.desktop" ]; then
					# NOTE 17 item 3: the wrapper clayos-learn-apps ships seeds
					# Thonny's own code at an Arabic first run, so the proof is
					# MACHINE-checkable now. The expected code is derived from the
					# INSTALLED package's own locale dir at run time — the gate never
					# types a code by hand. Thonny reads general.language itself at
					# startup (workbench.py: set_language(get_option("general.language"))
					# -> gettext.translation("thonny", locale, [code])).
					if [ -n "$ar_code" ] && [ "$thonny_lang" = "$ar_code" ]; then
						check "$desktop_id the Arabic proof that its toolkit can give" 0 \
							"the seed fired and wrote Thonny's OWN Arabic code: $why; $ar_code is read from the installed package's own locale dir ($thonny_locale), the catalogue workbench.py's set_language loads for exactly that option — the Arabic screenshot above (shot ${desktop_id}-ar, artifacts/${desktop_id}-ar.png on the host) shows the UI this file produces"
					elif [ -z "$ar_code" ]; then
						check "$desktop_id the Arabic proof that its toolkit can give" 1 \
							"the gate cannot derive Thonny's own Arabic code from the installed package (locale dir ${thonny_locale:-UNKNOWN}: no entry starts with ar) — a code is not guessable, so the launch is not proven Arabic; $why"
					elif [ -f "$thonny_cfg" ]; then
						check "$desktop_id the Arabic proof that its toolkit can give" 1 \
							"the seed delivered the WRONG language: $why, expected Thonny's own code $ar_code (read from the installed package's own locale dir $thonny_locale) — the wrapper clayos-learn-apps ships did not seed this first run correctly; the Arabic screenshot above is evidence for the L3-REPORT, not a pass"
					else
						check "$desktop_id the Arabic proof that its toolkit can give" 1 \
							"the seed did not happen: $why — expected the wrapper clayos-learn-apps ships to write Thonny's own code $ar_code (from the installed package's locale dir $thonny_locale) for an Arabic child whose first run has no configuration yet"
					fi
				else
					# NOTE 17 item 2: GCompris and Tux Paint are a HUMAN category —
					# a check that can never pass is as wrong as one that cannot
					# fail. The Arabic screenshot is for a human to read.
					check_human "$desktop_id the Arabic proof that its toolkit can give" \
						"not machine-checkable: $why; the main window arrived as measured: $main_note_ar — the Arabic screenshot above (shot ${desktop_id}-ar, artifacts/${desktop_id}-ar.png on the host) is for a human, and the L3-REPORT lists this app's Arabic as human-checked"
				fi
				;;
			*)
				a11y_out=$(a11y_arabic "$pid_ar" "$domain")
				case "$a11y_out" in
				APP-ARABIC*)
					check "$desktop_id the Arabic proof that its toolkit can give" 0 \
						"$(printf '%s' "$a11y_out" | cut -c1-110) — the name is one of ${domain}'s own msgstrs, read back from the image the build made"
					;;
				PID-FOUND-EMPTY* | *PID-NOT-IN-TREE*)
					# NOTE 17 item 1: the AT-SPI tree gave nothing for this pid. Fall
					# back to the window TITLE that sway's OWN tree reports, and test it
					# against the SAME own-catalogue set -- this app's .mo files minus
					# every Arabic string any OTHER .mo ships -- so an own title is APP-ARABIC
					# (PASS), a shared/framework title is a FAIL, and an empty title is the
					# old PID-NOT-IN-TREE answer (a FAIL).
					title=$(window_title_of "$pid_ar")
					if [ -z "$title" ]; then
						check "$desktop_id the Arabic proof that its toolkit can give" 1 \
							"the a11y tree gave $(printf '%s' "$a11y_out" | cut -c1-140) for pid $pid_ar, and the window title from sway's tree is empty — the old answer holds: framework Arabic is r9's wrong-reason PASS, and an empty tree is a FAIL with its reason, never a pass; the own-catalogue loader itself is measured in DIAG 'glibc gettext in the guest' (arm 1 quotes the boot's own env; arm 2 is the declared carrier, LC_MESSAGES=ar_JO.UTF-8 with LANGUAGE=ar)"
					else
						title_out=$(title_arabic "$title" "$domain")
						case "$title_out" in
							APP-ARABIC*)
								check "$desktop_id the Arabic proof that its toolkit can give" 0 \
									"$(printf '%s' "$title_out" | cut -c1-140) — via the window title: [$title]"
								;;
							*)
								check "$desktop_id the Arabic proof that its toolkit can give" 1 \
									"the a11y tree gave $(printf '%s' "$a11y_out" | cut -c1-140) for pid $pid_ar, and the window title [$title] is not this app's own catalogue (title_arabic verdict: $(printf '%s' "$title_out" | cut -c1-80)) — the old answer holds: framework Arabic is r9's wrong-reason PASS, and an empty tree is a FAIL with its reason, never a pass"
								;;
							esac
					fi
					;;
				*)
					check "$desktop_id the Arabic proof that its toolkit can give" 1 \
						"the a11y tree gave $(printf '%s' "$a11y_out" | cut -c1-140) for pid $pid_ar — framework Arabic is r9's wrong-reason PASS, and an empty tree is a FAIL with its reason, never a pass; the own-catalogue loader itself is measured in DIAG 'glibc gettext in the guest' (arm 1 quotes the boot's own env; arm 2 is the declared carrier, LC_MESSAGES=ar_JO.UTF-8 with LANGUAGE=ar)"
					;;
				esac
				;;
			esac
		fi
		[ -n "$pid_ar" ] && stop_pid "$pid_ar"
	done
	say "PHASE1-APPS-MEASURED $apps_measured"

	# --- WHICH language carrier reaches a KDE app? (DIAG only, not a check) -------------
	# r7: KBruch under LANGUAGE=ar mirrored its menus (Qt's own Arabic) but every
	# word stayed English (KI18n loaded no kbruch.mo, although it is installed).
	#
	# NOTE 11 item B, the evidence, not the guess: the .mo's CONTENT is proven
	# on the host first (msgunfmt inside the build container on the r9 image):
	# "Learning"->"تعلم", "KBruch"->"الكسور", "Exercise"->"تدريب",
	# "KBruch modes:"->"أنماط الكسور:". So the fault is LOADING, and the
	# carriers get kbruch.mo's own read-back (guest python gettext).
	#
	# ROOT CAUSE, measured twice (the r9 host idea "glibc honours LANGUAGE
	# under LC_ALL=C.UTF-8" is DISPROVEN): glibc's guess_category_value()
	# returns the locale unchanged for "C" and "C.<encoding>" — "Ignore
	# LANGUAGE ... also if the locale is set to C.UTF-8 ... by-design
	# behaviour for glibc" (glibc 2.41, intl/dcigettext.c) — so dgettext
	# never opens kbruch.mo; an LD_PRELOAD shim in a chroot of the r11
	# image saw bindtextdomain(kbruch, /usr/share/locale) and
	# dgettext(kbruch, Learning) return the msgid with ZERO .mo opens;
	# and /usr/lib/locale in this image holds only C, C.utf8, POSIX. The
	# same dgettext TRANSLATES when a non-C locale is the process locale
	# (localedef ar_SA.UTF-8 in the chroot), so the lever is the locale,
	# not KI18n. The guest measures its OWN copy of this below.
	mo_readback=$(python3 - <<'MOEOF' 2>&1
import gettext, json
with open("/usr/share/locale/ar/LC_MESSAGES/kbruch.mo", "rb") as fh:
    cat = gettext.GNUTranslations(fh)._catalog or {}
print(json.dumps({k: cat.get(k) for k in ("Learning", "KBruch modes:", "Exercise")}, ensure_ascii=False))
MOEOF
	)
	diag "kbruch.mo's own read-back in the guest" "$(printf '%s' "$mo_readback" | cut -c1-160)"
	# r10 measured the omission: without this DIAG's launches started
	# NOTHING ("DIAG kbruch with [LANGUAGE=ar] :: no process", four times) --
	# the carriers measured an empty launcher, not a carrier. NOTE 14: the
	# productive carrier now includes the generated locale
	# (LC_MESSAGES=ar_JO.UTF-8); the plain LANGUAGE arm stays for the
	# record: under the image's C.UTF-8 default it measures glibc 2.41's
	# dcigettext.c ignoring LANGUAGE.
	kbruch_bin=$(app_binary org.kde.kbruch.desktop)
	if [ -n "$kbruch_bin" ]; then
		for carrier in "LC_ALL= LC_MESSAGES=ar_JO.UTF-8 LANGUAGE=ar" "LC_ALL= LANG=C.UTF-8 LC_MESSAGES=ar_JO.UTF-8 LANGUAGE=ar" "LANGUAGE=ar" "LC_ALL= LANG=C.UTF-8 LC_MESSAGES=ar LANGUAGE=ar"; do
		read -ra carr <<< "$carrier"
		cpid=$(start_in_session /tmp/l3.pid QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1 "${carr[@]}" "$kbruch_bin")
		cres="no process"
		if [ -n "$cpid" ] && [ -n "$(wait_for_window "$cpid" 25)" ]; then
			sleep 2
			cres=$(a11y_arabic "$cpid" "kbruch.mo")
		fi
		diag "kbruch with [$carrier]" "$(printf '%s' "$cres" | cut -c1-160)"
		[ -n "$cpid" ] && stop_pid "$cpid"
		done
	fi

	# THE mechanism, measured IN THE GUEST (no compile needed): the same
	# bindtextdomain+dgettext call KI18n's KCatalog makes, via libc ctypes,
	# after the setlocale(LC_ALL, "") Qt/GTK apps run at startup. Since
	# note 14 the image SHIPS the generated ar_JO.UTF-8 (clayos-base's
	# postinst), so this probe now measures the product's own claim from
	# inside: with the declared locale reachable by setlocale(LC_ALL, ""),
	# dgettext(kbruch, Learning) returns the Arabic msgstr — the DIAG is
	# the in-guest positive control of the whole item-B mechanism. (Before
	# note 14 the same probe measured ENGLISH against a C.UTF-8-only
	# /usr/lib/locale; that history is in 8a6ae4d.)
	gettext_measure=$(python3 - <<'GETEOF' 2>&1
import ctypes, os, json
libc = ctypes.CDLL("libc.so.6")
libc.bindtextdomain.argtypes = (ctypes.c_char_p, ctypes.c_char_p)
libc.bindtextdomain.restype = ctypes.c_char_p
libc.bind_textdomain_codeset.argtypes = (ctypes.c_char_p, ctypes.c_char_p)
libc.dgettext.restype = ctypes.c_char_p
libc.setlocale.restype = ctypes.c_char_p

def arm(env_changes):
    for k, v in env_changes.items():
        if v is None:
            os.environ.pop(k, None)
        else:
            os.environ[k] = v
    sl = libc.setlocale(6, b"")   # LC_ALL = 6: what Qt/GTK apps do at startup
    libc.bindtextdomain(b"kbruch", b"/usr/share/locale")
    libc.bind_textdomain_codeset(b"kbruch", b"UTF-8")
    r = libc.dgettext(b"kbruch", b"Learning")
    val = (r or b"").decode("utf-8", "replace")
    env = {k: os.environ.get(k, "<unset>") for k in ("LANGUAGE", "LANG", "LC_ALL", "LC_MESSAGES")}
    return {"env": env, "setlocale(LC_ALL,\"\") -> ": (sl or b"").decode("utf-8", "replace"),
            "dgettext -> ": val, "verdict": "TRANSLATED" if val != "Learning" else "ENGLISH"}

boot_arm = arm({})
carrier_arm = arm({"LC_ALL": None, "LC_MESSAGES": "ar_JO.UTF-8", "LANGUAGE": "ar"})
print(json.dumps({
    "arm 1: the boot's own env": boot_arm,
    "arm 2: the declared carrier (LC_MESSAGES=ar_JO.UTF-8, LANGUAGE=ar, LC_ALL unset)": carrier_arm,
    "/usr/lib/locale": sorted(os.listdir("/usr/lib/locale"))}, ensure_ascii=False))
GETEOF
	)
	diag "glibc gettext in the guest" "$(printf '%s' "$gettext_measure" | cut -c1-260)"

	# --- the Kiwix reader: installed, and NO content bundled ----------------------------
	# The brief: the reader is installed, the content is not (ZIM files are
	# gigabytes). r4 measured that the package's create-test-zim.sh was a STUB
	# that printed instructions and built nothing; a product file that pretends
	# was removed. What is measured now is what the brief asks, both halves.
	kiwix_bin=$(command -v kiwix-desktop 2>/dev/null)
	zim_count=$(find / -xdev -name '*.zim' -type f 2>/dev/null | wc -l)
	if [ -n "$kiwix_bin" ] && [ "$zim_count" -eq 0 ]; then
		check "the Kiwix reader is installed with no content bundled" 0 \
			"$kiwix_bin is installed and the root filesystem has 0 .zim files"
	else
		check "the Kiwix reader is installed with no content bundled" 1 \
			"kiwix-desktop at ${kiwix_bin:-NOWHERE}, and $zim_count .zim file(s) on the root filesystem"
	fi

	: >"$MARKER"

else
	# --- PHASE 2: the purge, on the second boot of the SAME disk -------------------------
	say "phase 2: purging clayos-learn-apps inside the guest"

	# The package's OWN files, from dpkg's own list, taken BEFORE the purge. r5
	# counted every file in catalog.d and found "1 of 9" left: the README.md that
	# clayos-learn (L1) owns there. A shared directory is not this package's.
	owned_list=/tmp/l3-owned-files.txt
	dpkg -L clayos-learn-apps 2>/dev/null | while IFS= read -r f; do
		[ -f "$f" ] && printf '%s\n' "$f"
	done >"$owned_list"
	before_files=$(grep -c . "$owned_list" || true)
	info_before=$(find /var/lib/dpkg/info -maxdepth 1 -name 'clayos-learn-apps.*' 2>/dev/null | wc -l)
	dpkg --purge --force-depends clayos-learn-apps >"$PURGE_LOG" 2>&1
	purge_rc=$?
	after_files=0
	while IFS= read -r f; do
		[ -e "$f" ] && after_files=$((after_files + 1))
	done <"$owned_list"
	info_after=$(find /var/lib/dpkg/info -maxdepth 1 -name 'clayos-learn-apps.*' 2>/dev/null | wc -l)
	# note 17 item 3: the desktop file this package displaced is THONNY's, and
	# its restore is part of "leaves nothing behind": after the purge,
	# dpkg-divert holds no clayos entry for it and thonny's own Exec line is
	# the file's content again.
	thonny_divert_left=$(dpkg-divert --list 2>/dev/null | grep -c 'org.thonny.Thonny.desktop' || true)
	thonny_exec=$(sed -n 's/^Exec=//p' /usr/share/applications/org.thonny.Thonny.desktop 2>/dev/null | head -1)

	# The marker is the MEASUREMENT note 12 asked for: a package that was
	# NEVER installed gives the same "0 of 0" numbers as one an earlier phase
	# purged, so the "already not installed" PASS may only speak of an
	# earlier purge when this file says one HAPPENED -- with its own boot id,
	# since a same-disk bootloader always boots "this machine".
	marker=/var/lib/clayos-l3-purged
	# before_files > 0 for a purge that HAPPENED on this boot. The third boot
	# (the plain-VGA boot, also phase 2 on the same disk) finds the package
	# already purged by the second: dpkg lists 0 owned files and r9's vga
	# check FAILED with "purge rc 0 — owned files left 0 of 0, dpkg info
	# files 0 of 0" — a FAIL for a state that is the SUCCESS of an earlier
	# phase, still measured on its own terms: the remnants stay zero.
	if [ "$purge_rc" -eq 0 ] && [ "$after_files" -eq 0 ] && [ "$info_after" -eq 0 ] \
		&& [ "$thonny_divert_left" -eq 0 ] && [ "$thonny_exec" = "/usr/bin/thonny %F" ]; then
		if [ "$before_files" -gt 0 ]; then
			printf '%s %s\n' "$before_files" "$(cat /proc/sys/kernel/random/boot_id)" >"$marker"
			check "purging clayos-learn-apps leaves nothing behind" 0 \
				"dpkg purge returned 0. the package owned $before_files file(s) (dpkg -L, before), $after_files left; the dpkg info dir had $info_before control file(s), now $info_after; thonny's desktop file is thonny's again (Exec=$thonny_exec, $thonny_divert_left diversions named thonny left)"
		else
			marker_boot=$(sed -n 's/^[0-9]* //p' "$marker" 2>/dev/null)
			this_boot=$(cat /proc/sys/kernel/random/boot_id)
			# a marker that names THIS boot, said plainly in the FAIL: with the
			# text inline in ${marker:+...} bash dropped the double-quote
			# context after the nested $() (measured: "unexpected EOF while
			# looking for matching ''' at the file's end), so it is built here.
			marker_note="no marker file at all"
			if [ -f "$marker" ]; then
				marker_note="its marker says: $(tr '\n' ' ' <"$marker")"
			fi
			if [ -n "$marker_boot" ] && [ "$marker_boot" != "$this_boot" ]; then
				check "purging clayos-learn-apps leaves nothing behind" 0 \
					"the package was ALREADY not installed on this boot, and the MARKER measures the earlier purge: $marker says $(tr '\n' ' ' <"$marker"), from boot ${marker_boot:0:8}, while this boot is ${this_boot:0:8} — dpkg owns $before_files file(s) of the package and keeps $info_after info file(s), nothing returned; thonny's desktop file is thonny's again (Exec=$thonny_exec, $thonny_divert_left diversions named thonny left)"
			else
				check "purging clayos-learn-apps leaves nothing behind" 1 \
					"nothing to purge (dpkg owns 0 files, 0 info files) and no record of an earlier purge: $marker_note — a broken build or a mutation that drops the package must FAIL here, not pass with the same numbers"
			fi
		fi
	else
		check "purging clayos-learn-apps leaves nothing behind" 1 \
			"purge rc $purge_rc — owned files left $after_files of $before_files, dpkg info files $info_after of $info_before; diversions naming thonny left: $thonny_divert_left, thonny's desktop Exec line now '${thonny_exec:-NONE}': $(tail -c 120 "$PURGE_LOG" | tr '\n' ' ')"
	fi

	# The hub must STILL open with the catalogue gone (L1's contract, extended).
	DUMP_BASE=/tmp/clayos-learn-hub-purge
	rm -f "$DUMP_BASE".*.json
	hub_purge_ok=no
	setpriv --reuid="$USER_UID" --regid="$USER_UID" --init-groups \
		env HOME="/home/$USER_NAME" USER="$USER_NAME" LOGNAME="$USER_NAME" \
		XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK="$swaysock" WAYLAND_DISPLAY="${wl_display##*/}" \
		CLAYOS_LEARN_TEST_DUMP="$DUMP_BASE" clayos-learn >/tmp/l3-hub-purge.log 2>&1 &
	hub_waited=0
	while [ "$hub_waited" -lt 40 ]; do
		[ -s "$DUMP_BASE.en.json" ] && { hub_purge_ok=yes; break; }
		sleep 1
		hub_waited=$((hub_waited + 1))
	done
	if [ "$hub_purge_ok" = yes ]; then
		# A dump without .catalogue is not a hub that opened: it must be the real
		# shape, and none of the 8 L3 ids may be in it.
		left_entries=$(jq -r '
			if (.catalogue.entries | type) != "array" then "NO-CATALOGUE"
			else [.catalogue.entries[].desktop_id
				| select(. == "org.kde.gcompris.desktop" or . == "tuxpaint.desktop"
					or . == "org.kde.ktouch.desktop" or . == "org.kde.kturtle.desktop"
					or . == "org.kde.kbruch.desktop" or . == "org.kde.kgeography.desktop"
					or . == "org.thonny.Thonny.desktop" or . == "org.kde.marble.desktop")]
				| length end' "$DUMP_BASE.en.json" 2>/dev/null)
		if [ "$left_entries" = 0 ]; then
			check "the hub still opens after the purge" 0 \
				"the hub's dump after the purge has its catalogue and none of the 8 L3 entries"
		else
			check "the hub still opens after the purge" 1 \
				"the hub opened, and its dump says ${left_entries:-nothing} for the L3 entries — not 0"
		fi
	else
		check "the hub still opens after the purge" 1 \
			"the hub did not open with the catalogue gone: $(tail -c 150 /tmp/l3-hub-purge.log 2>/dev/null | tr '\n' ' ')"
	fi

	# The purge must remove exactly ITS files: Debian's apps the Depends
	# pulled in stay on disk, and the hub does not die with them gone.
	if command -v gcompris-qt >/dev/null 2>&1; then
		check "the pulled-in debian apps survive the purge" 0 \
			"gcompris-qt is still $(command -v gcompris-qt) after the purge — purging the meta-package removed its own files only"
	else
		check "the pulled-in debian apps survive the purge" 1 \
			"gcompris-qt vanished with the purge — it removed more than its own files"
	fi
fi

say "selftest end"
emit "SELFTEST END"
