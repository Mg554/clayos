#!/bin/bash
# l4-a4-host-test.sh -- mission A4's host-side proofs (no boot, no container).
#
#   P1..P6  clayos-base's postinst locale step, run on a COPY whose GENFILE is a temp file and
#           with a stub locale-gen first on PATH (the stub records that it ran). The cases are the
#           admin's /etc/locale.gen as the review found it: a commented declaration WITH a trailing
#           note ("# ar_JO.UTF-8 UTF-8 # note") must end up enabled -- the review's LOW item 3,
#           which stays commented today because the elif's grep matches and its sed does not.
#   W1      thonny-first-run must not follow a DANGLING configuration.ini symlink: `[ ! -e ]` is
#           true for one, so today the redirect creates the link's target (review LOW item 1).
#           The wrapper runs from a copy whose last line `exec /usr/bin/thonny "$@"` is replaced
#           by `exit 0` (Thonny is not on the host; the seeding happens before that line).
#   G1      verify-l3.sh runs the two pre-boot proofs (l3-thonny-seed-proof.sh and
#           l3-no-recommends-proof.sh) as named, counted checks (review LOW item 4: they ran
#           once by hand).
#
# Items 2 (THONNY_USER_DIR, an empty XDG_CONFIG_HOME) need Thonny's own reader, so they are
# arms D-F of l3-thonny-seed-proof.sh, in the staged rootfs.
# shellcheck disable=SC2015
# reason: every "cond && ok ... || no ..." below is deliberate: ok() always returns 0 (it only
# counts and prints), so `no` runs exactly when the condition is false.
set -uo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
postinst=$root/packages/clayos-base/debian/postinst
wrapper=$root/packages/clayos-learn-apps/usr/libexec/clayos-learn-apps/thonny-first-run
tmp=$(mktemp -d "${TMPDIR:-/tmp}/l4-a4-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS  %-66s %s\n' "$1" "$2"; }
no() { fail=$((fail + 1)); printf 'FAIL  %-66s %s\n' "$1" "$2"; }

# --- the postinst seam: a copy with GENFILE in the temp dir and a stub locale-gen -----------
mkdir -p "$tmp/bin"
printf '#!/bin/sh\necho ran >> "%s/locale-gen.ran"\n' "$tmp" >"$tmp/bin/locale-gen"
chmod 755 "$tmp/bin/locale-gen"
sed "s|^GENFILE=/etc/locale.gen\$|GENFILE=$tmp/locale.gen|" "$postinst" >"$tmp/postinst"
if ! grep -q "^GENFILE=$tmp/locale.gen\$" "$tmp/postinst"; then
	no "the postinst seam (GENFILE=/etc/locale.gen is one line)" "the postinst no longer has that line; the test must follow it"
fi
run_postinst() { # file content -> runs configure, leaves the result in $tmp/locale.gen
	printf '%s' "$1" >"$tmp/locale.gen"
	rm -f "$tmp/locale-gen.ran"
	PATH="$tmp/bin:$PATH" sh "$tmp/postinst" configure >"$tmp/postinst.out" 2>&1
}
enabled() { grep -cE '^[[:space:]]*ar_JO\.UTF-8[[:space:]]+UTF-8([[:space:]]*$|[[:space:]]+#)' "$tmp/locale.gen"; }

run_postinst "# ar_JO.UTF-8 UTF-8 # enabled for Arabic users when needed
"
if [ "$(enabled)" = 1 ]; then
	ok "P1 a commented declaration WITH a trailing note gets enabled" "$(grep ar_JO "$tmp/locale.gen" | head -1)"
else
	no "P1 a commented declaration WITH a trailing note gets enabled" "after configure: [$(tr '\n' '|' <"$tmp/locale.gen")] -- ar_JO is not generated"
fi

run_postinst "# ar_JO.UTF-8 UTF-8
"
[ "$(enabled)" = 1 ] && ok "P2 a plain commented declaration gets enabled" "$(grep ar_JO "$tmp/locale.gen")" ||
	no "P2 a plain commented declaration gets enabled" "[$(tr '\n' '|' <"$tmp/locale.gen")]"

run_postinst "en_US.UTF-8 UTF-8
"
[ "$(enabled)" = 1 ] && grep -qx 'en_US.UTF-8 UTF-8' "$tmp/locale.gen" &&
	ok "P3 an absent declaration is appended; the admin's line stays" "$(tr '\n' '|' <"$tmp/locale.gen")" ||
	no "P3 an absent declaration is appended; the admin's line stays" "[$(tr '\n' '|' <"$tmp/locale.gen")]"

run_postinst "ar_JO.UTF-8 UTF-8
# de_DE.UTF-8 UTF-8 # my note
"
before=$(cat "$tmp/locale.gen")
PATH="$tmp/bin:$PATH" sh "$tmp/postinst" configure >/dev/null 2>&1
[ "$(cat "$tmp/locale.gen")" = "$before" ] && [ "$(enabled)" = 1 ] &&
	ok "P4 an enabled declaration: the file is unchanged on a 2nd run" "idempotent" ||
	no "P4 an enabled declaration: the file is unchanged on a 2nd run" "[$(tr '\n' '|' <"$tmp/locale.gen")]"

run_postinst "# ar_JO.UTF-8 UTF-8 # note
# fr_FR.UTF-8 UTF-8 # another admin note
"
grep -qx '# fr_FR.UTF-8 UTF-8 # another admin note' "$tmp/locale.gen" &&
	ok "P5 another commented line with a note is left exactly as it was" "the admin's own line untouched" ||
	no "P5 another commented line with a note is left exactly as it was" "[$(tr '\n' '|' <"$tmp/locale.gen")]"

run_postinst "# ar_JO.UTF-8 UTF-8 # note
"
[ -s "$tmp/locale-gen.ran" ] && ok "P6 locale-gen runs after the declaration is enabled" "the stub recorded a run" ||
	no "P6 locale-gen runs after the declaration is enabled" "locale-gen did not run: $(tail -2 "$tmp/postinst.out" | tr '\n' ' ')"

# P7/P8 (supervisor follow-up): trixie's locale-gen reads `read -r locale charset`, so an ACTIVE
# "ar_JO.UTF-8 UTF-8 # note" gives the charset "UTF-8 # note" and localedef fails silently. Only a
# line of exactly two fields is enabled, and the product's declaration ends up there exactly once.
exact() { grep -cxE '[[:space:]]*ar_JO\.UTF-8[[:space:]]+UTF-8[[:space:]]*' "$tmp/locale.gen"; }
run_postinst "ar_JO.UTF-8 UTF-8 # an active line with a note
"
[ "$(exact)" = 1 ] && ok "P7 an ACTIVE declaration with a note becomes two fields" "$(grep ar_JO "$tmp/locale.gen")" ||
	no "P7 an ACTIVE declaration with a note becomes two fields" "[$(tr '\n' '|' <"$tmp/locale.gen")] -- locale-gen reads the charset 'UTF-8 # ...'"
run_postinst "# ar_JO.UTF-8 UTF-8
# ar_JO.UTF-8 UTF-8 # a second, older declaration
"
[ "$(exact)" = 1 ] && ok "P8 two declarations: exactly one enabled line" "$(tr '\n' '|' <"$tmp/locale.gen")" ||
	no "P8 two declarations: exactly one enabled line" "[$(tr '\n' '|' <"$tmp/locale.gen")]"

# P9 (A4 rework, the judge's A4-4b): an admin's /etc/locale.gen whose last line has NO final
# newline. A bare `printf ... >>` glues the declaration onto it: "en_US.UTF-8 UTF-8ar_JO.UTF-8
# UTF-8" -- the admin's line is destroyed and ar_JO is not enabled either.
run_postinst "en_US.UTF-8 UTF-8"
grep -qx 'en_US.UTF-8 UTF-8' "$tmp/locale.gen" && [ "$(exact)" = 1 ] &&
	ok "P9 no final newline: the admin's last line stays, ar_JO is its own line" "$(tr '\n' '|' <"$tmp/locale.gen")" ||
	no "P9 no final newline: the admin's last line stays, ar_JO is its own line" "[$(tr '\n' '|' <"$tmp/locale.gen")]"

# P10/P11 (the re-judge): trixie's locale-gen reads `while read -r locale charset`, which SKIPS a
# last line without its newline -- so an enabled declaration must end with one, whichever branch
# (rewrite in place, or already enabled) left it there.
ends_nl() { [ -z "$(tail -c 1 "$tmp/locale.gen")" ]; }
run_postinst "# ar_JO.UTF-8 UTF-8"
[ "$(exact)" = 1 ] && ends_nl &&
	ok "P10 a commented last line without a newline: enabled AND newline-ended" "$(od -An -c "$tmp/locale.gen" | tr -s ' ' | tail -1)" ||
	no "P10 a commented last line without a newline: enabled AND newline-ended" "$(od -An -c "$tmp/locale.gen" | tr -s ' ' | tr '\n' ' ')"
run_postinst "ar_JO.UTF-8 UTF-8"
[ "$(exact)" = 1 ] && ends_nl &&
	ok "P11 an enabled last line without a newline gets its newline" "$(od -An -c "$tmp/locale.gen" | tr -s ' ' | tail -1)" ||
	no "P11 an enabled last line without a newline gets its newline" "$(od -An -c "$tmp/locale.gen" | tr -s ' ' | tr '\n' ' ')"

# --- W1: the wrapper and a dangling symlink ---------------------------------------------------
sed 's|^exec /usr/bin/thonny "\$@"$|exit 0|' "$wrapper" >"$tmp/wrapper"
if ! grep -qx 'exit 0' "$tmp/wrapper"; then
	no "W1 the wrapper seam (its last line execs /usr/bin/thonny)" "the exec line changed; the test must follow it"
fi
mkdir -p "$tmp/home/.config/Thonny" "$tmp/elsewhere"
ln -s "$tmp/elsewhere/target.ini" "$tmp/home/.config/Thonny/configuration.ini"
env -u XDG_CONFIG_HOME -u THONNY_USER_DIR HOME="$tmp/home" LANGUAGE=ar sh "$tmp/wrapper" >/dev/null 2>&1
if [ ! -e "$tmp/elsewhere/target.ini" ]; then
	ok "W1 a dangling configuration.ini symlink is not followed" "the link's target was not created"
else
	no "W1 a dangling configuration.ini symlink is not followed" "the wrapper created the link's target: $(tr '\n' ' ' <"$tmp/elsewhere/target.ini")"
fi

# --- G1: the gate runs the two pre-boot proofs ---------------------------------------------
for proof in l3-thonny-seed-proof.sh l3-no-recommends-proof.sh; do
	if grep -v '^[[:space:]]*#' "$root/scripts/verify-l3.sh" | grep -q "scripts/$proof"; then
		ok "G1 verify-l3.sh runs $proof" "called by the gate"
	else
		no "G1 verify-l3.sh runs $proof" "no gate calls it (it ran once by hand)"
	fi
done

# --- G2 (the re-judge): the gate's proof block, run with its runner MISSING, still fails by name.
# verify-l3.sh has no `set -e`: a failed `.` left gate_proof undefined and the three checks simply
# vanished from the report (pass=0 fail=0). The block is cut out of the gate's own text and run
# with a stub report against a clone that has no scripts/l3-gate-proofs.sh.
block=$(sed -n '/^rule "the pre-boot proofs"$/,/^# --- L3.9 safety/p' "$root/scripts/verify-l3.sh")
mkdir -p "$tmp/gone/scripts"
# shellcheck disable=SC2317,SC2034
# reason: rule, report and clone are used by the gate's block, which runs through eval
g2=$(
	rule() { :; }
	report() { printf '%s %s\n' "$([ "$2" -eq 0 ] && echo PASS || echo FAIL)" "$1"; }
	clone=$tmp/gone
	eval "$block" 2>/dev/null
)
if [ "$(printf '%s\n' "$g2" | grep -c '^FAIL ')" -ge 3 ] && ! printf '%s\n' "$g2" | grep -q '^PASS '; then
	ok "G2 the gate's proof block with its runner missing: 3 checks FAIL by name" "$(printf '%s\n' "$g2" | grep -c '^FAIL ') FAIL lines"
else
	no "G2 the gate's proof block with its runner missing: 3 checks FAIL by name" "reported: [$(printf '%s' "$g2" | tr '\n' '|')]"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
