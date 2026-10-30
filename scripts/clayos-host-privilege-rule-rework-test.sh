#!/bin/bash
# clayos-host-privilege-rule-rework-test.sh -- mission A3's REWORK proof, after the judge's
# findings A3.4a-f on the first fix (the first proof, clayos-host-privilege-rule-test.sh, is
# frozen and stays green; this file adds what it did not ask for).
#
#   a  a package/account tool's arguments are names -- but only in ITS OWN command: the first
#      fix skipped the tool clause for the WHOLE line, so `dpkg -i p.deb; <tool> ...` passed
#      (the old anchored rule caught it: a regression).
#   b  a QUOTED command word is still the command: the shell runs "X" true, 'X' true,
#      $'X' true, X""Y-glued and backslash spellings exactly like the bare word.
#   c  a shell's -c may sit in a flag cluster: -euc, -xc, -ec (also behind env -u FOO).
#   d  trap's first argument is code the shell runs later.
#   e  an allowance is exact: it is keyed by the file's path under scripts/ (a same-named
#      file in a subdirectory gets nothing), and it deletes ONE spelling of its clause in that
#      file (chroot "$root" / chroot "$work" / the child's pkexec), not the clause file-wide.
#   f  --tree on a directory that does not exist, or has no scripts/, is a usage error
#      (exit 2), never "clean".
#   g  the mention policy, pinned: a QUOTED message is data; an UNQUOTED tool word in an
#      argument list is flagged (the rule cannot tell `echo X the image` from a call without
#      a full parser, so it errs towards the alarm; messages are quoted in this tree).
#
# THIS FILE IS SCANNED BY THE RULE IT TESTS: every tool word is glued at run time from a
# placeholder (@@T@@ tool, @@C@@ chroot), exactly like the frozen proof.
# shellcheck disable=SC2016,SC2015
# reason: the probe bodies are shell TEXT written into probe files, so "$..." must not expand
# here; and ok() always returns 0, so "cond && ok || no" runs `no` exactly when cond is false.
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
rule=${CLAYOS_HOST_PRIVILEGE_RULE:-$project_root/scripts/clayos-host-privilege-rule.sh}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-rule-rework.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS  %-70s %s\n' "$1" "$2"; }
no() { fail=$((fail + 1)); printf 'FAIL  %-70s %s\n' "$1" "$2"; }

n=0
# probe LABEL WANT FILE BODY [SED...] -- writes BODY (placeholders glued by the SEDs) to
# scripts/FILE of a fresh tree; WANT is "catch" (rc 1 and printed) or "clean" (rc 0, silent)
probe() {
	local label=$1 want=$2 file=$3 body=$4 dir out rc s
	shift 4
	n=$((n + 1))
	dir=$tmp/tree-$n
	mkdir -p "$(dirname "$dir/scripts/$file")"
	for s in "$@"; do body=$(printf '%s\n' "$body" | sed "$s"); done
	printf '%s\n' "$body" >"$dir/scripts/$file"
	for s in "$@"; do label=$(printf '%s' "$label" | sed "$s"); done
	out=$("$rule" --tree "$dir" 2>&1)
	rc=$?
	if [ "$want" = catch ] && [ "$rc" = 1 ] && [ -n "$out" ]; then
		ok "$label" "caught: $(printf '%s' "$out" | head -1 | sed 's/^[^:]*:[0-9]*://' | cut -c1-48)"
	elif [ "$want" = clean ] && [ "$rc" = 0 ] && [ -z "$out" ]; then
		ok "$label" "clean, as it must be"
	else
		no "$label" "want $want, got rc=$rc: $(printf '%s' "$out" | head -1 | sed 's/^[^:]*:[0-9]*://' | cut -c1-48)"
	fi
}
# the glue bodies (a sed body is never a bare tool word, so this file stays clean)
S_sudo="s/@@T@@/sudo/g"
S_mount="s/@@T@@/mount/g"
S_umount="s/@@T@@/umount/g"
S_pkexec="s/@@T@@/pkexec/g"
C="s/@@C@@/chroot/g"

# --- a: the data commands' skip is per command, not per line ------------------------------
probe 'a1 dpkg -i p.deb; @@T@@ /dev/sda1 /mnt' catch a.sh 'dpkg -i p.deb; @@T@@ /dev/sda1 /mnt' "$S_mount"
probe 'a2 apt-get purge -y foo; @@T@@ /mnt' catch a.sh 'apt-get purge -y foo; @@T@@ /mnt' "$S_umount"
probe 'a3 usermod -aG grp kid && @@T@@ -a' catch a.sh 'usermod -aG grp kid && @@T@@ -a' "$S_mount"
probe 'a4 apt-get install -y x | @@T@@ tee /etc/y' catch a.sh 'apt-get install -y x | @@T@@ tee /etc/y' "$S_sudo"
probe 'a5 if apt-get install -y x; then @@T@@ true; fi' catch a.sh 'if apt-get install -y x; then @@T@@ true; fi' "$S_sudo"
probe 'a6 (still clean) usermod -aG @@T@@ kid' clean a.sh 'usermod -aG @@T@@ kid' "$S_sudo"
probe 'a7 (still clean) apt-get install -y @@T@@ locales' clean a.sh 'apt-get install -y @@T@@ locales' "$S_sudo"

# --- b: a quoted command word is the command ----------------------------------------------
probe 'b1 "@@T@@" true' catch b.sh '"@@T@@" true' "$S_sudo"
probe "b2 '@@T@@' true" catch b.sh "'@@T@@' true" "$S_sudo"
probe "b3 \$'@@T@@' true" catch b.sh "\$'@@T@@' true" "$S_sudo"
probe 'b4 the word glued from two quoted halves (su""@@D@@)' catch b.sh 'su""@@D@@ true' "s/@@D@@/do/g"
probe 'b5 the word with a backslash inside it (s\@@U@@)' catch b.sh 's\@@U@@ true' "s/@@U@@/udo/g"
probe 'b6 env "@@T@@" -a' catch b.sh 'env "@@T@@" -a' "$S_mount"
probe 'b7 "/usr/bin/@@T@@" true' catch b.sh '"/usr/bin/@@T@@" true' "$S_pkexec"
probe 'b8 "@@C@@" / true' catch b.sh '"@@C@@" / true' "$C"

# --- c: -c inside a flag cluster ----------------------------------------------------------
probe "c1 bash -euc '@@T@@ /x'" catch c.sh "bash -euc '@@T@@ /x'" "$S_mount"
probe 'c2 sh -xc "@@T@@ /x"' catch c.sh 'sh -xc "@@T@@ /x"' "$S_umount"
probe "c3 env -u FOO bash -ec '@@T@@ true'" catch c.sh "env -u FOO bash -ec '@@T@@ true'" "$S_sudo"
probe "c4 bash -c 'set -e; @@T@@ /x'" catch c.sh "bash -c 'set -e; @@T@@ /x'" "$S_mount"

# --- d: trap runs its first argument --------------------------------------------------------
probe 'd1 trap "@@T@@ /mnt" EXIT' catch d.sh 'trap "@@T@@ /mnt" EXIT' "$S_umount"
probe "d2 trap '@@T@@ true' INT" catch d.sh "trap '@@T@@ true' INT" "$S_sudo"
probe "d4 trap -- '@@T@@ /mnt' EXIT (the re-judge)" catch d.sh "trap -- '@@T@@ /mnt' EXIT" "$S_umount"
probe "d5 eval -- '@@T@@ true' (the re-judge)" catch d.sh "eval -- '@@T@@ true'" "$S_sudo"
probe "d6 builtin eval -- '@@T@@ true'" catch d.sh "builtin eval -- '@@T@@ true'" "$S_sudo"
probe "d7 bash -c -- '@@T@@ /x'" catch d.sh "bash -c -- '@@T@@ /x'" "$S_mount"
probe 'd8 (still clean) echo -- "@@T@@ is required"' clean d.sh 'echo -- "@@T@@ is required"' "$S_sudo"
probe 'd3 (still clean) trap with no tool' clean d.sh "trap 'rm -rf \"\$tmp\"' EXIT"

# --- e: allowances are path-exact and spelling-exact -----------------------------------------
probe 'e1 the divert check may chroot "$root" (its allowed spelling)' clean \
	clayos-c2-divert-check.sh 'in_chroot() { @@C@@ "$root" /usr/bin/env "$@"; }' "$C"
probe 'e2 the divert check may NOT @@C@@ /' catch clayos-c2-divert-check.sh '@@C@@ / /bin/true' "$C"
probe 'e3 the divert check: allowed + unallowed on one line' catch \
	clayos-c2-divert-check.sh '@@C@@ "$root" true; @@C@@ "$other" true' "$C"
probe 'e4 a same-named file in a SUBDIRECTORY inherits nothing' catch \
	sub/clayos-c2-divert-check.sh 'in_chroot() { @@C@@ "$root" /usr/bin/env "$@"; }' "$C"
probe 'e5 c2-make-rootfs.sh may chroot "$work", not "$host"' catch \
	c2-make-rootfs.sh '@@C@@ "$host" /bin/sh' "$C"
probe 'e6 the L2 selftest may NOT run @@T@@ itself' catch \
	clayos-l2-selftest.sh '@@T@@ /usr/bin/true' "$S_pkexec"
probe 'e7 the L2 selftest: the child running @@T@@ (allowed)' clean \
	clayos-l2-selftest.sh 'out=$(as_child "$STRICT" @@T@@ /usr/libexec/clayos-family/helper --family list 2>&1)' "$S_pkexec"
probe 'e8 an allowed file still loses nothing else (@@T@@ in the divert check)' catch \
	clayos-c2-divert-check.sh '@@T@@ true' "$S_sudo"

# --- f: a missing tree is a usage error -------------------------------------------------------
"$rule" --tree "$tmp/does-not-exist" >/dev/null 2>&1
rc=$?
[ "$rc" = 2 ] && ok "f1 --tree on a missing directory exits 2" "rc=$rc" || no "f1 --tree on a missing directory exits 2" "rc=$rc"
mkdir -p "$tmp/no-scripts"
"$rule" --tree "$tmp/no-scripts" >/dev/null 2>&1
rc=$?
[ "$rc" = 2 ] && ok "f2 --tree on a directory without scripts/ exits 2" "rc=$rc" || no "f2 --tree on a directory without scripts/ exits 2" "rc=$rc"

# --- g: the mention policy, pinned ------------------------------------------------------------
probe 'g1 an UNQUOTED mention is flagged (echo @@T@@ the image first)' catch g.sh 'echo @@T@@ the image first' "$S_mount"
probe 'g2 a QUOTED mention is data (echo "@@T@@ is required here")' clean g.sh 'echo "@@T@@ is required here"' "$S_sudo"
probe "g3 a QUOTED grep pattern is data (grep -q ' @@T@@ ' f)" clean g.sh "grep -q ' @@T@@ ' /proc/self/mounts" "$S_mount"

# --- the real tree stays clean, and the frozen proof stays green ------------------------------
if out=$("$rule" --tree "$project_root" 2>&1); then
	ok "the real tree is clean under the reworked rule" "0 violations"
else
	no "the real tree is clean under the reworked rule" "$(printf '%s' "$out" | head -1 | sed "s|^$project_root/||" | cut -c1-60)"
fi
if out=$("$here/clayos-host-privilege-rule-test.sh" 2>&1); then
	ok "the frozen first proof stays green" "$(printf '%s\n' "$out" | tail -1)"
else
	no "the frozen first proof stays green" "$(printf '%s\n' "$out" | grep FAIL | head -1 | cut -c1-60)"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
