#!/usr/bin/env bash
# c2-parse-report.sh — ONE parser for the guest's report, and no second copy of it.
#
# WHY IT IS A SCRIPT AND NOT A LINE IN THE GATE. The gate used to ask, in this order:
#
#     if   grep -qF "CHECK PASS $c ::" ... ; then PASS
#     elif grep -qF "CHECK FAIL $c ::" ... ; then FAIL
#
# so a report that carried BOTH a PASS and a FAIL for one name was read as a PASS. The
# supervisor's rule (note C2-16, item 1) is that a FAIL must win, even if the uniqueness
# check is ever edited away. And the rule cannot be kept in two places: a copy of the
# parser in a test and a parser in the gate drift apart, and the drift is invisible -
# the test would still be green over a gate that reads failures as passes.
#
# So the gate calls THIS, and the unit test (scripts/c2-report-parser-test.sh) calls THIS.
#
# THE REPORT'S FORMAT. One check per line:
#
#     CHECK PASS <name> :: <detail>
#     CHECK FAIL <name> :: <detail>
#
# and the name never contains " :: ".
#
# usage:
#   c2-parse-report.sh --names      <report>            one NAME per line, in order
#   c2-parse-report.sh --duplicates <report>            the names reported more than once
#   c2-parse-report.sh --result     <report> <name>     PASS | FAIL | HUMAN | MISSING
#   c2-parse-report.sh --detail     <report> <name>     the detail of the deciding line
set -uo pipefail
export LC_ALL=C

die() {
	printf 'c2-parse-report.sh: %s\n' "$*" >&2
	exit 2
}

mode=${1:-}
[ -n "$mode" ] || die "no mode given"
shift
report=${1:-}
[ -n "$report" ] || die "no report file given"
[ -f "$report" ] || die "no such report: $report"

# The parser itself: for every CHECK line, the name and the verdict. A FAIL for a name
# counts even if a PASS for the same name is there too - that is the rule.
parse() {
	awk -F' :: ' '
		/^CHECK (PASS|FAIL|HUMAN) / {
			head = $1
			verdict = (head ~ /^CHECK FAIL /) ? "FAIL" : (head ~ /^CHECK HUMAN /) ? "HUMAN" : "PASS"
			# "CHECK " + verdict + " ": PASS/FAIL start the name at 12, HUMAN at 13.
			name = substr(head, length(verdict) + 8)
			detail = ""
			for (i = 2; i <= NF; i++) {
				detail = (detail == "") ? $i : detail " :: " $i
			}
			printf "%s\t%s\t%s\n", name, verdict, detail
		}
	' "$report"
}

case "$mode" in
--names)
	parse | cut -f1 | awk '!seen[$0]++'
	;;
--duplicates)
	parse | cut -f1 | sort | uniq -d
	;;
--result)
	name=${2:-}
	[ -n "$name" ] || die "--result needs a name"
	# A FAIL WINS. Then a HUMAN (never counted as passed). Then a PASS. Then MISSING.
	if parse | awk -F'\t' -v n="$name" '$1 == n && $2 == "FAIL" { found = 1 } END { exit !found }'; then
		printf 'FAIL\n'
	elif parse | awk -F'\t' -v n="$name" '$1 == n && $2 == "HUMAN" { found = 1 } END { exit !found }'; then
		printf 'HUMAN\n'
	elif parse | awk -F'\t' -v n="$name" '$1 == n && $2 == "PASS" { found = 1 } END { exit !found }'; then
		printf 'PASS\n'
	else
		printf 'MISSING\n'
	fi
	;;
--detail)
	name=${2:-}
	[ -n "$name" ] || die "--detail needs a name"
	parse | awk -F'\t' -v n="$name" '
		$1 == n {
			if ($2 == "FAIL") { if (fdetail == "") fdetail = $3 }
			else if ($2 == "HUMAN") { if (hdetail == "") hdetail = $3 }
			else if ($2 == "PASS") { if (pdetail == "") pdetail = $3 }
		}
		END { print (fdetail != "") ? fdetail : (hdetail != "") ? hdetail : pdetail }
	'
	;;
*)
	die "unknown mode: $mode"
	;;
esac
exit 0
