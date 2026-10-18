#!/usr/bin/env bash
# c0-toolchain-smoke.sh — prove the CLAYOS build toolchain ACTUALLY WORKS.
#
# RUN THIS INSIDE THE BUILD CONTAINER, not on the host:
#   scripts/in-build-env.sh --      scripts/c0-toolchain-smoke.sh packaging
#   scripts/in-build-env.sh --root  scripts/c0-toolchain-smoke.sh rootfs
#
# Why not stop at `--version`: a binary that prints a version proves it exists, not that
# it works. A broken apt keyring, an unreadable keyring, a debhelper that cannot run its
# rules, a live-build that cannot write its config — none of those show up in
# `--version`. So each tool is made to produce its actual output:
#
#   packaging (run as the HOST USER, uid $(id -u))
#     - prints the version of every tool
#     - builds a throwaway .deb with dpkg-buildpackage + debhelper, and FAILS if no
#       .deb appears. The package is named clayos-c0-smoke, exists only inside the
#       scratch directory, and is never installed anywhere.
#     - runs lintian on that .deb and FAILS on any policy ERROR (E:). Warnings are
#       printed and counted, because a warning is a judgement call and an error is not.
#
#   rootfs (run as ROOT, because mmdebstrap's chroot mode needs it)
#     - bootstraps a minimal trixie rootfs with mmdebstrap and FAILS unless the result
#       really is trixie, read from /etc/os-release in the rootfs it just built.
#     - runs `lb config` and FAILS unless live-build wrote its configuration.
#     - chowns its scratch directory back to the host user, which verify-c0.sh then
#       checks. That check is the only proof that "files belong to the host user" is
#       true even when the container ran as root.
#
# Everything is written under $CLAYOS_SMOKE_DIR inside the bind-mounted repository, and
# that path is listed in .gitignore, so a run can never dirty the tree it is testing.
#
# EXIT STATUS: 0 all good, 1 a tool failed to do its job, 2 usage error.
set -euo pipefail
export LC_ALL=C

PROG=${0##*/}
scratch=${CLAYOS_SMOKE_DIR:-/clayos/.clayos-tmp/c0-smoke}

die() {
	printf '\n%s: FAIL: %s\n' "$PROG" "$*" >&2
	exit 1
}
usage() {
	printf 'Usage: %s {packaging|rootfs}\n' "$PROG" >&2
	exit 2
}
step() { printf '\n== %s ==\n' "$*"; }

# One version line per tool, and a hard failure if a tool prints nothing. A tool that
# prints nothing has not been measured, and an unmeasured tool is not a passing tool.
print_versions() {
	step "versions — what this run actually used"
	local name out
	printf 'debian         %s\n' "$(cat /etc/debian_version)"
	local arch
	arch=$(dpkg --print-architecture)
	printf 'architecture   %s\n' "$arch"
	# ADR 0001 fixes amd64. Assert it rather than assuming it: a base image resolved for
	# another architecture would otherwise be discovered in C5, on the user's machine.
	[ "$arch" = amd64 ] || die "expected architecture amd64, image is $arch"

	for name in lintian mmdebstrap lb shellcheck; do
		out=$(command -v "$name" 2>/dev/null) || die "$name is not installed in the image"
		out=$("$name" --version 2>&1 | head -1)
		[ -n "$out" ] || die "$name printed no version"
		printf '%-15s %s\n' "$name" "$out"
	done
	# aptly takes a bare `version` subcommand, not --version (measured: --version exits
	# with "flag provided but not defined: -version").
	command -v aptly >/dev/null 2>&1 || die "aptly is not installed in the image"
	out=$(aptly version 2>&1 | head -1)
	[ -n "$out" ] || die "aptly printed no version"
	printf '%-15s %s\n' aptly "$out"
	out=$(dpkg-buildpackage --version 2>&1 | head -1)
	[ -n "$out" ] || die "dpkg-buildpackage printed no version"
	printf '%-15s %s\n' dpkg-buildpackage "$out"
	out=$(gcc --version 2>&1 | head -1)
	[ -n "$out" ] || die "gcc printed no version"
	printf '%-15s %s\n' gcc "$out"
}

# --- packaging ------------------------------------------------------------------
smoke_packaging() {
	# Created here, not by the other subcommand: each subcommand must work on its own, on
	# a fresh tree. (Measured: rootfs failed on a clean checkout because only `packaging`
	# created the scratch directory.)
	mkdir -p "$scratch"
	print_versions

	step "dpkg-buildpackage — build a throwaway .deb"
	local pkgdir="$scratch/pkg/clayos-c0-smoke"
	rm -rf "$scratch/pkg"
	mkdir -p "$pkgdir/debian"

	# No debian/source/format on purpose. dpkg's default is used so this smoke tests the
	# PACKAGING chain, not a source-format convention. (Measured, trixie dpkg 1.22.22:
	# a debian/source/format containing the Policy spelling `Format: 3.0 (quilt)` is
	# REJECTED as invalid — the whole line is read as the format name. The bare value
	# `3.0 (quilt)` is accepted. Recorded for C1 rather than guessed at here.)
	# Every file below is written with `printf '%s\n'` and NOT with a `<<-` heredoc.
	# Measured, and it cost a build: `<<-` strips leading TABS, so a heredoc cannot
	# express debian/rules' recipe (which must start with a tab) or a Debian changelog's
	# indented change lines. Make then reads "dh $@" as a malformed rule and dies with
	# "missing separator".
	printf '%s\n' \
		'Source: clayos-c0-smoke' \
		'Section: misc' \
		'Priority: optional' \
		'Maintainer: CLAYOS build gate <gate@clayos.example>' \
		'Build-Depends: debhelper-compat (= 13)' \
		'Standards-Version: 4.7.0' \
		'Rules-Requires-Root: no' \
		'' \
		'Package: clayos-c0-smoke' \
		'Architecture: any' \
		'Description: throwaway package built only by the C0 toolchain gate' \
		' Built and linted by scripts/c0-toolchain-smoke.sh to prove the packaging' \
		' toolchain runs. Never installed, never shipped, never in the repository.' \
		>"$pkgdir/debian/control"

	# The changelog date is generated, not typed. A hand-written weekday is a lie that
	# lintian catches (measured: "2026-10-17 was a Saturday", from a changelog claiming
	# Friday), and a gate that ignores warnings would have let that through.
	printf '%s\n' \
		'clayos-c0-smoke (0.0.1) trixie; urgency=medium' \
		'' \
		'  * Throwaway package built by the C0 toolchain gate.' \
		'' \
		" -- CLAYOS build gate <gate@clayos.example>  $(LC_ALL=C date -R)" \
		>"$pkgdir/debian/changelog"

	# debian/copyright: lintian refuses a binary package without one (tag
	# no-copyright-file, an E). The gate is stricter than lintian's default here, so the
	# throwaway has to be real enough to satisfy a policy check.
	printf '%s\n' \
		'Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/' \
		'Upstream-Name: clayos-c0-smoke' \
		'Source: built from inside the CLAYOS repository' \
		'' \
		'Files: *' \
		'Copyright: 2026 CLAYOS contributors' \
		'License: MIT' \
		' Permission is hereby granted, free of charge, to any person obtaining a' \
		' copy of this throwaway test package and associated documentation files' \
		' (the "Package"), to deal in the Package without restriction. THE PACKAGE' \
		' IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND. It exists only to prove' \
		' that a build tool runs, and is never installed or distributed.' \
		>"$pkgdir/debian/copyright"

	printf '%s\n' '#!/usr/bin/make -f' '%:' $'\tdh $@' >"$pkgdir/debian/rules"
	chmod +x "$pkgdir/debian/rules"
	printf 'clayos c0 smoke package\n' >"$pkgdir/README"
	# The package must actually ship something, or lintian (rightly) reports
	# empty-binary-package. A package that installs nothing has proven nothing.
	printf 'clayos c0 smoke payload\n' >"$pkgdir/clayos-c0-smoke.txt"
	printf '%s\n' 'clayos-c0-smoke.txt usr/share/doc/clayos-c0-smoke/' \
		>"$pkgdir/debian/clayos-c0-smoke.install"

	# -b binary only: this gate builds a package, it does not test source packaging.
	# -us -uc: no signing; this .deb is never published.
	(cd "$pkgdir" && dpkg-buildpackage -us -uc -b) >"$scratch/dpkg-buildpackage.log" 2>&1 ||
		{ cat "$scratch/dpkg-buildpackage.log" >&2; die "dpkg-buildpackage failed (log: $scratch/dpkg-buildpackage.log)"; }
	# Glob into an array rather than `ls | head -1`: the array keeps a filename with a
	# space or a bracket in it intact, and -f on the unexpanded pattern fails cleanly when
	# dpkg-buildpackage produced nothing at all.
	local debs
	debs=("$scratch/pkg/"*.deb)
	[ -f "${debs[0]}" ] || { cat "$scratch/dpkg-buildpackage.log" >&2; die "dpkg-buildpackage produced no .deb"; }
	local deb=${debs[0]}
	printf 'built %s\n' "$deb"
	dpkg-deb --info "$deb" | sed -n '1,12p'

	step "lintian — must run and find no policy ERROR"
	# --tag-display-limit 0: show every instance of a tag instead of only the first few,
	# so a clean report means it was clean rather than truncated. No tag is suppressed and
	# no severity is relaxed.
	#
	# BOTH conditions must hold, and the EXIT CODE is checked as well as the tag count.
	# Measured in this very run: a bad lintian OPTION exits 25 while printing no "E:" line
	# at all, so a gate that only counted E: lines called that clean. lintian's exit status
	# is the number of policy errors, so any nonzero exit is a failure whatever the log
	# says.
	set +e
	lintian --tag-display-limit 0 "$deb" >"$scratch/lintian.log" 2>&1
	local lrc=$?
	set -e
	cat "$scratch/lintian.log"
	local errs warns
	errs=$(grep -c '^E:' "$scratch/lintian.log" || true)
	warns=$(grep -c '^W:' "$scratch/lintian.log" || true)
	printf '\nlintian: %s error(s), %s warning(s), exit %s\n' "$errs" "$warns" "$lrc"
	[ "$lrc" -eq 0 ] || die "lintian exited $lrc having printed $errs error tag(s) — a nonzero exit is a failure whatever the log says; log: $scratch/lintian.log"
	[ "$errs" -eq 0 ] || die "lintian reported $errs error(s); log: $scratch/lintian.log"
	printf 'lintian clean of errors.\n'
}

# --- rootfs ---------------------------------------------------------------------
smoke_rootfs() {
	mkdir -p "$scratch"
	print_versions

	step "mmdebstrap — bootstrap a minimal trixie rootfs"
	rm -rf "$scratch/rootfs"
	# --variant=minbase, NOT --variant=custom. Measured: with `custom` the include list is
	# the whole package set, mmdebstrap never unpacks the target's own dpkg, and then
	# dies at "chroot: failed to run command 'dpkg': No such file or directory". minbase is
	# essential + apt, which is the smallest variant that can install anything inside the
	# rootfs it just created — so it proves the whole chain, not just unpacking.
	#
	# debian-archive-keyring is added so the rootfs can verify signatures itself, which is
	# what makes it usable as an installer base later (C5).
	#
	# The keyring package is `debian-archive-keyring`, NOT `trixie-archive-keyring`.
	# Measured against the trixie pool: the only keyring packages published are
	# debian-archive-keyring 2021.1.1+deb11u1, 2023.3+deb12u2 and 2025.1. There is no
	# per-release trixie keyring package to ask for, and mmdebstrap fails with
	# "Unable to locate package" if you do.
	#
	# "W: cannot mount because CAP_SYS_ADMIN is not in the effective set" and the
	# unshare failure are EXPECTED in a default docker container and are not a defect:
	# mmdebstrap prints them, then says "automatically chosen mode: root" and bootstraps
	# anyway. The proof is the trixie /etc/os-release check at the end, not the absence of
	# warnings.
	mmdebstrap --variant=minbase \
		--include=debian-archive-keyring \
		trixie "$scratch/rootfs" http://deb.debian.org/debian \
		>"$scratch/mmdebstrap.log" 2>&1 ||
		{ tail -30 "$scratch/mmdebstrap.log" >&2; die "mmdebstrap failed (log: $scratch/mmdebstrap.log)"; }
	local osrel="$scratch/rootfs/etc/os-release"
	[ -f "$osrel" ] || die "mmdebstrap produced no /etc/os-release"
	grep -q '^VERSION_CODENAME=trixie$' "$osrel" ||
		{ cat "$osrel" >&2; die "the rootfs is not trixie"; }
	# shellcheck source=/dev/null
	. "$osrel"
	printf 'rootfs really is: %s\n' "$PRETTY_NAME"
	printf 'rootfs top level: %s\n' "$(find "$scratch/rootfs" -mindepth 1 -maxdepth 1 -printf '%f ')"

	step "lb — live-build writes a configuration"
	rm -rf "$scratch/lb"
	mkdir -p "$scratch/lb"
	# `lb config` only. An actual ISO build is C5's gate and takes far longer than a
	# foundation check should; what C0 proves is that live-build runs here at all.
	(cd "$scratch/lb" && lb config --architectures amd64) >"$scratch/lb-config.log" 2>&1 ||
		{ tail -30 "$scratch/lb-config.log" >&2; die "lb config failed (log: $scratch/lb-config.log)"; }
	# Assert on what live-build 20250505 measurably writes, NOT on auto/config: it
	# created auto/ EMPTY here and filled config/ (measured). Checking for
	# auto/config would have failed on a working live-build. Also: config/common is a
	# FILE (2108 bytes of shell settings), not a directory — `[ -d ]` on it fails while
	# live-build has done exactly the right thing. The config tree plus local/bin is
	# what every later `lb build` reads.
	[ -d "$scratch/lb/config" ] || die "lb config wrote no config/ tree"
	[ -s "$scratch/lb/config/common" ] || die "lb config wrote no usable config/common"
	[ -d "$scratch/lb/local/bin" ] || die "lb config wrote no local/bin"
	printf 'lb wrote: %s\n' "$(find "$scratch/lb" -mindepth 1 -maxdepth 1 -printf '%f ')"
	printf 'lb config/: %s entries, config/common is %s bytes\n' \
		"$(find "$scratch/lb/config" -mindepth 1 -maxdepth 1 | wc -l)" "$(wc -c <"$scratch/lb/config/common")"
	# And the log itself must show live-build ran to its first step, not exited silently.
	grep -q 'Creating config tree' "$scratch/lb-config.log" ||
		{ cat "$scratch/lb-config.log" >&2; die "lb config did not report creating a config tree"; }
	sed -n '1,5p' "$scratch/lb-config.log"

	step "handing the scratch directory back to the host user"
	# The container ran as root; without this the bind-mounted repository would collect
	# root-owned files and the maintainer's next `git status` or `rm` would fail. Uses the
	# ids in-build-env.sh passes in, because inside the container `id -u` is 0 and is
	# therefore useless for this.
	local uid=${CLAYOS_HOST_UID:-} gid=${CLAYOS_HOST_GID:-}
	if [ -z "$uid" ] || [ -z "$gid" ]; then
		die "CLAYOS_HOST_UID/CLAYOS_HOST_GID not passed in; cannot hand files back"
	fi
	chown -R "$uid:$gid" "$scratch"
	# The PARENT too. `mkdir -p $scratch` as root also creates $scratch's parent (the
	# .clayos-tmp directory inside the bind mount) as root, so chowning only $scratch left
	# .clayos-tmp root-owned — measured, and it would have failed the gate's ownership
	# assertion on the very next run.
	local parent=${scratch%/*}
	if [ -d "$parent" ] && [ "$parent" != "$scratch" ]; then
		chown "$uid:$gid" "$parent"
	fi
	printf 'scratch %s is now owned by %s:%s\n' "$scratch" "$uid" "$gid"
}

case ${1:-} in
packaging) smoke_packaging ;;
rootfs) smoke_rootfs ;;
*) usage ;;
esac