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
cp "$repo/$wrapper_src" "$bench/$wrapper_src" || exit 1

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
	bash -c 'chroot "/clayos/build/rootfs" /bin/sh -c "rm -rf /tmp/seed-ar /tmp/seed-en /tmp/seed-ex /tmp/thonny-first-run-proof /tmp/proof-*.log"' \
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

clean
printf 'proof summary: %d check(s), %d failed\n' "$checks" "$fails"
[ "$fails" -eq 0 ]
