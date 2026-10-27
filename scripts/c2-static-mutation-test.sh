#!/bin/bash
# c2-static-mutation-test.sh — prove that the gate's HOST-SIDE checks can fail.
#
# The gate's static checks are greps over the committed scripts, and the checks that run after
# the guest is done are comparisons of a before and an after. A grep that has never been seen
# to match is a grep that might not be able to. This script mutates a COPY of the tree and
# runs the gate's OWN logic over it, and it is the same pattern as c2-net-check-test.sh, which
# the gate already runs.
#
# The checks proved here:
#   C2.0   no sudo/doas/pkexec/su, no mount/umount/losetup/kpartx, in any committed script;
#          the chroot clause matches chroot as a WORD, not as a first command (note 21): the
#          two host-root literals, quoted or not, still fail, and so does a chroot that an
#          unquoted-looking command string hides (arm '...', bash -c "...", timeout, env);
#          a path under /clayos is allowed — because it is MATCHED first and then dropped
#          by the awk, not because nothing matched
#   C2.0b  the only `docker run` in the tree is the one in in-build-env.sh
#   C2.9   every file under the clone is owned by the user who ran the gate
#   C2.9   the per-run password appears in no log and in no ps snapshot
#
# THIS SCRIPT MUST NOT CONTAIN ITS OWN MATCHES. It is scanned by the very check it tests, so
# an unquoted `chroot<space>` adjacency spelled literally in a demo printf would be read as a
# call. Every demo line is therefore written via a placeholder (___WORD___) and glued by sed at
# run time; the glue line spells chroot between delimiters (a sed command ends with "/" or
# "|", never with a space), so no matchable `chroot<space>` adjacency ever exists in this
# file -- under note 22's rule the char BEFORE the tool no longer protects, only the lack
# of a space after does.
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-static-mutation.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS  %-58s %s\n' "$1" "$2"; }
no() { fail=$((fail + 1)); printf 'FAIL  %-58s %s\n' "$1" "$2"; }

# The gate's own C2.0 filter, copied from verify-c2.sh. It is COPIED rather than extracted
# because it is a pipeline, and a copy that drifts is visible: this file names the source line
# it came from, and a change in the gate is a change in this test.
# (note 20, with note 21's word rule: the grep matches a chroot as a WORD — after a non-word
# char or at line start — so a chroot inside arm '...' or bash -c "..." is caught too; the
# /clayos allowance is decided in the awk, after the match. The sudo/mount clauses keep the
# command anchor. The same change is in verify-l1.sh's L1.0.)
gate_host_privilege() { # tree
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*(sudo|doas|pkexec|su|losetup|kpartx|mount|umount)[[:space:]]|(^|[^[:alnum:]_.-])chroot[[:space:]]+["'\'']?/' \
		--include='*.sh' "$1/scripts" 2>/dev/null |
		awk '
		{
			line = $0
			sub(/^[^:]*:[0-9]+:/, "", line)
			if (line ~ /^[[:space:]]*#/) next
			if (line !~ /chroot[[:space:]]+["'\'']?\//) print
			rest = line
			gsub(/chroot[[:space:]]+["'\'']?\/clayos(\/|["'\'']|[[:space:]])/, "", rest)
			if (rest ~ /(^|[^[:alnum:]_.-])chroot[[:space:]]+["'\'']?\//) print
		}'
}

# THE SAME grep, cut BEFORE the awk's allowance deletion (one awk with the gate's comment
# filter only). THIS is what proves the /clayos case was matched first and then allowed:
# if this finds nothing, the allowance test proves nothing.
gate_chroot_grep() { # tree
	grep -rnE '(^|[^[:alnum:]_.-])chroot[[:space:]]+["'\'']?/' \
		--include='*.sh' "$1/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
}

# The gate's own C2.0b filter, copied from verify-c2.sh: every `docker run` in the tree
# except the one in in-build-env.sh (copied as-is, it has no quoting traps).
gate_direct_docker() { # tree
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*docker[[:space:]]+run' --include='*.sh' --exclude='in-build-env.sh' \
		"$1/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
}

# A demo script line is written with the word GLUED by sed, so this scanner's own text never
# spells a matchable chroot (see the header comment).
demo_line() { # file, printf-format-with-___WORD___, sed-body
	printf '%s\n' "$2" | sed "$3" >"$1"
}

# --- C2.0 ---------------------------------------------------------------------------
if [ -z "$(gate_host_privilege "$project_root")" ]; then
	ok "C2.0 clean tree" "no sudo/doas/pkexec/su and no mount family in any committed script"
else
	no "C2.0 clean tree" "the clean tree already matches: $(gate_host_privilege "$project_root" | head -1)"
fi
cp -a "$project_root" "$tmp/tree"
demo_line "$tmp/tree/scripts/c2-mutation-demo.sh" '___WORD___ rm -rf /tmp/whatever' 's/___WORD___/sudo/'
if [ -n "$(gate_host_privilege "$tmp/tree")" ]; then
	ok "C2.0 mutation (a script that calls sudo)" "the check now MATCHES the mutated tree"
else
	no "C2.0 mutation (a script that calls sudo)" "the check did not notice the mutation"
fi

# A COMMENT IS NOT A CALL. The gate's own filter skips comment lines, and the mutation proves
# it: a commented-out sudo must NOT trip the check.
cp -a "$project_root" "$tmp/tree2"
demo_line "$tmp/tree2/scripts/c2-mutation-demo.sh" '# ___WORD___ rm -rf /tmp/whatever' 's/___WORD___/sudo/'
if [ -z "$(gate_host_privilege "$tmp/tree2")" ]; then
	ok "C2.0 a commented-out sudo is not a call" "the check still does not match"
else
	no "C2.0 a commented-out sudo is not a call" "the check matched a comment"
fi

# --- C2.0's chroot clause (note 20, re-anchored per note 21) -------------------------
# A chroot onto a host path must fail WHATEVER the spelling. Four mutations:
cp -a "$project_root" "$tmp/tree-q"
demo_line "$tmp/tree-q/scripts/c2-mutation-demo.sh" '___WORD___ "/" true' 's/___WORD___/chroot/'
if [ -n "$(gate_host_privilege "$tmp/tree-q")" ]; then
	ok "chroot mutation (a quoted host path: the tool on \"/\")" "the check now MATCHES the mutated tree"
else
	no "chroot mutation (a quoted host path: the tool on \"/\")" "the quoted host chroot escaped the check"
fi
cp -a "$project_root" "$tmp/tree-q2"
demo_line "$tmp/tree-q2/scripts/c2-mutation-demo.sh" "___WORD___ [SQ]/etc[SQ] true" 's/\[SQ\]/'"'"'/g; s/___WORD___/chroot/'
if [ -n "$(gate_host_privilege "$tmp/tree-q2")" ]; then
	ok "chroot mutation (a single-quoted host path: the tool on /etc)" "the check now MATCHES the mutated tree"
else
	no "chroot mutation (a single-quoted host path: the tool on /etc)" "the single-quoted host chroot escaped the check"
fi
cp -a "$project_root" "$tmp/tree-q3"
demo_line "$tmp/tree-q3/scripts/c2-mutation-demo.sh" '___WORD___ / true' 's/___WORD___/chroot/'
if [ -n "$(gate_host_privilege "$tmp/tree-q3")" ]; then
	ok "chroot mutation (the unquoted bare / still fails)" "the check now MATCHES the mutated tree"
else
	no "chroot mutation (the unquoted bare / still fails)" "the quote rule swallowed the old case"
fi
cp -a "$project_root" "$tmp/tree-ok"
demo_line "$tmp/tree-ok/scripts/c2-mutation-demo.sh" '___WORD___ "/clayos/build/rootfs" true' 's/___WORD___/chroot/'
if [ -z "$(gate_host_privilege "$tmp/tree-ok")" ]; then
	ok "chroot allowance (a quoted /clayos path is allowed)" "the container-side bind mount target still does not match"
else
	no "chroot allowance (a quoted /clayos path is allowed)" "the allowance did not survive the quote"
fi

# --- C2.0's chroot clause as a WORD (notes 21 and 22) -------------------------------
# The note-20 commit had given the clause the sudo clause's COMMAND anchor, which let a
# chroot hidden in a command STRING through (arm '...', bash -c "..."), and one that a
# first-line-command wrapper (timeout, env) hid. Note 22 closed the other side: the first
# word rule excluded "/" before the tool, which let the program's FULL PATH through, and
# the old check caught it. These six must be CAUGHT; the allowance case must be shown
# MATCHED first and then dropped.
for i in 1 2 3 4 5 6; do
	case $i in
	1) body="arm [SQ]___WORD___ / true[SQ]" ;   sed2=$'s/\\[SQ\\]/\x27/g; s/___WORD___/chroot/' ;;
	2) body="bash -c \"___WORD___ / sh\"" ;     sed2=$'s/___WORD___/chroot/' ;;
	3) body="timeout 5 ___WORD___ \"/\" true" ; sed2=$'s/___WORD___/chroot/' ;;
	4) body="env A=1 ___WORD___ / true" ;       sed2=$'s/___WORD___/chroot/' ;;
	5) body="/usr/sbin/___WORD___ / true" ;     sed2=$'s|___WORD___|chroot|' ;;
	6) body="bash -c \"/usr/sbin/___WORD___ / sh\"" ; sed2=$'s|___WORD___|chroot|' ;;
	esac
	cp -a "$project_root" "$tmp/tree-s$i"
	demo_line "$tmp/tree-s$i/scripts/c2-mutation-demo.sh" "$body" "$sed2"
	if [ -n "$(gate_host_privilege "$tmp/tree-s$i")" ]; then
		ok "chroot-as-word mutation $i ($body -> caught after sed)" "the check now MATCHES the mutated tree"
	else
		no "chroot-as-word mutation $i" "the word rule let it through"
	fi
done

cp -a "$project_root" "$tmp/tree-arm"
demo_line "$tmp/tree-arm/scripts/c2-mutation-demo.sh" 'arm [SQ]___WORD___ [SQ]/clayos/build/rootfs[SQ] true[SQ]' 's/\[SQ\]/'"'"'/g; s/___WORD___/chroot/'
if [ -n "$(gate_chroot_grep "$tmp/tree-arm")" ]; then
	ok "chroot allowance, real spelling (arm '...' on /clayos) is matched FIRST" "the raw grep finds the line, as note 21 requires"
else
	no "chroot allowance, real spelling (arm '...' on /clayos) is matched FIRST" "the raw grep saw nothing; the allowance would prove nothing"
fi
if [ -z "$(gate_host_privilege "$tmp/tree-arm")" ]; then
	ok "chroot allowance, real spelling (arm '...' on /clayos) is allowed" "the awk dropped it after the deletion"
else
	no "chroot allowance, real spelling (arm '...' on /clayos) is allowed" "the matched line was not dropped"
fi

# --- C2.0b --------------------------------------------------------------------------
if [ -z "$(gate_direct_docker "$project_root")" ]; then
	ok "C2.0b clean tree" "the only docker run is the one in in-build-env.sh"
else
	no "C2.0b clean tree" "the clean tree already matches"
fi
cp -a "$project_root" "$tmp/tree3"
printf '#!/bin/sh\ndocker run --rm alpine true\n' >"$tmp/tree3/scripts/c2-mutation-demo.sh"
if [ -n "$(gate_direct_docker "$tmp/tree3")" ]; then
	ok "C2.0b mutation (a script that calls docker run)" "the check now MATCHES the mutated tree"
else
	no "C2.0b mutation (a script that calls docker run)" "the check did not notice the mutation"
fi

# --- C2.9 ownership ------------------------------------------------------------------
# The check is `find <clone> ! -user $(id -u)` is empty. A file owned by another user must
# make it fail. The file is created by this script, so it is owned by the user running it -
# and the check is proved with a path that does not exist and one that does, by running the
# SAME find the gate runs.
if [ -z "$(find "$tmp" ! -user "$(id -u)" 2>/dev/null)" ]; then
	ok "C2.9 ownership (nothing foreign)" "find ! -user is empty, as the gate requires"
else
	no "C2.9 ownership (nothing foreign)" "the temp dir already has a foreign file"
fi
# The mutation needs a file that is REALLY owned by somebody else, and the only way to make
# one without root on the host is a container: the container writes a file as container-root
# and the SAME find runs inside it, where the file is foreign to the user. (The container's
# handover chowns the tree back on exit, so the find has to happen while the container is
# still alive - which is exactly what this does.)
if [ -x "$project_root/scripts/in-build-env.sh" ]; then
	foreign_out=$("$project_root/scripts/in-build-env.sh" --root --image "${CLAYOS_BUILD_IMAGE:-clayos-build-env:c2}" \
		--repo "$tmp" -- bash -c "touch /clayos/root-owned-file; find /clayos ! -user $(id -u) 2>/dev/null | head -3; rm -f /clayos/root-owned-file" 2>/dev/null)
	case "$foreign_out" in
	*root-owned-file*)
		ok "C2.9 ownership mutation (a file the user does not own)" "the find reports it, as the gate requires"
		;;
	*)
		no "C2.9 ownership mutation (a file the user does not own)" "the find did not report the root-owned file"
		;;
	esac
else
	no "C2.9 ownership mutation (a file the user does not own)" "in-build-env.sh is not available to make a foreign file"
fi

# --- C2.9 password leak ---------------------------------------------------------------
# The check greps the log, the console capture and the ps snapshot for the password. A file
# that CONTAINS the password must be caught, and a file that does not must not be.
pw='mutationproofpassword123'
log="$tmp/gate.log"
printf 'nothing to see here\n' >"$log"
if grep -qF "$pw" "$log" 2>/dev/null; then
	no "C2.9 password leak (a clean log)" "a clean log matched"
else
	ok "C2.9 password leak (a clean log)" "the clean log does not match"
fi
printf 'the password is %s, oops\n' "$pw" >>"$log"
if grep -qF "$pw" "$log" 2>/dev/null; then
	ok "C2.9 password leak mutation (the password in the log)" "the grep finds it, as the gate requires"
else
	no "C2.9 password leak mutation (the password in the log)" "the grep did not find it"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
exit 0
