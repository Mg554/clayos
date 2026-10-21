#!/bin/bash
# c2-net-check-test.sh — the unit test for the C2.9 network comparison.
#
# The gate RUNS this (like C1.5 runs c1-closure-test.sh), because a comparison that has only
# ever been seen to fail for a DHCP countdown has not been shown to work. Each case below is a
# pair of synthetic snapshots, and the expected verdict is written next to it.
#
# Note C2-8, verbatim in intent: the check failed on every run because `ip -o addr show`
# carries `valid_lft 5804sec`, which ticks down. So the first case is that one, and it must
# PASS after normalisation. The rest are there to prove the check has not been made blind by
# fixing that.
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-net-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
# A verdict that is not a PAIR of snapshots: a rule that must hold, checked directly.
v() { # name, 0|1 rc
	if [ "$2" -eq 0 ]; then
		pass=$((pass + 1))
		printf 'PASS  %-46s\n' "$1"
	else
		fail=$((fail + 1))
		printf 'FAIL  %-46s\n' "$1"
	fi
}
t() { # name, expected-rc, before-heredoc-file, after-heredoc-file
	local name=$1 want=$2
	"$here/clayos-net-diff.sh" "$tmp/b" "$tmp/a" >"$tmp/out" 2>&1
	local got=$?
	if [ "$got" -eq "$want" ]; then
		pass=$((pass + 1))
		printf 'PASS  %-46s (exit %s, as required)\n' "$name" "$want"
	else
		fail=$((fail + 1))
		printf 'FAIL  %-46s (exit %s, required %s)\n' "$name" "$got" "$want"
		sed 's/^/      /' "$tmp/out" | head -5
	fi
}

# --- 1. the DHCP countdown: must NOT fail ------------------------------------------
# Produced the way the real thing is -- through the normalisation rules -- because a test
# that hand-removes the field tests the test, not the check.
norm() { sed -E 's/[[:space:]]+valid_lft [^ ]+//; s/[[:space:]]+preferred_lft [^ ]+//'; }
cat >"$tmp/b" <<'EOF'
2: enp0s25 inet 192.168.0.106/24 brd 192.168.0.255 scope global dynamic enp0s25 valid_lft 5804sec preferred_lft 5804sec
enp0s25 UP,
default via 192.168.0.1 dev enp0s25
EOF
cat >"$tmp/a" <<'EOF'
2: enp0s25 inet 192.168.0.106/24 brd 192.168.0.255 scope global dynamic enp0s25 valid_lft 5801sec preferred_lft 5801sec
enp0s25 UP,
default via 192.168.0.1 dev enp0s25
EOF
norm <"$tmp/b" >"$tmp/b2" && mv "$tmp/b2" "$tmp/b"
norm <"$tmp/a" >"$tmp/a2" && mv "$tmp/a2" "$tmp/a"
t "lease countdown, normalised, does not fail" 0

# --- 2. veth churn from the user's containers: must NOT fail -------------------------
# The name form matters: `ip -o link show` prints veth peers as "veth1a2b3c@if3:", and the
# snapshot's filter is written for that form. The first version of this case used a bare
# "veth1a2b3c" and FAILED, which is the filter being tested honestly rather than the case
# being quietly weakened to match it.
nolink() { grep -vE '^veth[0-9a-z]*[@:]'; }
cat >"$tmp/b" <<'EOF'
enp0s25 UP,
docker0 UP,
veth1a2b3c@if3 UP,
EOF
cat >"$tmp/a" <<'EOF'
enp0s25 UP,
docker0 UP,
EOF
nolink <"$tmp/b" >"$tmp/b2" && mv "$tmp/b2" "$tmp/b"
nolink <"$tmp/a" >"$tmp/a2" && mv "$tmp/a2" "$tmp/a"
t "a disappearing veth pair does not fail" 0

# --- 3. a tap interface appearing: MUST fail ------------------------------------------
cat >"$tmp/b" <<'EOF'
enp0s25 UP,
EOF
cat >"$tmp/a" <<'EOF'
enp0s25 UP,
tap0 UP,
EOF
t "a new tap0 fails" 1

# --- 4. a new default route: MUST fail ------------------------------------------------
cat >"$tmp/b" <<'EOF'
default via 192.168.0.1 dev enp0s25
EOF
cat >"$tmp/a" <<'EOF'
default via 192.168.0.1 dev enp0s25
default via 10.8.0.1 dev tap0
EOF
t "a new default route fails" 1

# --- 5. an address added on a real interface: MUST fail -------------------------------
cat >"$tmp/b" <<'EOF'
enp0s25 inet 192.168.0.106/24 scope global dynamic enp0s25
EOF
cat >"$tmp/a" <<'EOF'
enp0s25 inet 192.168.0.106/24 scope global dynamic enp0s25
enp0s25 inet 10.8.0.5/24 scope global enp0s25
EOF
t "an address added to the uplink fails" 1

# --- 6. an interface going DOWN: MUST fail ---------------------------------------------
cat >"$tmp/b" <<'EOF'
enp0s25 UP,
wlo1 DOWN,
EOF
cat >"$tmp/a" <<'EOF'
enp0s25 DOWN,
wlo1 DOWN,
EOF
t "the uplink going down fails" 1

# --- 7. unchanged: must pass, and must say nothing -------------------------------------
cat >"$tmp/b" <<'EOF'
enp0s25 UP,
tailscale0 UP,
default via 192.168.0.1 dev enp0s25
EOF
cp "$tmp/b" "$tmp/a"
t "identical snapshots pass" 0

# --- 8. the normalisation of the ROUTES, driven through the snapshot script ----------
# A veth's addresses and its links are already dropped, and its ROUTES were not: the L1
# gate's first run failed "the host network untouched" on four IPv6 route lines that
# belonged to the USER's own Docker containers. The rule is applied through the
# snapshot script's own filter, so this case cannot drift away from the rule.
cat >"$tmp/routes-in" <<'EOF'
default via 192.168.0.1 dev enp0s25
anycast fe80:: dev vethc127ad0 table local proto kernel metric 0 pref medium
fe80::/64 dev vethc127ad0 proto kernel metric 256 pref medium
local fe80::b428:35ff:fe3e:ee4e dev vethc127ad0 table local proto kernel metric 0 pref medium
multicast ff00::/8 dev vethc127ad0 proto kernel metric 256 pref medium
EOF
"$here/clayos-net-snapshot.sh" --filter-routes <"$tmp/routes-in" >"$tmp/routes-out" 2>/dev/null
if grep -q 'veth' "$tmp/routes-out"; then
	v "a route that names a veth is dropped by the normalisation" 1
else
	v "a route that names a veth is dropped by the normalisation" 0
fi
if grep -q 'default via 192.168.0.1 dev enp0s25' "$tmp/routes-out"; then
	v "a real route is NOT dropped by the normalisation" 0
else
	v "a real route is NOT dropped by the normalisation" 1
fi

# --- 9. a route on a real interface: must NOT be dropped ------------------------------
cat >"$tmp/routes-in" <<'EOF'
default via 10.8.0.1 dev tap0
EOF
"$here/clayos-net-snapshot.sh" --filter-routes <"$tmp/routes-in" >"$tmp/routes-out" 2>/dev/null
if grep -q 'tap0' "$tmp/routes-out"; then
	v "a route on a tap0 is NOT dropped by the normalisation" 0
else
	v "a route on a tap0 is NOT dropped by the normalisation" 1
fi

# --- and the snapshot script itself, on the live host, twice, 8 seconds apart -----------
"$here/clayos-net-snapshot.sh" >"$tmp/live1" 2>/dev/null
sleep 8
"$here/clayos-net-snapshot.sh" >"$tmp/live2" 2>/dev/null
if "$here/clayos-net-diff.sh" "$tmp/live1" "$tmp/live2" >"$tmp/out" 2>&1; then
	pass=$((pass + 1))
	printf 'PASS  %-46s (%s lines, stable over 8 s)\n' "live host is stable over 8 s" "$(wc -l <"$tmp/live1")"
else
	fail=$((fail + 1))
	printf 'FAIL  %-46s\n' "live host is stable over 8 s"
	sed 's/^/      /' "$tmp/out" | head -8
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
exit 0