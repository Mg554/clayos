#!/bin/bash
# c1-closure-test.sh — unit-test the residue closure on synthetic graphs.
#
# WHY THIS EXISTS, measured, supervisor note 12: a self-justifying group of packages
# CANNOT be left behind by apt in a way the closure does not justify. Three attempts, all
# measured:
#
#   1. A Depends cycle named clayos-mutation-a / -b, pinned by a third package. Measured: the
#      check script resolves the purge chain from the packages' own Depends with
#      `grep '^clayos-'`, so every clayos-* package in the graph is purged explicitly along
#      with the profile. Nothing survived; the residue came back at 8, identical to a clean
#      run. And without that, apt's autoremove is a mark-and-sweep, so a cycle with no root
#      is REMOVED — the very fact that made "apt cannot remove a circular dependency group"
#      a false story earlier in C1.
#   2. The same group named `mutation-*` so it stays out of the purge chain, kept alive by a
#      `Suggests` from a `Priority: important` keeper. Measured: the group DID survive, and it
#      was reported by the MANUAL check — because a package named on the `apt-get install`
#      command line is marked manual by apt. That proves the manual check a second time.
#   3. The Suggests cannot be what keeps an auto package alive anyway:
#      APT::AutoRemove::SuggestsImportant is false by default (read from `apt-config dump`),
#      so a Suggests edge does not hold a package in apt's mark phase either.
#
# So the two agree: anything apt leaves behind is justified by the same edges the closure
# follows. That is a property worth asserting rather than arguing, and it is only testable on
# a graph you control — hence this script.
#
# The awk under test is EXTRACTED from c1-install-check.sh between its markers, so this tests
# the shipped code and not a copy of it that can drift.
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
src="$here/c1-install-check.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-closure-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

awk '/^# CLOSURE-AWK-START$/{f=1;next} /^# CLOSURE-AWK-END$/{f=0} f' "$src" >"$tmp/block" || exit 1
if ! grep -q 'FILENAME==ARGV\[1\]' "$tmp/block"; then
	printf 'FAIL could not extract the closure awk between its markers in %s\n' "$src"
	exit 1
fi
# What sits between the markers is a SHELL command (`awk -F'\t' '…' files > out`), not an awk
# program, so `awk -f` on it is a syntax error. Keep only what is between the quotes.
awk '/^awk -F/{f=1; next} f && / >\/tmp\/closure\.txt$/{f=0; next} f{print}' "$tmp/block" >"$tmp/closure.awk"
if ! grep -q 'END {' "$tmp/closure.awk"; then
	printf 'FAIL the extracted closure awk is not a program (see below)\n'
	sed -n '1,5p' "$tmp/closure.awk"
	exit 1
fi

pass=0
fail=0
run_case() { # name, expect-grep, expect-absent-grep
	local name=$1 want=$2 unwanted=$3
	local out
	out=$(awk -f "$tmp/closure.awk" "$tmp/residue.txt" "$tmp/seeds.txt" "$tmp/edges.txt" |
		LC_ALL=C sort)
	if printf '%s\n' "$out" | grep -qE "$want" && ! printf '%s\n' "$out" | grep -qE "$unwanted"; then
		printf 'PASS  %-46s %s\n' "$name" "$(printf '%s' "$out" | tr '\n' ' ')"
		pass=$((pass + 1))
	else
		printf 'FAIL  %-46s %s\n' "$name" "$(printf '%s' "$out" | tr '\n' ' ')"
		fail=$((fail + 1))
	fi
}

# 1. THE CASE THE DECISION IS ABOUT. A cycle, and no seed. Neither member may justify the
#    other, because justification only ever flows outward from a seed.
printf '%s\n' mutation-a mutation-b >"$tmp/residue.txt"
: >"$tmp/seeds.txt"
printf '%s\t%s\t%s\n' mutation-a mutation-b Depends mutation-b mutation-a Depends >"$tmp/edges.txt"
run_case 'cycle with no seed: both unexplained' '^UNEXPLAINED mutation-a$' '^REACHED '

# 2. The same cycle with ONE member made apt-protected. A seed is a starting point, not a
#    thing that needs vouching: one seed reaches both, through the cycle if necessary.
printf 'mutation-a\tapt_protected(priority=important)\n' >"$tmp/seeds.txt"
run_case 'cycle with one seed: seed + reached, none unexplained' '^REACHED mutation-b <- mutation-a' '^UNEXPLAINED '

# 3. A self-justifying group is still not enough: a third package that wants them all, and
#    is itself not a seed, reaches nobody.
printf '%s\n' mutation-a mutation-b mutation-pin >"$tmp/residue.txt"
: >"$tmp/seeds.txt"
printf '%s\t%s\t%s\n' mutation-a mutation-b Depends mutation-b mutation-a Depends \
	mutation-pin mutation-a Recommends mutation-pin mutation-b Recommends >"$tmp/edges.txt"
run_case 'three packages vouching for each other: none reached' '^UNEXPLAINED mutation-a$' '^REACHED '

# 4. The shape a real machine produces: a protected package and what Depends on it.
printf '%s\n' firmware-linux-nonfree firmware-amd-graphics >"$tmp/residue.txt"
printf 'firmware-linux-nonfree\tapt_protected(NeverAutoRemove)\n' >"$tmp/seeds.txt"
printf 'firmware-linux-nonfree\tfirmware-amd-graphics\tDepends\n' >"$tmp/edges.txt"
run_case 'dependency of a protected package: reached' '^REACHED firmware-amd-graphics <- ' '^UNEXPLAINED '

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1