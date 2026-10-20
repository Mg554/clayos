#!/bin/bash
# clayos-c2-divert-check.sh — does the greetd displacement survive remove and purge?
#
# RUNS INSIDE THE BUILD CONTAINER, against a staged rootfs, not a booted machine. This is the
# packaging half of gate check C2.8; the guest half (the same three operations on a booted
# CLAYOS image) runs from the self-test.
#
# WHY IT EXISTS: supervisor note C2-5 measured the previous hand-written postrm and it was
# wrong in three ways that no amount of reading the code would have shown. The only thing that
# settles this is doing it and comparing bytes:
#
#   1. on `remove`, dpkg KEEPS conffiles, so an undivert that renames over an existing file
#      fails ("dpkg-divert: cannot remove ... File exists") and removal fails outright;
#   2. on `purge`, the remove step has already undiverted, so a postrm that compares against a
#      reference copy no longer shipped in the package cannot tell whose file it is looking at
#      and moves greetd's OWN config away — no login screen at all;
#   3. after an admin edit, whichever of those two behaviours fires first destroys the admin's
#      work or leaves a stray file.
#
# The reference is greetd's own .deb, not a copy inside our package: that is the only file
# that cannot be wrong in the same way our package is wrong.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

root=${1:?usage: clayos-c2-divert-check.sh <staged-rootfs> <clayos-desktop-config.deb>}
deb=${2:?usage: clayos-c2-divert-check.sh <staged-rootfs> <clayos-desktop-config.deb>}

pass=0
fail=0
check() { # name, rc, detail
	if [ "$2" -eq 0 ]; then
		pass=$((pass + 1))
		printf 'CHECK PASS %s :: %s\n' "$1" "$3"
	else
		fail=$((fail + 1))
		printf 'CHECK FAIL %s :: %s\n' "$1" "$3"
	fi
}

in_chroot() { chroot "$root" /usr/bin/env DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"; }
sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1 || echo MISSING; }
diversions() { in_chroot dpkg-divert --list 2>/dev/null | grep -c clayos || true; }

# What the directory looks like right now. Printed at every step, because the failure mode
# being hunted here is INVISIBLE from the outside: a package that did not displace on the
# second install looks exactly like one that did, until you compare bytes with the wrong
# assumption. This is what turned "purge after admin edit fails" from a mystery into
# "the reinstall never displaced anything, so the admin edited greetd's own file".
trace() { # label
	printf 'TRACE %s\n' "$1"
	printf '  %s\n' "$(find "$root/etc/greetd/" -maxdepth 1 -printf '%f(%s) %l ' 2>/dev/null)"
	printf '  divert: %s\n' "$(in_chroot dpkg-divert --list 2>/dev/null | grep clayos || echo none)"
}

# --- the reference: greetd's own file, extracted from greetd's .deb ------------------
mkdir -p "$root/tmp/clayos-pkgs"
cp "$deb" "$root/tmp/clayos-pkgs/"
in_chroot apt-get install -y --no-install-recommends ./tmp/clayos-pkgs/"$(basename "$deb")" >/dev/null 2>&1
# apt with DPKG_ROOT out of the picture: undo nothing, we want it INSTALLED.

greetd_deb=$(find "$root/var/cache/apt/archives" -maxdepth 1 -name 'greetd_*.deb' 2>/dev/null | sort | head -1)
if [ -z "$greetd_deb" ]; then
	# apt cleaned the cache (Docker images do); ask apt for the file again.
	in_chroot apt-get download -y greetd >/dev/null 2>&1
	greetd_deb=$(find "$root" -maxdepth 1 -name 'greetd_*.deb' 2>/dev/null | sort | head -1)
fi
if [ -z "$greetd_deb" ]; then
	check "greetd reference available" 1 "greetd_*.deb not found in the staged tree"
	exit 1
fi
ref=$(dpkg-deb --fsys-tarfile "$greetd_deb" | tar -xO ./etc/greetd/config.toml 2>/dev/null | sha256sum | cut -d' ' -f1)
if [ -z "$ref" ] || [ "$ref" = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" ]; then
	check "greetd reference available" 1 "greetd's config.toml is not in its .deb (empty tar entry?)"
	exit 1
fi
check "greetd reference available" 0 "greetd's own /etc/greetd/config.toml sha256=${ref:0:16}… read out of $(basename "$greetd_deb")"

trace "after install"
installed=$(sha "$root/etc/greetd/config.toml.clayos")
if [ "$installed" = MISSING ]; then
	check "package installs its own config" 1 "/etc/greetd/config.toml.clayos is not installed"
else
	check "package installs its own config" 0 "/etc/greetd/config.toml.clayos installed (${installed:0:16}…)"
fi

# 1. after install: /etc/greetd/config.toml is a SYMLINK to ours, greetd's original is diverted
if [ -L "$root/etc/greetd/config.toml" ] &&
	[ "$(readlink "$root/etc/greetd/config.toml")" = config.toml.clayos ]; then
	check "config displaced by symlink" 0 "/etc/greetd/config.toml -> $(readlink "$root/etc/greetd/config.toml")"
else
	check "config displaced by symlink" 1 "/etc/greetd/config.toml is $(readlink "$root/etc/greetd/config.toml" 2>/dev/null || echo "not a symlink")"
fi

diverted=$(in_chroot dpkg-divert --list 2>/dev/null | grep clayos || true)
if [ -n "$diverted" ]; then
	check "greetd original diverted" 0 "${diverted##*: }"
else
	check "greetd original diverted" 1 "no dpkg-divert entry names clayos-desktop-config"
fi

# --- 2. plain remove ---------------------------------------------------------------
in_chroot dpkg --remove clayos-desktop-config >"$root/../remove.log" 2>&1
rc_remove=$?
trace "after remove"
after=$(sha "$root/etc/greetd/config.toml")
n=$(diversions)
if [ "$rc_remove" -eq 0 ] && [ "$after" = "$ref" ]; then
	check "remove restores greetd byte for byte" 0 "dpkg --remove rc=0, /etc/greetd/config.toml sha256=$after (${n} clayos diversion(s) left)"
else
	check "remove restores greetd byte for byte" 1 "dpkg --remove rc=$rc_remove, sha256=$after expected $ref (${n} clayos diversion(s) left)"
fi
if [ "$n" -eq 0 ]; then
	check "remove leaves no clayos diversion" 0 "dpkg-divert --list has no clayos entry"
else
	check "remove leaves no clayos diversion" 1 "dpkg-divert --list still has $n clayos entry/entries"
fi

# --- 3. reinstall, admin edit, then purge ------------------------------------------
# The path handed to dpkg is the one INSIDE the chroot. This was "$root/tmp/clayson-pkgs/..."
# first, which is the path on the container's side of the chroot: dpkg reported
#     cannot access archive '/clayos-build/rt/tmp/clayos-pkgs/...': No such file or directory
# and the reinstall silently did nothing, so the "admin edit" landed on greetd's own restored
# file and the purge then failed to restore a file nobody had displaced. The trace above is
# what made that visible; without it this reads as config-package-dev being broken.
in_chroot dpkg --install "/tmp/clayos-pkgs/$(basename "$deb")" >"$root/../install.log" 2>&1
rc_install=$?
trace "after reinstall (dpkg --install rc=$rc_install: $(tail -1 "$root/../install.log" 2>/dev/null))"
if [ "$rc_install" -ne 0 ] || in_chroot dpkg-divert --list 2>/dev/null | grep -q clayos; then
	check "reinstall displaces again" 0 "rc=$rc_install, $(in_chroot dpkg-divert --list 2>/dev/null | grep clayos)"
else
	check "reinstall displaces again" 1 "dpkg --install rc=$rc_install and no diversion is registered, so nothing after this point can be measured: $(tail -1 "$root/../install.log" 2>/dev/null)"
	printf 'DIVERT CHECK RESULT pass=%s fail=%s\n' "$pass" "$fail"
	printf 'DIVERT CHECK DONE FAILURES\n'
	exit 0
fi
printf '# edited by the administrator\n' >>"$root/etc/greetd/config.toml"
trace "after admin edit"
edited=$(sha "$root/etc/greetd/config.toml")
if [ "$edited" != "$ref" ] && [ "$edited" != "$installed" ]; then
	check "admin edit reaches the live config" 0 "the edit landed in /etc/greetd/config.toml (${edited:0:16}…)"
else
	check "admin edit reaches the live config" 1 "the edit did not change the live file (${edited:0:16}…)"
fi

in_chroot dpkg --purge clayos-desktop-config >"$root/../purge.log" 2>&1
rc_purge=$?
trace "after purge"
after=$(sha "$root/etc/greetd/config.toml")
n=$(diversions)
if [ "$rc_purge" -eq 0 ] && [ "$after" = "$ref" ]; then
	check "purge after admin edit restores greetd" 0 "dpkg --purge rc=0, sha256=$after matches greetd's .deb (${n} clayos diversion(s) left)"
else
	check "purge after admin edit restores greetd" 1 "dpkg --purge rc=$rc_purge, sha256=$after expected $ref (${n} clayos diversion(s) left)"
fi
if [ "$n" -eq 0 ]; then
	check "purge leaves no clayos diversion" 0 "dpkg-divert --list has no clayos entry"
else
	check "purge leaves no clayos diversion" 1 "dpkg-divert --list still has $n clayos entry/entries"
fi

# A login screen is the point of the whole exercise: greetd must still find a config file.
if [ -s "$root/etc/greetd/config.toml" ]; then
	check "greetd still has a config after purge" 0 "/etc/greetd/config.toml is present and not empty ($(wc -c <"$root/etc/greetd/config.toml") bytes)"
else
	check "greetd still has a config after purge" 1 "/etc/greetd/config.toml is missing or empty — NO LOGIN SCREEN"
fi

# Our displaced file must not be left lying about on `purge`.
if [ -e "$root/etc/greetd/config.toml.clayos" ]; then
	check "purge removes our displaced file" 1 "/etc/greetd/config.toml.clayos still exists after purge"
else
	check "purge removes our displaced file" 0 "/etc/greetd/config.toml.clayos is gone"
fi

printf 'DIVERT CHECK RESULT pass=%s fail=%s\n' "$pass" "$fail"
[ "$fail" -eq 0 ] && printf 'DIVERT CHECK DONE OK\n' || printf 'DIVERT CHECK DONE FAILURES\n'
exit 0