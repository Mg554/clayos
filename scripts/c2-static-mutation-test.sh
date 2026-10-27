#!/bin/bash
# c2-static-mutation-test.sh — prove that the gate's HOST-SIDE checks can fail.
#
# The gate's static checks are greps over the committed scripts, and the checks that run after
# the guest is done are comparisons of a before and an after. A grep that has never been seen
# to match is a grep that might not be able to. This script mutates a COPY of the tree and
# runs the gate's OWN logic over it, and it is the same pattern as c2-net-check-test.sh, which
# the gate already runs.
#
# The four checks proved here:
#   C2.0   no sudo/doas/pkexec/su, no mount/umount/losetup/kpartx, in any committed script;
#          and the chroot clause (note 20): a host chroot fails WHATEVER the spelling
#          (quoted or not), a path under /clayos is allowed, and a commented-out
#          sudo is still not a call
#   C2.0b  the only `docker run` in the tree is the one in in-build-env.sh
#   C2.9   every file under the clone is owned by the user who ran the gate
#   C2.9   the per-run password appears in no log and in no ps snapshot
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
# (note 20: the chroot clause is spelling-proof -- the grep matches EVERY absolute chroot
# target after an optional quote, and the /clayos allowance is decided in the awk; the same
# change is in verify-l1.sh's L1.0. The mutation cases below prove both sides bite.)
gate_host_privilege() { # tree
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*(sudo|doas|pkexec|su|losetup|kpartx|mount|umount)[[:space:]]|(^|[;|&()]|[$][(])[[:space:]]*chroot[[:space:]]+["'\'']?/' \
		--include='*.sh' "$1/scripts" 2>/dev/null |
		awk '
		{
			line = $0
			sub(/^[^:]*:[0-9]+:/, "", line)
			if (line ~ /^[[:space:]]*#/) next
			# A match the chroot clause did not produce (sudo/doas/pkexec/su, the
			# mount/losetup/kpartx family) prints as before. The chroot allowance
			# only ever DELETES; a line without a chroot clause survives it.
			if (line !~ /chroot[[:space:]]+["'\'']?\//) print
			rest = line
			gsub(/chroot[[:space:]]+["'\'']?\/clayos(\/|["'\'']|[[:space:]])/, "", rest)
			if (rest ~ /(^|[;|&()]|[$][(])[[:space:]]*chroot[[:space:]]+["'\'']?\//) print
		}'
}
gate_direct_docker() { # tree
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*docker[[:space:]]+run' --include='*.sh' --exclude='in-build-env.sh' \
		"$1/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print }'
}

# --- C2.0 ---------------------------------------------------------------------------
if [ -z "$(gate_host_privilege "$project_root")" ]; then
	ok "C2.0 clean tree" "no sudo/doas/pkexec/su and no mount family in any committed script"
else
	no "C2.0 clean tree" "the clean tree already matches: $(gate_host_privilege "$project_root" | head -1)"
fi
cp -a "$project_root" "$tmp/tree"
printf '#!/bin/sh\nsudo rm -rf /tmp/whatever\n' >"$tmp/tree/scripts/c2-mutation-demo.sh"
if [ -n "$(gate_host_privilege "$tmp/tree")" ]; then
	ok "C2.0 mutation (a script that calls sudo)" "the check now MATCHES the mutated tree"
else
	no "C2.0 mutation (a script that calls sudo)" "the check did not notice the mutation"
fi

# A COMMENT IS NOT A CALL. The gate's own filter skips comment lines, and the mutation proves
# it: a commented-out sudo must NOT trip the check.
cp -a "$project_root" "$tmp/tree2"
printf '#!/bin/sh\n# sudo rm -rf /tmp/whatever\n' >"$tmp/tree2/scripts/c2-mutation-demo.sh"
if [ -z "$(gate_host_privilege "$tmp/tree2")" ]; then
	ok "C2.0 a commented-out sudo is not a call" "the check still does not match"
else
	no "C2.0 a commented-out sudo is not a call" "the check matched a comment"
fi

# THE QUOTING HOLE (supervisor note 20). ae33906 spelled a container-side chroot
# `chroot "/clayos/build/rootfs"`, the old regex had no quotes in it, and a check that
# passes because of how a path is SPELLed is not a check. Four mutations, one commit:
# a DOUBLE-quoted host path, a SINGLE-quoted host path, and the unquoted bare /
# (today's `chroot /` case) must ALL still fail, and a quoted /clayos path must NOT.
cp -a "$project_root" "$tmp/tree-q"
printf '#!/bin/sh\nchroot "/" true\n' >"$tmp/tree-q/scripts/c2-mutation-demo.sh"
if [ -n "$(gate_host_privilege "$tmp/tree-q")" ]; then
	ok "chroot mutation (a quoted host path: chroot \"/\")" "the check now MATCHES the mutated tree"
else
	no "chroot mutation (a quoted host path: chroot \"/\")" "the quoted host chroot escaped the check"
fi
cp -a "$project_root" "$tmp/tree-q2"
printf '#!/bin/sh\nchroot '"'"'/etc'"'"' true\n' >"$tmp/tree-q2/scripts/c2-mutation-demo.sh"
if [ -n "$(gate_host_privilege "$tmp/tree-q2")" ]; then
	ok "chroot mutation (a single-quoted host path: chroot '/etc')" "the check now MATCHES the mutated tree"
else
	no "chroot mutation (a single-quoted host path: chroot '/etc')" "the single-quoted host chroot escaped the check"
fi
cp -a "$project_root" "$tmp/tree-q3"
printf '#!/bin/sh\nchroot / true\n' >"$tmp/tree-q3/scripts/c2-mutation-demo.sh"
if [ -n "$(gate_host_privilege "$tmp/tree-q3")" ]; then
	ok "chroot mutation (the unquoted bare / still fails)" "the check now MATCHES the mutated tree"
else
	no "chroot mutation (the unquoted bare / still fails)" "the quote rule swallowed the old case"
fi
cp -a "$project_root" "$tmp/tree-ok"
printf '#!/bin/sh\nchroot "/clayos/build/rootfs" true\n' >"$tmp/tree-ok/scripts/c2-mutation-demo.sh"
if [ -z "$(gate_host_privilege "$tmp/tree-ok")" ]; then
	ok "chroot allowance (a quoted /clayos path is allowed)" "the container-side bind mount target still does not match"
else
	no "chroot allowance (a quoted /clayos path is allowed)" "the allowance did not survive the quote"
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