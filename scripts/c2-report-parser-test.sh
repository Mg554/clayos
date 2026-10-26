#!/usr/bin/env bash
# c2-report-parser-test.sh — the unit test for the report parser.
#
# WHAT IT IS. The gate reads the guest's report and decides, per named check, whether it
# passed or failed. The supervisor's note C2-16, item 1, says two things about that:
#
#   1. a FAIL must win over a PASS for the same name, even if the "every guest check is
#      named once" check is ever edited away; and
#   2. the decision needs a unit test that verify-c2.sh runs BEFORE booting anything.
#
# WHY IT IS NOT A COPY OF THE PARSER. A test that re-implements the rule proves the test.
# This one calls scripts/c2-parse-report.sh - the same file the gate calls - so the thing
# under test and the thing that is tested are the same code.
#
# The gate runs this before it builds an image, so a parser that cannot tell a failure
# from a pass is caught in seconds instead of after a forty-minute boot.
set -uo pipefail
export LC_ALL=C

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
project_root=$(cd -- "$here/.." && pwd)
# The parser under test. C2_PARSER points the test at a MUTATED copy of it, which is how
# the mutation proof works: a copy that prefers a PASS over a FAIL has to make this test
# fail, and the test has to notice.
parser=${C2_PARSER:-$project_root/scripts/c2-parse-report.sh}

pass=0
fail=0
ok() {
	pass=$((pass + 1))
	printf 'PASS  %s\n' "$1"
}
no() {
	fail=$((fail + 1))
	printf 'FAIL  %s\n' "$1"
}

if [ ! -x "$parser" ]; then
	printf 'FAIL  the parser exists and is executable: %s\n' "$parser"
	printf '\n0 passed, 1 failed\n'
	exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# --- a report with one PASS -------------------------------------------------------------
cat >"$tmp/one-pass.txt" <<'EOF'
CHECK PASS greeter account exists :: the greeter runs as clayos
CHECK PASS greetd active :: greetd.service is active
EOF

got=$("$parser" --result "$tmp/one-pass.txt" "greetd active")
if [ "$got" = "PASS" ]; then
	ok "a report with one PASS reads as PASS"
else
	no "a report with one PASS reads as PASS (got '$got')"
fi

got=$("$parser" --duplicates "$tmp/one-pass.txt")
if [ -z "$got" ]; then
	ok "a report with no repeated name has no duplicates"
else
	no "a report with no repeated name has no duplicates (got '$got')"
fi

got=$("$parser" --names "$tmp/one-pass.txt" | tr '\n' ',')
if [ "$got" = "greeter account exists,greetd active," ]; then
	ok "the names are listed in the order they were reported"
else
	no "the names are listed in the order they were reported (got '$got')"
fi

# --- a report with BOTH a PASS and a FAIL for the same name -----------------------------
# This is the case the supervisor named: the gate used to read it as a PASS, because it
# asked about the PASS first.
cat >"$tmp/pass-and-fail.txt" <<'EOF'
CHECK PASS sway config has no errors :: journalctl -t sway has no error line
CHECK FAIL sway config has no errors :: there is an error line
EOF

got=$("$parser" --result "$tmp/pass-and-fail.txt" "sway config has no errors")
if [ "$got" = "FAIL" ]; then
	ok "a FAIL wins over a PASS for the same name"
else
	no "a FAIL wins over a PASS for the same name (got '$got')"
fi

got=$("$parser" --duplicates "$tmp/pass-and-fail.txt")
if [ "$got" = "sway config has no errors" ]; then
	ok "the name reported twice is reported as a duplicate"
else
	no "the name reported twice is reported as a duplicate (got '$got')"
fi

got=$("$parser" --detail "$tmp/pass-and-fail.txt" "sway config has no errors")
if [ "$got" = "there is an error line" ]; then
	ok "the detail is the FAILING line's detail"
else
	no "the detail is the FAILING line's detail (got '$got')"
fi

# --- a name that was never reported -----------------------------------------------------
got=$("$parser" --result "$tmp/one-pass.txt" "wifi connects end to end")
if [ "$got" = "MISSING" ]; then
	ok "a name that was never reported is MISSING, not a pass"
else
	no "a name that was never reported is MISSING, not a pass (got '$got')"
fi

# --- the order of the two lines does not matter -----------------------------------------
cat >"$tmp/fail-then-pass.txt" <<'EOF'
CHECK FAIL waybar draws a bar :: no bar in the pixels
CHECK PASS waybar draws a bar :: the bar's colour is across the top
EOF
got=$("$parser" --result "$tmp/fail-then-pass.txt" "waybar draws a bar")
if [ "$got" = "FAIL" ]; then
	ok "a FAIL wins even when it is reported first"
else
	no "a FAIL wins even when it is reported first (got '$got')"
fi

# --- a HUMAN check is never counted as passed ----------------------------------------------
# NOTE 17 item 2: a HUMAN check is a question the guest itself cannot answer -
# the Arabic screenshot is for a human to read, not a pass and not a fail.
# Mutation: a parser that reads CHECK HUMAN as PASS (or drops the HUMAN branch
# in parse()) must fail this test.
cat >"$tmp/one-human.txt" <<'EOF'
CHECK PASS greetd active :: greetd.service is active
CHECK HUMAN org.kde.gcompris.desktop the Arabic proof that its toolkit can give :: not machine-checkable: gcompris-qt's QML surfaces almost nothing to AT-SPI; screenshot org.kde.gcompris.desktop-ar
EOF

got=$("$parser" --result "$tmp/one-human.txt" "org.kde.gcompris.desktop the Arabic proof that its toolkit can give")
if [ "$got" = "HUMAN" ]; then
	ok "a HUMAN check is read as HUMAN, never PASS"
else
	no "a HUMAN check is read as HUMAN, never PASS (got '$got')"
fi

got=$("$parser" --detail "$tmp/one-human.txt" "org.kde.gcompris.desktop the Arabic proof that its toolkit can give")
if printf '%s' "$got" | grep -q 'not machine-checkable'; then
	ok "the detail of a HUMAN check is its own line, not a PASS's"
else
	no "the detail of a HUMAN check is its own line (got '$got')"
fi

got=$("$parser" --result "$tmp/one-human.txt" "greetd active")
if [ "$got" = "PASS" ]; then
	ok "a PASS beside a HUMAN is still PASS"
else
	no "a PASS beside a HUMAN is still PASS (got '$got')"
fi

got=$("$parser" --duplicates "$tmp/one-human.txt")
if [ -z "$got" ]; then
	ok "a HUMAN check alone is not a duplicate"
else
	no "a HUMAN check alone is not a duplicate (got '$got')"
fi

got=$("$parser" --names "$tmp/one-human.txt" | tr '\n' ',')
if printf '%s' "$got" | grep -q 'org.kde.gcompris.desktop the Arabic proof that its toolkit can give,'; then
	ok "a HUMAN name is listed by --names"
else
	no "a HUMAN name is listed by --names (got '$got')"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
exit 0
