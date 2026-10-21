#!/bin/bash
# clayos-net-snapshot.sh — print a NORMALISED snapshot of the host's network state.
#
# WHY IT HAS TO BE NORMALISED, and the two things that were measured to need it (note C2-8):
#
#   * `ip -o addr show` prints the DHCP lease countdown on every dynamic address, so two
#     snapshots three seconds apart differ:
#         2: enp0s25 inet 192.168.0.106/24 ... valid_lft 5804sec preferred_lft 5804sec
#         2: enp0s25 inet 192.168.0.106/24 ... valid_lft 5801sec preferred_lft 5801sec
#     A check that compares those raw fails on EVERY run, whatever the gate did, which is a
#     check that cannot fail for the right reason and only ever fails for the wrong one.
#
#   * the host's interfaces include the USER's Docker bridges and per-container veth pairs,
#     and those come and go when the USER starts and stops their containers (hermes does),
#     not when the gate does. Measured on this host right now: 9 veth links, 8 docker
#     bridges, 14 routes that are `proto kernel` + `linkdown` — all of them belonging to
#     containers that are not ours.
#
# WHAT IS DELIBERATELY NOT IN THE SNAPSHOT: `nft list ruleset` and `ip6tables -S`, because
# reading them needs root and root on this host is refused and forbidden (notes C2-1, C2-4).
# That is a real gap in the evidence and it is stated rather than papered over: a gate that
# silently changed firewall rules would not be caught here.
set -uo pipefail
export LC_ALL=C

# Addresses: drop the lease countdown, drop veth pairs.
ip -o addr show 2>/dev/null |
	sed -E 's/[[:space:]]+valid_lft [^ ]+//; s/[[:space:]]+preferred_lft [^ ]+//' |
	grep -vE ': veth[0-9a-z]*(@|$| )' || true

# Link names and their state. OPERATIONAL/NO-CARRIER live in field 9 for some devices and
# further along for others, so both are captured rather than one being guessed at.
ip -o link show 2>/dev/null |
	awk '{ s = ""; for (i = 2; i <= NF; i++) if ($i ~ /^(UP|DOWN|UNKNOWN|LOWER_UP|NO-CARRIER)$/) s = s $i ","; print $2, s }' |
	grep -vE '^veth[0-9a-z]*[:@]' || true

# Routes, all tables, sorted (the kernel does not promise an order and we compare sets).
#
#   * `proto kernel ... linkdown` is dropped for the reason above: 14 such lines, all of
#     them the user's containers.
#   * a route that names a VETH DEVICE is dropped for the same reason. Measured on the
#     L1 gate's first run: the user's own Docker containers churn while the gate runs,
#     and a veth that appears brings four IPv6 route lines with it (anycast, the prefix,
#     the local address and the multicast). The gate failed on the USER's containers,
#     which is the same false failure the lease countdown was, in a different place: the
#     veth's addresses and its links were already dropped, and its routes were not.
#
# The rule is a FUNCTION, and the test drives the function through --filter-routes, so
# the test cannot drift away from the rule it is testing.
filter_routes() {
	grep -vE 'proto kernel.*linkdown' |
		grep -vE 'dev veth[0-9a-z]+' |
		sed -E 's/[[:space:]]+/ /g; s/[[:space:]]*$//' |
		LC_ALL=C sort
}

# --filter-routes reads ROUTES ON STDIN and prints the ones that survive. It exists so
# that the normalisation above can be tested with a route table that is KNOWN, instead
# of with whatever the host happens to have.
if [ "${1:-}" = "--filter-routes" ]; then
	filter_routes
	exit 0
fi

ip route show table all 2>/dev/null | filter_routes || true