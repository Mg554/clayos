# shellcheck shell=bash
# l3-gate-proofs.sh -- sourced, not run: the ONE way verify-l3.sh runs a proof script as a named,
# counted check (L4 mission A4 item 4). scripts/l4-gate-proof-mutation.sh sources this same file
# to show each check FAILING by name when its proof fails.
#
# The caller defines report NAME RC DETAIL (verify-l3.sh's own) and $tmp (a scratch directory).

# gate_proof NAME PROOF [REPO BENCH] -- runs PROOF (with REPO BENCH when given) and reports NAME.
# A proof that needs a staged rootfs and has none is a FAIL ("skipped"), never a pass.
gate_proof() {
	local name=$1 proof=$2 log
	shift 2
	log=$(mktemp "${tmp:-/tmp}/gate-proof.XXXXXX") || { report "$name" 1 "no scratch file for the log"; return; }
	if [ $# -ge 2 ] && [ ! -d "$2/build/rootfs/usr/bin" ]; then
		report "$name" 1 "skipped: no staged rootfs under $2"
	elif [ ! -f "$proof" ]; then
		report "$name" 1 "skipped: no proof at $proof"
	elif timeout 1800 bash "$proof" "$@" >"$log" 2>&1; then
		report "$name" 0 "$(grep -E 'summary|passed, ' "$log" | tail -1)"
	else
		grep -E 'FAIL|summary' "$log" | tail -6
		# A proof that stopped before its first check prints neither: its last line says why.
		report "$name" 1 "$({ grep -E 'FAIL|summary|failed' "$log" || tail -1 "$log"; } | head -1 | cut -c1-100)"
	fi
	rm -f "$log"
}
