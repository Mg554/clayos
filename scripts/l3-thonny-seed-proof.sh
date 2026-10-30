#!/bin/bash
# l3-thonny-seed-proof.sh — the note-17 item 3 wrapper's three branches, proven
# BEFORE any boot, in a staged rootfs chroot (the pre-boot proof bench).
#
# The wrapper is the ONE launch wrapper supervisor note 2 item B allows, and
# note 17 item 3 says what it must do and what it must never do:
#
#   arm A  an Arabic first run (LANGUAGE=ar, no configuration yet) seeds
#          $XDG_CONFIG_HOME/Thonny/configuration.ini, and the value the seed
#          wrote is what THONNY'S OWN configuration reader reads back
#          (ConfigurationManager.get_option("general.language") == "ar_AR",
#          the installed package's own Arabic code — thonny/languages.py maps
#          it to "[BETA] عربي" and the package ships that catalogue).
#
#   arm B  an English child (LANGUAGE=en_US) is untouched: the wrapper execs
#          thonny and leaves no configuration file behind.
#
#   arm C  an EXISTING configuration is never overwritten: the wrapper runs,
#          the configuration stays byte for byte what it was.
#
#   arm D  (L4 mission A4) a DANGLING configuration.ini symlink is not followed:
#          the link's target is not created.
#
#   arm E  (L4 A4) THONNY_USER_DIR is honoured exactly as Thonny honours it
#          (thonny/__init__.py _compute_thonny_user_dir: it comes FIRST): the
#          seed is where THONNY'S OWN reader looks, read back as ar_AR.
#
#   arm F  (L4 A4) an EMPTY XDG_CONFIG_HOME: Thonny's os.environ.get returns ""
#          and it reads ./Thonny/configuration.ini (relative); the wrapper must
#          seed the same file, read back by Thonny in the same directory.
#
#   arms G-J (L4 A4 rework) the rest of "exactly as Thonny computes it", from
#          its source (THONNY_USER_DIR: os.environ.get(.., "") then expanduser;
#          XDG_CONFIG_HOME: os.environ.get, NO expanduser): ~/ in
#          THONNY_USER_DIR, ~/ in XDG_CONFIG_HOME (relative, unexpanded), an
#          empty THONNY_USER_DIR, and ~name/ in THONNY_USER_DIR.
#
# Arms D-J run from a small script staged into the rootfs (their quoting is
# too deep for one arm line); it is written below and removed by clean().
#
# The wrapper's last act is `exec /usr/bin/thonny`; in a headless chroot that
# exec ends in Tk's "no display" error after the seed, which is why the arms
# measure what the wrapper left on disk, not its exit status.
#
# usage: l3-thonny-seed-proof.sh <main-repo-with-the-wrapper> <bench-with-build-rootfs>
#   the wrapper is read from TODAY's repo; the staged rootfs is the pre-boot
#   bench (e.g. clayos-l3-gate.8MzP9P/clone), which predates the wrapper, so the
#   script copies the current wrapper into the bench's package tree first.
set -uo pipefail
export LC_ALL=C

repo=${1:?usage: l3-thonny-seed-proof.sh <main-repo-with-the-wrapper> <bench-with-build-rootfs>}
bench=${2:?usage: l3-thonny-seed-proof.sh <main-repo-with-the-wrapper> <bench-with-build-rootfs>}
wrapper_src=packages/clayos-learn-apps/usr/libexec/clayos-learn-apps/thonny-first-run
[ -f "$repo/$wrapper_src" ] || { printf 'no wrapper in %s\n' "$repo"; exit 1; }
[ -d "$bench/build/rootfs/usr/bin" ] || { printf 'no staged rootfs under %s\n' "$bench"; exit 1; }
mkdir -p "$bench/packages/clayos-learn-apps/usr/libexec/clayos-learn-apps"
# The gate passes its own clone as both (verify-l3: repo = bench); cp refuses to copy a file
# onto itself, so the copy is made only when they are two trees.
if [ ! "$repo/$wrapper_src" -ef "$bench/$wrapper_src" ]; then
	cp "$repo/$wrapper_src" "$bench/$wrapper_src" || exit 1
fi

# The same build image the L3 build lines use, so the proof exercises the
# container the product actually builds in (in-build-env's default is the older
# clayos-build-env:c0, which is not necessarily the L3 one).
dockerfile_sha=$(sha256sum "$repo/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}

checks=0
fails=0
proof() { # name, rc
	checks=$((checks + 1))
	if [ "$2" -eq 0 ]; then
		printf '  OK    %s\n' "$1"
	else
		printf '  FAIL  %s\n' "$1"
		fails=$((fails + 1))
	fi
}

# The wrapper and the arms run INSIDE the guest's rootfs; the container mounts
# the repo at /clayos, so the copy is the only crossing between the two.
clean() { "$bench/scripts/in-build-env.sh" --root --image "$build_image" --repo "$bench" -- \
	bash -c 'chroot "/clayos/build/rootfs" /bin/sh -c "rm -rf /tmp/seed-ar /tmp/seed-en /tmp/seed-ex /tmp/seed-dl /tmp/seed-dl-target.ini /tmp/seed-e /tmp/seed-tud /tmp/seed-f /tmp/seed-fh /tmp/seed-g /tmp/seed-h /tmp/seed-hh /tmp/seed-i /tmp/seed-j /root/seed-j-tud /tmp/thonny-first-run-proof /tmp/a4-arms.sh /tmp/proof-*.log"' \
	>/dev/null 2>&1
}
clean

# stage the wrapper
"$bench/scripts/in-build-env.sh" --root --image "$build_image" --repo "$bench" -- \
	bash -c "cp /clayos/$wrapper_src /clayos/build/rootfs/tmp/thonny-first-run-proof && chmod 755 /clayos/build/rootfs/tmp/thonny-first-run-proof" >/dev/null || {
	printf 'staging the wrapper failed\n'
	exit 1
}

arm() { # cmd
	"$bench/scripts/in-build-env.sh" --root --image "$build_image" --repo "$bench" -- bash -c "$1"
}

# --- arm A: the Arabic first run seeds Thonny's own code, by Thonny's reader --
arm 'chroot "/clayos/build/rootfs" /usr/bin/timeout 90 /usr/bin/env DISPLAY=:99 HOME=/tmp/seed-ar LANG=C LANGUAGE=ar /tmp/thonny-first-run-proof >/dev/null 2>"/clayos/build/rootfs/tmp/proof-arm-a.log"; test -f /clayos/build/rootfs/tmp/seed-ar/.config/Thonny/configuration.ini'
proof "arm A: the Arabic first run leaves a configuration file" $?
arm 'test -s /clayos/build/rootfs/tmp/seed-ar/.config/Thonny/configuration.ini && chroot "/clayos/build/rootfs" /usr/bin/timeout 60 /usr/bin/env HOME=/tmp/seed-ar python3 -c "from thonny import CONFIGURATION_FILE; from thonny.config import ConfigurationManager; value = ConfigurationManager(CONFIGURATION_FILE).get_option(\"general.language\"); raise SystemExit((value != \"ar_AR\") and (print(\"read back: %r\" % value) or 1))"
'
proof "arm A: Thonny's own reader reads general.language == ar_AR" $?
arm 'chroot "/clayos/build/rootfs" /bin/grep -q "language = ar_AR" /tmp/seed-ar/.config/Thonny/configuration.ini'
proof "arm A: the file's own text names the value the seed wrote" $?

# --- arm B: an English child is untouched ------------------------------------
arm 'chroot "/clayos/build/rootfs" /usr/bin/timeout 90 /usr/bin/env DISPLAY=:99 HOME=/tmp/seed-en LANG=C LANGUAGE=en_US /tmp/thonny-first-run-proof >/dev/null 2>"/clayos/build/rootfs/tmp/proof-arm-b.log"; test ! -e /clayos/build/rootfs/tmp/seed-en/.config/Thonny/configuration.ini'
proof "arm B: an English first run leaves no configuration behind" $?

# --- arm C: an existing configuration is never overwritten -------------------
arm 'chroot "/clayos/build/rootfs" /bin/sh -c "mkdir -p /tmp/seed-ex/.config/Thonny && printf '"'"'[general]\nlanguage = de_DE\n'"'"' >/tmp/seed-ex/.config/Thonny/configuration.ini"'
# shellcheck disable=SC2016
# reason: runs inside the build container, so "$..." must NOT expand on the host - deliberate (supervisor note 23)
arm 'sha_before=$(chroot "/clayos/build/rootfs" sha256sum /tmp/seed-ex/.config/Thonny/configuration.ini | cut -d" " -f1); chroot "/clayos/build/rootfs" /usr/bin/timeout 90 /usr/bin/env DISPLAY=:99 HOME=/tmp/seed-ex LANG=C LANGUAGE=ar /tmp/thonny-first-run-proof >/dev/null 2>"/clayos/build/rootfs/tmp/proof-arm-c.log"; sha_after=$(chroot "/clayos/build/rootfs" sha256sum /tmp/seed-ex/.config/Thonny/configuration.ini | cut -d" " -f1); test "$sha_before" = "$sha_after"'
proof "arm C: an existing configuration is byte for byte what it was" $?

# --- arms D-F (L4 mission A4): staged as one script, run in the rootfs ------
cat >"$bench/.a4-arms.sh" <<'ARMS'
#!/bin/sh
# Runs INSIDE the staged rootfs (chroot). $1 = the arm. Thonny's own reader decides
# where the configuration is: the same environment and directory as the wrapper.
w=/tmp/thonny-first-run-proof
readback='from thonny import CONFIGURATION_FILE
from thonny.config import ConfigurationManager
v = ConfigurationManager(CONFIGURATION_FILE).get_option("general.language")
print("Thonny reads %s -> general.language = %r" % (CONFIGURATION_FILE, v))
raise SystemExit(v != "ar_AR")'
case "$1" in
D)
	mkdir -p /tmp/seed-dl/.config/Thonny
	ln -s /tmp/seed-dl-target.ini /tmp/seed-dl/.config/Thonny/configuration.ini
	env -u XDG_CONFIG_HOME -u THONNY_USER_DIR DISPLAY=:99 HOME=/tmp/seed-dl LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	test ! -e /tmp/seed-dl-target.ini
	;;
E)
	mkdir -p /tmp/seed-e
	env -u XDG_CONFIG_HOME DISPLAY=:99 HOME=/tmp/seed-e THONNY_USER_DIR=/tmp/seed-tud LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	env -u XDG_CONFIG_HOME HOME=/tmp/seed-e THONNY_USER_DIR=/tmp/seed-tud timeout 60 python3 -c "$readback"
	;;
F)
	mkdir -p /tmp/seed-f /tmp/seed-fh && cd /tmp/seed-f || exit 1
	env -u THONNY_USER_DIR XDG_CONFIG_HOME= DISPLAY=:99 HOME=/tmp/seed-fh LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	env -u THONNY_USER_DIR XDG_CONFIG_HOME= HOME=/tmp/seed-fh timeout 60 python3 -c "$readback"
	;;
G)
	# THONNY_USER_DIR with "~/": Thonny expanduser()s it, so the seed must too.
	mkdir -p /tmp/seed-g
	env -u XDG_CONFIG_HOME DISPLAY=:99 HOME=/tmp/seed-g THONNY_USER_DIR='~/tud' LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	env -u XDG_CONFIG_HOME HOME=/tmp/seed-g THONNY_USER_DIR='~/tud' timeout 60 python3 -c "$readback"
	;;
H)
	# XDG_CONFIG_HOME with "~/": Thonny does NOT expand it (os.environ.get, no
	# expanduser), so it reads the RELATIVE ./~/cfg/Thonny -- the seed must agree.
	mkdir -p /tmp/seed-h /tmp/seed-hh && cd /tmp/seed-h || exit 1
	env -u THONNY_USER_DIR XDG_CONFIG_HOME='~/cfg' DISPLAY=:99 HOME=/tmp/seed-hh LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	env -u THONNY_USER_DIR XDG_CONFIG_HOME='~/cfg' HOME=/tmp/seed-hh timeout 60 python3 -c "$readback"
	;;
I)
	# THONNY_USER_DIR set but EMPTY: Thonny's test is os.environ.get(..., "") -- unset.
	mkdir -p /tmp/seed-i
	env -u XDG_CONFIG_HOME DISPLAY=:99 HOME=/tmp/seed-i THONNY_USER_DIR= LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	env -u XDG_CONFIG_HOME HOME=/tmp/seed-i THONNY_USER_DIR= timeout 60 python3 -c "$readback"
	;;
J)
	# THONNY_USER_DIR with "~name/": expanduser() looks the user up, not $HOME.
	mkdir -p /tmp/seed-j
	env -u XDG_CONFIG_HOME DISPLAY=:99 HOME=/tmp/seed-j THONNY_USER_DIR='~root/seed-j-tud' LANG=C LANGUAGE=ar timeout 90 "$w" >/dev/null 2>&1
	env -u XDG_CONFIG_HOME HOME=/tmp/seed-j THONNY_USER_DIR='~root/seed-j-tud' timeout 60 python3 -c "$readback"
	;;
esac
ARMS
"$bench/scripts/in-build-env.sh" --root --image "$build_image" --repo "$bench" -- \
	bash -c "cp /clayos/.a4-arms.sh /clayos/build/rootfs/tmp/a4-arms.sh && chmod 755 /clayos/build/rootfs/tmp/a4-arms.sh" >/dev/null
rm -f "$bench/.a4-arms.sh"
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh D'
proof "arm D: a dangling configuration.ini symlink is not followed" $?
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh E'
proof "arm E: THONNY_USER_DIR -- the seed is where Thonny's own reader looks" $?
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh F'
proof "arm F: an empty XDG_CONFIG_HOME -- the seed is where Thonny's own reader looks" $?
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh G'
proof "arm G: THONNY_USER_DIR=~/tud -- expanded, as Thonny expands it" $?
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh H'
proof "arm H: XDG_CONFIG_HOME=~/cfg -- NOT expanded, as Thonny does not" $?
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh I'
proof "arm I: an empty THONNY_USER_DIR counts as unset, as in Thonny" $?
arm 'chroot "/clayos/build/rootfs" /tmp/a4-arms.sh J'
proof "arm J: THONNY_USER_DIR=~root/... -- that user's home, as expanduser" $?

clean
printf 'proof summary: %d check(s), %d failed\n' "$checks" "$fails"
[ "$fails" -eq 0 ]
