#!/bin/bash
# clayos-host-privilege-rule-test.sh — mission A3's failing proof for the SHARED
# no-host-privilege rule that C2.0 (verify-c2.sh:174) and L1.0 (verify-l1.sh:148)
# must call instead of their two drifting inline copies.
#
# WHY A RULE SCRIPT AND NOT A THIRD COPY: the verified reviews (Freebuff MED,
# Cline 2b) reproduced seven spellings the command-anchored clause misses (the
# tool behind /usr/bin/, env, x=1, exec, if, !, command) and three chroot targets
# it misses ("$ROOT", ${root}, ../etc). Both gates have the SAME defect in
# DIFFERENT files, so the fix must be ONE script both gates call, or the two
# copies drift again.
#
# THE CONTRACT this test buys (the coder implements it; tester files are frozen
# and the coder may not edit them — if a check is wrong the coder writes WHY in
# the mission's NOTES and stops):
#
#   scripts/clayos-host-privilege-rule.sh --tree <dir>
#       greps <dir>/scripts recursively (--include='*.sh', grep -rn semantics),
#       skips comment lines (an indented comment is not a call), and prints every
#       VIOLATING line after the allowances, in grep's "path:lineno:text" format
#       — the format both gates embed in their report. Exit 0 = nothing printed,
#       exit 1 = violations (grep convention).
#   --raw
#       the same scan WITHOUT the allowance deletions; comment lines are still
#       skipped, so --raw is exactly "matched, before anything was allowed".
#       This is what proves every allowance only ever DELETES a match.
#   --allowances
#       one line per EXPLICIT per-file allowance: "<file name> <reason >". Every
#       listed file must exist in the tree and the reason must be non-empty. The
#       list must name clayos-c2-divert-check.sh (its header says it runs INSIDE
#       the build container, its line 40 is the tree's known variable chroot).
#   The path can be overridden with CLAYOS_HOST_PRIVILEGE_RULE.
#
# WHAT MUST BE CAUGHT (one probe line per spelling from the mission brief, below):
#   the tool list sudo|doas|pkexec|losetup|kpartx|mount|umount as a WORD, each
#     tool caught however it is wrapped; `su` STAYS command-anchored (the brief:
#     too short for a word rule) and its command-start spelling keeps being caught;
#   chroot with ANY target, word-anchored like note 22: absolute, quoted shell
#     variable, ${var} and relative (../etc).
#
# WHAT MUST NOT TRIP (the rule decides and DOCUMENTS how; proved on the CURRENT
# tree, not on a copy): a message string that merely mentions a tool (say, echo
# or printf, in either quote kind) is not a call, and neither is a
# package-manager argument — the gate's own measured past (verify-c2.sh:145-147):
# an apt-get install argument and the debootstrap include list.
#
# ALLOWANCES ONLY DELETE: on the current tree every --raw hit must be either a
# chroot whose target is under /clayos (allowed since before, still matched
# first) or a chroot line in a file the rule names in --allowances.
# TESTED DISCOVERY 2026-10-30: the tree has MORE legitimate variable chroots than
# the mission brief knew — scripts/c2-make-rootfs.sh:123,176,192,230 (chroot of
# the staging tree inside the build container; the file's header says so). The
# clean-tree check will stay red until the coder names that file in the allowance
# list, with that reason, and shows the match deleted.
#
# WHAT THE PRODUCT COMMIT MUST ADD to the gates (the required entries; the
# tester writes no product code):
#   verify-c2.sh C2.0 and verify-l1.sh L1.0 call
#     scripts/clayos-host-privilege-rule.sh --tree "$project_root"
#     and fail when it prints anything; the report detail keeps naming the rule.
#   verify-c2.sh AND verify-l1.sh run THIS test and require 0 failed, as named
#     gate entries (L1 must not inherit C2-only regression again).
#   c2-static-mutation-test.sh is NOT part of this commit, so it is not frozen;
#     the coder may rewire its gate_host_privilege copy to the shared rule, but
#     its existing probes must keep their verdicts — the last section here runs
#     it and requires exit 0.
#
# THIS FILE IS SCANNED BY THE VERY CHECK IT TESTS. Every demonstration spelling
# is therefore written with a placeholder and glued by sed at run time, exactly
# like c2-static-mutation-test.sh's ___WORD___: @@T@@ is the tool word, @@C@@ is
# the chroot word, @@S@@ is su, @@M@@ and @@I@@ are message words. No tool word
# with a space after it is ever written literally in a code line or a string
# literal here. Comment lines may spell words: the rule — old and wanted — skips
# comments (and a sed replacement body always ends in a delimiter, so a glued
# tool never has a space after it IN this file, only in its run-time output).
# shellcheck disable=SC2016,SC2015
# reason: the probe bodies are shell TEXT written into probe files, so "$..." must not expand
# here; and ok() always returns 0, so "cond && ok || no" runs `no` exactly when cond is false.
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
rule=${CLAYOS_HOST_PRIVILEGE_RULE:-$project_root/scripts/clayos-host-privilege-rule.sh}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-rule-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS  %-62s %s\n' "$1" "$2"; }
no() { fail=$((fail + 1)); printf 'FAIL  %-62s %s\n' "$1" "$2"; }

# glue helper: a label is printed WITH the spelling it names, but the spelling
# itself is glued at run time so this file's text stays unmatchable.
say() { printf '%s\n' "$1" | sed "$2"; }

# the glue bodies: every replacement ends in a delimiter before any quote or
# space arrives, so a glued tool word never has a space after it IN this file.
sed_sudo="s/@@T@@/sudo/"
sed_mount="s/@@T@@/mount/"
sed_doas="s/@@T@@/doas/"
sed_pkexec="s/@@T@@/pkexec/"
sed_umount="s/@@T@@/umount/"
sed_losetup="s/@@T@@/losetup/"
sed_kpartx="s/@@T@@/kpartx/"
sed_chroot="s/@@C@@/chroot/"
sed_su="s/@@S@@/su/"
# tool words used inside assertions, glued out of this file's text on the fly:
w_chroot=$(printf '@@C@@' | sed "$sed_chroot")

# --- the OLD gate filter, copied from verify-c2.sh:174, for DIAGNOSIS only -----------
# It appears in no PASS/FAIL decision; its output only explains, per probe, that
# the old inline clause missed the spelling (or what it matched instead).
note_filter() { # dir
	grep -rnE '(^|[;|&()]|[$][(])[[:space:]]*(sudo|doas|pkexec|su|losetup|kpartx|mount|umount)[[:space:]]|(^|[^[:alnum:]_.-])chroot[[:space:]]+["'\'']?/' \
		--include='*.sh' "$1/scripts" 2>/dev/null |
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line ~ /^[[:space:]]*#/) next; print }'
}

rule_missing() {
	printf 'the shared rule script does not exist (mission A3: one rule both gates call)'
}

run_rule() { # args... (--tree defaults to the present tree)
	local t="$project_root"
	if [ "${1:-}" = "--tree" ]; then t=$2; shift 2; fi
	if [ -x "$rule" ]; then
		"$rule" --tree "$t" "$@" 2>"$tmp/rule.err"
	else
		return 3
	fi
}

# --- probe helper ---------------------------------------------------------------------
probe_dir=0
write_probe() { # body-with-placeholders, sed-body -> $dir
	probe_dir=$((probe_dir + 1))
	mkdir -p "$tmp/tree-$probe_dir/scripts"
	printf '%s\n' "$1" | sed "$2" >"$tmp/tree-$probe_dir/scripts/a-probe.sh"
	printf '%s\n' "$tmp/tree-$probe_dir"
}

check_catch() { # name, body, sed-body — the probe MUST be caught
	local dir out old rc
	dir=$(write_probe "$2" "$3")
	old=$(note_filter "$dir" | head -1 | cut -c1-60)
	if out=$(run_rule --tree "$dir"); rc=$?; [ "$rc" = 1 ] && [ -n "$out" ]; then
		ok "$1" "caught: $(printf '%s' "$out" | head -1 | sed 's/^[^:]*:[0-9]*://' | cut -c1-56)"
	else
		no "$1" "NOT caught (rc=${rc:-?}); the old verify-c2.sh:174 clause ${old:+matched '$old'}${old:-misses the spelling too}"
	fi
}

check_not_catch() { # name, body, sed-body — must stay clean
	local dir out rc
	dir=$(write_probe "$2" "$3")
	if out=$(run_rule --tree "$dir"); rc=$?; [ "$rc" = 0 ] && [ -z "$out" ]; then
		ok "$1" "not a call — the rule does not flag it"
	else
		no "$1" "flagged a non-call (rc=${rc:-?}): $(printf '%s' "${out:-}" | head -1 | cut -c1-60)"
	fi
}

# --- 0. the rule script exists and is executable ----------------------------------------
if [ -x "$rule" ]; then
	ok "the shared rule script exists and is executable" "$(printf '%s' "$rule" | sed "s|$project_root/||")"
else
	no "the shared rule script exists and is executable" "$(rule_missing)"
fi

# --- 1. the current tree is CLEAN under the rule -----------------------------------------
if clean_out=$(run_rule); clean_rc=$?; [ "$clean_rc" = 0 ] && [ -z "$clean_out" ]; then
	ok "the current tree is clean (the /clayos allowance + the named files suffice)" "0 violations after the allowances delete"
else
	no "the current tree is clean (the /clayos allowance + the named files suffice)" "$( [ "$clean_rc" = 3 ] && rule_missing || printf '%s' "$clean_out" | head -1 | sed "s|^$project_root/||" | cut -c1-75 )"
fi

# --- 2. the sudo spellings, one probe line each, each CAUGHT ------------------------------
check_catch "$(say 'probe 1: the tool behind its full path (/usr/bin/@@T@@ true)' "$sed_sudo")" \
	'/usr/bin/@@T@@ true' "$sed_sudo"
check_catch "$(say 'probe 2: behind the env wrapper (env @@T@@ true)' "$sed_sudo")" \
	'env @@T@@ true' "$sed_sudo"
check_catch "$(say 'probe 3: the command builtin (command @@T@@ -t tmpfs tmpfs /x)' "$sed_mount")" \
	'command @@T@@ -t tmpfs tmpfs /tmp/a3-probe' "$sed_mount"
check_catch "$(say 'probe 4: behind an assignment prefix (x=1 @@T@@ true)' "$sed_sudo")" \
	'x=1 @@T@@ true' "$sed_sudo"
check_catch "$(say 'probe 5: behind the exec prefix (exec @@T@@ true)' "$sed_sudo")" \
	'exec @@T@@ true' "$sed_sudo"
check_catch "$(say 'probe 6: behind a shell keyword (if @@T@@ true; then)' "$sed_sudo")" \
	'if @@T@@ true; then :; fi' "$sed_sudo"
check_catch "$(say 'probe 7: behind the negation operator (! @@T@@ true)' "$sed_sudo")" \
	'! @@T@@ true' "$sed_sudo"

# --- 3. the chroot spellings: ANY target -------------------------------------------------
check_catch "$(say 'probe 8: chroot of a quoted variable (@@C@@ "$ROOT" /)' "$sed_chroot")" \
	'@@C@@ "$ROOT" /' "$sed_chroot"
check_catch "$(say 'probe 9: chroot of a curly variable (@@C@@ ${root} /bin/sh)' "$sed_chroot")" \
	'@@C@@ ${root} /bin/sh' "$sed_chroot"
check_catch "$(say 'probe 10: chroot of a RELATIVE target (@@C@@ ../etc)' "$sed_chroot")" \
	'@@C@@ ../etc true' "$sed_chroot"

# --- 4. every tool of the word list, caught as a word once --------------------------------
check_catch "$(say 'probe 11: doas (x=1 @@T@@ true)' "$sed_doas")" 'x=1 @@T@@ true' "$sed_doas"
check_catch "$(say 'probe 12: pkexec (env @@T@@ /bin/true)' "$sed_pkexec")" 'env @@T@@ /bin/true' "$sed_pkexec"
check_catch "$(say 'probe 13: umount (exec @@T@@ /tmp/a3)' "$sed_umount")" 'exec @@T@@ /tmp/a3' "$sed_umount"
check_catch "$(say 'probe 14: losetup (x=1 @@T@@ /dev/loop0 img)' "$sed_losetup")" 'x=1 @@T@@ /dev/loop0 img' "$sed_losetup"
check_catch "$(say 'probe 15: kpartx (env @@T@@ -a img)' "$sed_kpartx")" 'env @@T@@ -a img' "$sed_kpartx"

# --- 5. `su` keeps its anchor: the command start is still a violation ---------------------
check_catch "$(say 'probe 16: @@S@@ stays command-anchored (@@S@@ -c true)' "$sed_su")" \
	'@@S@@ -c true' "$sed_su"

# --- 6. a message string that merely mentions a tool must NOT trip ------------------------
check_not_catch "$(say 'probe 17: an echo that mentions it (echo "send @@T@@ is required")' "$sed_sudo")" \
	"echo \"@@M@@ is required on this host\"" \
	"s/@@M@@/@@T@@ is required/; s/@@T@@/sudo/"
check_not_catch "$(say 'probe 18: a printf that mentions it, single-quoted (@@T@@ baseline)' "$sed_sudo")" \
	"printf '%s\\n' 'could not install the @@T@@ baseline'" "$sed_sudo"
check_not_catch "$(say 'probe 19: a package argument (apt-get install -y @@T@@)' "$sed_sudo")" \
	'apt-get install -y @@T@@' "$sed_sudo"
check_not_catch "$(say 'probe 20: an include list (--include=apt,locales,@@T@@ …)' "$sed_sudo")" \
	'debootstrap --include=apt,ca-certificates,locales,@@T@@ trixie "$stage"' "$sed_sudo"
# ...proved on the CURRENT tree: these three REAL lines are mentions, not calls:
for real in "clayos-l2-selftest.sh:81" "c1-install-check.sh:62" "verify-l2.sh:141"; do
	line=$(sed -n "${real##*:}p" "$project_root/scripts/${real%%:*}")
	if ! printf '%s' "$line" | grep -qF "$(printf 'the @@T@@ group' | sed "$sed_sudo")" &&
		! printf '%s' "$line" | grep -qF "$(printf '@@T@@ baseline' | sed "$sed_sudo")" &&
		! printf '%s' "$line" | grep -qF "$(printf 'bind @@M@@ back' | sed 's/@@M@@/mount/')"; then
		no "real tree line $real holds the expected mention" "$(printf '%s' "$line" | cut -c1-70)"
		continue
	fi
	if [ ! -x "$rule" ]; then
		no "real tree line $real is not flagged" "$(rule_missing)"
		continue
	fi
	if hit=$(run_rule | grep -F "scripts/$real:"); [ -n "$hit" ]; then
		no "real tree line $real is not flagged" "a message string got flagged: $(printf '%s' "$hit" | sed "s|^$project_root/||" | cut -c1-60)"
	else
		ok "real tree line $real is not flagged" "proved on the present tree, not on a copy"
	fi
done

# --- 7. the divert check's allowance is PER FILE -------------------------------------------
# The variable-tool chroot of clayos-c2-divert-check.sh:40 is allowed because the rule names
# the FILE. The same spelling in a foreign file must be caught.
check_catch "$(say 'probe 21: the divert spelling in a FOREIGN file (zz() { @@C@@ "$root" env … })' "$sed_chroot")" \
	'zz() { @@C@@ "$root" /usr/bin/env DEBIAN_FRONTEND=noninteractive "$@"; }' "$sed_chroot"

# --- 8. allowances on the real tree: matched FIRST, then only deleted ----------------------
if raw_out=$(run_rule --raw); raw_rc=$?; [ "$raw_rc" = 1 ] && [ -n "$raw_out" ]; then
	ok "--raw finds matches before any allowance" "$(printf '%s\n' "$raw_out" | grep -c .) line(s) matched"
else
	no "--raw finds matches before any allowance" "$( [ "$raw_rc" = 3 ] && rule_missing || printf 'raw mode produced nothing (rc=%s) — a delete-only allowance cannot be proved' "$raw_rc" )"
fi
if [ -x "$rule" ]; then
	if printf '%s\n' "$raw_out" | grep -F 'scripts/clayos-c2-divert-check.sh:40:' | grep -F " $w_chroot " >/dev/null; then
		ok "--raw matches the divert check's known variable chroot" "clayos-c2-divert-check.sh:40 is matched FIRST, then deleted by its allowance"
	else
		no "--raw matches the divert check's known variable chroot" "a variable-target tool was not even matched raw — the ANY-target clause is missing"
	fi
	if printf '%s\n' "$raw_out" | grep -F 'scripts/c2-make-rootfs.sh:' | grep -F "$w_chroot " >/dev/null; then
		ok "--raw matches c2-make-rootfs.sh's staging chroots (tested discovery)" "lines 123/176/192/230 matched — the clean tree needs that file named in --allowances, with its build-container reason"
	else
		no "--raw matches c2-make-rootfs.sh's staging chroots (tested discovery)" "a legitimate container-side variable chroot escaped the raw scan, so the clean check would pass for the wrong reason"
	fi
	bad=""
	# A raw hit is allowed only by the /clayos rule or by a file the rule's OWN --allowances
	# list names -- not by the file name appearing somewhere in the rule's text.
	allowed_files=$("$rule" --allowances 2>/dev/null | awk '{print $1}')
	while IFS= read -r rl; do
		case "$rl" in
		*"$w_chroot "*'/clayos'*) ;; # the /clayos allowance, matched then deleted
		*)
			bn=$(basename "${rl%%:*}")
			if ! printf '%s\n' "$allowed_files" | grep -qxF "$bn"; then
				bad="$bad$(printf '%s\n' "$rl" | sed "s|^$project_root/||" | cut -c1-70)
"
			fi
			;;
		esac
	done <<<"$raw_out"
	if [ -z "$bad" ]; then
		ok "every raw hit is an allowance target (delete-only, proved in both directions)" "/clayos targets + the files the rule names"
	else
		no "every raw hit is an allowance target (delete-only, proved in both directions)" "a raw hit no allowance covers: (head) $(printf '%s' "$bad" | head -1)"
	fi
else
	no "--raw matches the divert check's known variable chroot" "$(rule_missing)"
	no "--raw matches c2-make-rootfs.sh's staging chroots (tested discovery)" "$(rule_missing)"
	no "every raw hit is an allowance target (delete-only, proved in both directions)" "$(rule_missing)"
fi

# --- 9. the allowance list ------------------------------------------------------------------
if [ ! -x "$rule" ]; then
	no "--allowances lists every per-file allowance with its reason" "$(rule_missing)"
	no "the rule script documents HOW a message mention is excluded" "$(rule_missing)"
elif list=$("$rule" --allowances); [ -n "$list" ] && printf '%s\n' "$list" | grep -q '^clayos-c2-divert-check.sh '; then
	ok "--allowances lists every per-file allowance with its reason" "$(printf '%s\n' "$list" | grep -c .) file(s), the divert check is named"
	while IFS= read -r l; do
		f=${l%% *}
		if [ ! -f "$project_root/scripts/$f" ]; then
			no "each allowance names a real file with a reason" "$f listed in --allowances but absent from scripts/"
		elif [ "${l#"$f "}" = "$l" ] || [ -z "${l#"$f "}" ]; then
			no "each allowance names a real file with a reason" "no reason after $f"
		else
			ok "each allowance names a real file with a reason" "$(printf '%s' "$l" | cut -c1-75)"
		fi
	done <<<"$list"
else
	no "--allowances lists every per-file allowance with its reason" "the rule printed nothing (or no reason) for its per-file allowances"
fi
if [ -x "$rule" ]; then
	if grep -qi 'mention' "$rule" 2>/dev/null; then
		ok "the rule script documents HOW a message mention is excluded" "the decision is written in the rule itself (the judge reads it)"
	else
		no "the rule script documents HOW a message mention is excluded" "no mention decision found in the rule's own text"
	fi
else
	:
fi

# --- 10. the existing probes keep their old verdicts ----------------------------------------
if out=$("$here/c2-static-mutation-test.sh" 2>&1); then
	ok "the existing probes keep their verdicts (c2-static-mutation-test.sh)" "$(printf '%s\n' "$out" | tail -1)"
else
	no "the existing probes keep their verdicts (c2-static-mutation-test.sh)" "$(printf '%s\n' "$out" | tail -1)"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
exit 0
