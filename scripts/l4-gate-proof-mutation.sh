#!/bin/bash
# l4-gate-proof-mutation.sh -- prove that verify-l3's pre-boot proof checks can FAIL, by name
# (L4 mission A4 item 4: "with a named mutation proving the gate fails when the proof fails").
#
# The gate runs each proof through ONE function, gate_proof, in scripts/l3-gate-proofs.sh;
# verify-l3.sh sources that file. This instrument sources the SAME file, so what bites here is
# the gate's own runner -- not a copy of it.
#
# For each run a throw-away copy of this tree (packages, scripts, build-env) is the repo the
# proofs read; the bench is a staged pre-boot rootfs (e.g. clayos-l3-gate.XXXXXX/clone):
#
#   control                 nothing changed -> all three checks PASS (otherwise a bite below
#                           proves nothing: the check failed for some other reason)
#   seed-english            the wrapper seeds language = en_US
#                           -> "l3-thonny-seed-proof.sh passes in this run's staged rootfs" FAILS
#   tryexec-dropped         the package's Thonny desktop entry loses TryExec=
#                           -> "l3-no-recommends-proof.sh passes in this run's staged rootfs" FAILS
#   postinst-append-dropped clayos-base's postinst never appends the declaration
#                           -> "l4-a4-host-test.sh passes on the host" FAILS
#
# A mutation is PROVEN only when its named check FAILS and the others still PASS.
#
# usage: l4-gate-proof-mutation.sh <bench-with-build-rootfs> [mutation ...]
set -uo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
bench=${1:?usage: l4-gate-proof-mutation.sh <bench-with-build-rootfs> [mutation ...]}
shift
[ -d "$bench/build/rootfs/usr/bin" ] || { printf 'no staged rootfs under %s\n' "$bench"; exit 2; }
[ -f "$root/scripts/l3-gate-proofs.sh" ] || {
	printf 'FAIL  scripts/l3-gate-proofs.sh does not exist: the gate has no shared proof runner to mutate against\n'
	exit 1
}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/l4-gate-mutation.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT

SEED="l3-thonny-seed-proof.sh passes in this run's staged rootfs"
NOREC="l3-no-recommends-proof.sh passes in this run's staged rootfs"
HOST="l4-a4-host-test.sh passes on the host"

# The gate's own reporter, shaped like verify-l3's: it records the verdict per check name.
declare -A verdict
# shellcheck disable=SC2317
# reason: report is called by gate_proof, from the sourced l3-gate-proofs.sh
report() { # name, rc, detail
	verdict[$1]=$([ "$2" -eq 0 ] && echo PASS || echo FAIL)
	printf '    %s  %s  %s\n' "${verdict[$1]}" "$1" "$(printf '%s' "$3" | cut -c1-90)"
}
# shellcheck source=scripts/l3-gate-proofs.sh disable=SC1091
# reason: shellcheck runs on one file at a time in C0.4; the file is in this directory
. "$root/scripts/l3-gate-proofs.sh"

mutate() { # name, copy
	local w=$2/packages/clayos-learn-apps/usr/libexec/clayos-learn-apps/thonny-first-run
	local d=$2/packages/clayos-learn-apps/usr/share/applications/org.thonny.Thonny.desktop.clayos
	local p=$2/packages/clayos-base/debian/postinst
	case "$1" in
	control) ;;
	seed-english) sed -i 's/language = ar_AR/language = en_US/' "$w" && grep -q 'language = en_US' "$w" ;;
	tryexec-dropped) sed -i '/^TryExec=/d' "$d" && ! grep -q '^TryExec=' "$d" ;;
	postinst-append-dropped)
		# only the line that appends the declaration, so the postinst still parses
		# shellcheck disable=SC2016
		# reason: "$LINE" is the postinst's text being matched, not a variable of this script
		grep -q '^[[:space:]]*printf .*"\$LINE" >>' "$p" && sed -i '/^[[:space:]]*printf .*"\$LINE" >>/d' "$p" &&
			sh -n "$p" ;;
	*) printf 'unknown mutation %s\n' "$1"; return 2 ;;
	esac
}
expected() { # mutation -> the one check that must fail ("" for the control)
	case "$1" in
	seed-english) echo "$SEED" ;;
	tryexec-dropped) echo "$NOREC" ;;
	postinst-append-dropped) echo "$HOST" ;;
	*) echo "" ;;
	esac
}

rc=0
[ $# -gt 0 ] || set -- control seed-english tryexec-dropped postinst-append-dropped
for m in "$@"; do
	printf '\n=== %s ===\n' "$m"
	copy=$tmp/$m
	mkdir -p "$copy"
	cp -a "$root/packages" "$root/scripts" "$root/build-env" "$copy/" || exit 2
	if ! mutate "$m" "$copy"; then
		printf 'mutation %s: did not land; NOT PROVEN\n' "$m"
		rc=1
		continue
	fi
	verdict=()
	gate_proof "$SEED" "$copy/scripts/l3-thonny-seed-proof.sh" "$copy" "$bench"
	gate_proof "$NOREC" "$copy/scripts/l3-no-recommends-proof.sh" "$copy" "$bench"
	gate_proof "$HOST" "$copy/scripts/l4-a4-host-test.sh"
	want=$(expected "$m")
	bad=0
	for c in "$SEED" "$NOREC" "$HOST"; do
		got=${verdict[$c]:-NEVER-REPORTED}
		if [ "$c" = "$want" ]; then [ "$got" = FAIL ] || bad=1; else [ "$got" = PASS ] || bad=1; fi
	done
	if [ "$bad" -eq 0 ]; then
		printf 'mutation %s: PROVEN (%s)\n' "$m" "${want:-every check passes on the product}"
	else
		printf 'mutation %s: NOT PROVEN\n' "$m"
		rc=1
	fi
	rm -rf "$copy"
done
exit "$rc"
