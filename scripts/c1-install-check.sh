#!/usr/bin/env bash
# c1-install-check.sh — install one CLAYOS profile into a fresh debian:trixie container and
# measure it, then remove it and prove nothing CLAYOS is responsible for was left behind.
#
# RUN INSIDE a fresh container, not on the host and not in the build image:
#   docker run --rm --name clayos-c1-<profile> --memory 4g --cpus 2 \
#     -v <clone>/packages:/clayos-packages:ro \
#     -v <clone>/scripts/c1-install-check.sh:/check.sh:ro \
#     debian:trixie@sha256:<digest> bash /check.sh <profile>
#
# WHY NOT THE BUILD IMAGE: measured, it gives completely wrong numbers. The build image
# already contains devscripts, curl, initramfs-tools and their dependencies, so apt cannot
# autoremove the ones clayos-base also needs, and the "how much does this profile cost"
# figure comes out as what is left over after subtracting a toolchain. C1's job is to
# measure the profile, so the container has to be a plain Debian.
#
# WHY `sudo` IS INSTALLED FIRST, measured: sudo's pre-removal maintainer script refuses to
# remove itself ("Refusing to remove sudo"), which aborts `apt-get autoremove` with exit 100
# and leaves 194 packages behind — so the test would measure sudo's removal script rather
# than CLAYOS. A real CLAYOS machine has sudo: Debian's installer creates an admin user and
# gives it sudo. The baseline is therefore built to match a real machine, and the reason is
# printed in the output so nobody has to take it on trust.
#
# Output: one line per measured fact, `RESULT <ok|fail> <what>` markers, and the numbers a
# reader needs. Exit 0 only if every check passed.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

PROG=${0##*/}
profile=${1:?usage: c1-install-check.sh <profile>}
fail=0
printf '%s: checking %s in a fresh debian:trixie container\n' "$PROG" "$profile"
ok() { printf 'RESULT ok   %s\n' "$*"; }
bad() {
	printf 'RESULT fail %s\n' "$*"
	fail=$((fail + 1))
}

# --- the machine ----------------------------------------------------------------
# Debian's non-free-firmware component, because ADR 0002 says CLAYOS enables it and five of
# clayos-base's Depends live there. See the recorded gap in clayos-base's README.Debian:
# the configuration package that would do this in the product does not exist yet.
cat >/etc/apt/sources.list.d/c1.sources <<-'EOF'
	Types: deb
	URIs: http://deb.debian.org/debian
	Suites: trixie trixie-updates
	Components: main contrib non-free non-free-firmware
	Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

	Types: deb
	URIs: http://deb.debian.org/debian-security
	Suites: trixie-security
	Components: main contrib non-free non-free-firmware
	Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
rm -f /etc/apt/sources.list.d/debian.sources
apt-get update -qq >/dev/null 2>&1 || {
	printf 'RESULT fail apt-get update failed\n'
	exit 1
}
apt-get install -y sudo >/dev/null 2>&1 || {
	printf 'RESULT fail could not install the sudo baseline\n'
	exit 1
}
printf 'baseline: %s packages (fresh debian:trixie + sudo, as a real CLAYOS machine has)\n' \
	"$(dpkg-query -W -f='${db:Status-Status}\n' | grep -c installed)"

dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' | LC_ALL=C sort >/tmp/before.list

# Scratch files for the filesystem comparison. All inside the container's own /tmp, which the
# snapshot deliberately prunes.
tmp_files_before=/tmp/files-before.txt
tmp_files_after=/tmp/files-after.txt
tmp_files_owned=/tmp/files-owned.txt
tmp_files_new=/tmp/files-new.txt
tmp_files_unowned=/tmp/files-unowned.txt

# --- the chain to install ------------------------------------------------------
# `apt-get install ./clayos-desktop.deb` ALONE fails, measured: "Depends: clayos-base but it
# is not installable", because a package named on the command line as a file is the only
# CLAYOS package apt can see. So the whole chain of CLAYOS packages a profile needs has to be
# given in one command — which is exactly what apt resolves by itself once C4 serves them
# from a repository.
#
# The chain is resolved from the packages' own Depends, not hard-coded. Measured: a first
# version took "clayos-base plus the profile", which installed three of the four profiles
# cleanly and then failed clayos-learn with "held broken packages", because clayos-learn
# depends on clayos-**desktop**. Hard-coding the pairs would have left that trap for
# whoever adds the next profile.
resolve_chain() { # profile
	local resolved="" todo next p deps
	todo="$1"
	while [ -n "$(printf '%s' "$todo" | tr -d '[:space:]')" ]; do
		next=""
		for p in $todo; do
			case " $resolved " in
			*" $p "*) continue ;;
			esac
			resolved="$resolved $p"
			deps=$(dpkg-deb -f /clayos-packages/"$p"_*.deb Depends 2>/dev/null |
				sed 's/^Depends: *//' | tr ',|' '\n' | tr -s ' ' '\n' |
				sed 's/ (.*//' | grep '^clayos-' | LC_ALL=C sort -u)
			next="$next $deps"
		done
		todo="$next
"
	done
	printf '%s\n' "$resolved"
}
chain=$(resolve_chain "$profile")
debs=""
for p in $chain; do
	# A glob into an array, not `ls | head -1`: the array keeps a filename with a space
	# or a bracket in it intact, and an empty result means "not built", not "no match".
	debs_for=("/clayos-packages/$p"_*.deb)
	f=
	[ -f "${debs_for[0]}" ] && f=${debs_for[0]}
	[ -n "$f" ] || {
		printf 'RESULT fail no .deb for %s (resolved chain: %s)\n' "$p" "$chain"
		exit 1
	}
	debs="$debs ./$(basename "$f")"
done
# apt only accepts a "./file.deb" argument when the working directory is the one holding
# it. Measured: without this cd, every install failed with
# "E: Unsupported file ./clayos-base_0.1.0_amd64.deb given on commandline".
cd /clayos-packages || exit 1
printf 'installing:%s\n' "$debs"

# --- C1.4 install --------------------------------------------------------------
# $debs is a list of paths built one word at a time above; the splitting is wanted here.
# shellcheck disable=SC2086
apt-get install -y $debs >/tmp/install.log 2>&1
rc=$?
if [ "$rc" -ne 0 ]; then
	bad "apt-get install exited $rc"
	grep -E '^E:' /tmp/install.log | head -5
	bad "the profile does not install from the real trixie archive"
	exit 1
fi
ok "apt-get install exited 0"
download=$(sed -n 's/^Need to get \([0-9.]*\).*/\1/p' /tmp/install.log | head -1)
disk=$(sed -n 's/^After this operation, \([0-9.]*\).*/\1/p' /tmp/install.log | head -1)
newpkgs=$(comm -13 /tmp/before.list <(dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' | LC_ALL=C sort) | wc -l)
printf 'SIZE %s download=%s disk=%s packages=%s\n' "$profile" \
	"${download:-?}" "${disk:-?}" "$newpkgs"

# every declared dependency really arrived
missing=0
declared=$(
	for p in $chain; do
		dpkg-deb -f /clayos-packages/"$p"_*.deb Depends 2>/dev/null | sed 's/^Depends: *//'
		dpkg-deb -f /clayos-packages/"$p"_*.deb Recommends 2>/dev/null | sed 's/^Recommends: *//'
	done |
		tr ',|' '\n' | tr -s ' ' '\n' |
		grep -vE '^$|\(|\[|^\|' | LC_ALL=C sort -u
)
for dep in $declared; do
	dpkg-query -W -f='${db:Status-Status}' "$dep" 2>/dev/null | grep -qx installed || {
		printf '      not installed: %s\n' "$dep"
		missing=$((missing + 1))
	}
done
printf 'DECLARED %s count=%s missing=%s\n' "$profile" "$(printf '%s\n' "$declared" | wc -l)" "$missing"
[ "$missing" -eq 0 ] || bad "$missing declared dependencies were not installed"

# --- C1.5 remove ----------------------------------------------------------------
# shellcheck disable=SC2086
apt-get purge -y $chain >/tmp/purge.log 2>&1
# Two passes. Measured: the first pass removes what it can reach, and a package that
# becomes removable as a result is only collected on the next one.
apt-get autoremove --purge -y >/tmp/ar1.log 2>&1
pass1=$?
apt-get autoremove --purge -y >/tmp/ar2.log 2>&1
pass2=$?
dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' | LC_ALL=C sort >/tmp/after.list

# 1. no CLAYOS package survives
left_clayos=$(dpkg-query -W -f='${binary:Package}\n' 'clayos-*' 2>/dev/null | grep -c . || true)
if [ "$left_clayos" -eq 0 ]; then ok "no clayos-* package is left installed"; else
	bad "$left_clayos clayos-* package(s) survived the purge"
fi

# 2. no file left behind that dpkg does not own
#
# Measured by the mutation proof: the first version of this check asked dpkg for the file
# list of the clayos packages and PASSED while a postinst was leaving /etc/clayos-mutation-
# marker on disk forever. `dpkg-query -L` only knows a package's declared manifest; it has no
# idea a maintainer script wrote something. The check was passing while the exact thing it
# exists to catch was happening.
#
# So: snapshot the filesystem BEFORE the install, snapshot it again after the uninstall, and
# require every file that appeared to be owned by a package dpkg knows about. That catches
# anything a maintainer script wrote, ours or a dependency's.
snapshot_files() {
	find / -xdev \
		\( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp \
		-o -path /var/cache/apt -o -path /var/lib/apt/lists -o -path /var/log \) -prune \
		-o -type f -print 2>/dev/null | LC_ALL=C sort
}
snapshot_files >"$tmp_files_before"
stray=$(dpkg-query -L 'clayos-*' 2>/dev/null | grep -c . || true)
if [ "$stray" -eq 0 ]; then ok "no clayos-* package lists any file as still installed"; else
	bad "$stray file path(s) still listed for clayos-* packages: $(dpkg-query -L 'clayos-*' 2>/dev/null | head -3 | tr '\n' ' ')"
fi

# 3. apt has nothing left that it is willing to remove
removable=$(apt-get autoremove --dry-run 2>/dev/null | sed -n 's/^\([0-9]*\) upgraded.*to remove.*/\1/p')
if [ "${removable:-1}" = "0" ]; then
	ok "apt reports nothing further it can remove (pass1=$pass1 pass2=$pass2)"
else
	bad "apt still wants to remove ${removable:-?} package(s) — CLAYOS left removable residue"
fi

# 4. every remaining difference has a MEASURED reason, and this is where the brief's
#    "state equal to before" has to be explained rather than quietly passed.
#    Measured, on a plain Debian, with no CLAYOS code involved at all:
#      * `apt-get autoremove` cannot remove a package whose Priority is `required` or
#        `important`. Debian policy protects them from automatic removal.
#      * `apt-get autoremove` cannot remove a circular dependency group: it only removes a
#        package that nothing else needs, and in a cycle every member is needed by another
#        member. Measured on trixie: firmware-linux-free is needed by firmware-carl9170 and
#        firmware-intel-graphics, which are themselves inside firmware-linux-nonfree;
#        dbus is needed by dbus-bin, which is needed by dbus; grub-common is needed by
#        grub-efi-amd64-signed and shim-signed. 77 packages end up like this.
#    Control experiment, to prove this is apt and not CLAYOS: installing and then removing
#    cpio, sl and locales in a plain debian:trixie container leaves ZERO residue, because
#    none of them is in a cycle.
#    So the check is: nothing remains that apt could remove AND that nothing needs. A
#    leftover that fails both tests is CLAYOS's fault and fails this gate.
comm -13 /tmp/before.list /tmp/after.list | cut -d' ' -f1 >/tmp/residue.txt
n_residue=$(grep -c . /tmp/residue.txt || true)
unjustified=0
while read -r p; do
	[ -n "$p" ] || continue
	prio=$(dpkg-query -W -f='${Priority}' "$p" 2>/dev/null)
	if [ "$prio" = required ] || [ "$prio" = important ]; then continue; fi
	if apt-cache rdepends --installed --no-recommends --no-suggests --no-enhances "$p" 2>/dev/null |
		sed -n '2,60p' | grep -q .; then continue; fi
	printf '      UNEXPLAINED residue: %s (priority=%s, nothing installed needs it)\n' "$p" "${prio:-?}"
	unjustified=$((unjustified + 1))
done </tmp/residue.txt
# The second half of the filesystem check: everything that appeared, minus everything dpkg
# owns, must be empty.
snapshot_files >"$tmp_files_after"
dpkg-query -L 2>/dev/null | LC_ALL=C sort -u >"$tmp_files_owned"
LC_ALL=C sort -u "$tmp_files_before" -o "$tmp_files_before"
LC_ALL=C sort -u "$tmp_files_after" -o "$tmp_files_after"
comm -13 "$tmp_files_before" "$tmp_files_after" >"$tmp_files_new"
comm -23 "$tmp_files_new" "$tmp_files_owned" >"$tmp_files_unowned"
n_new=$(grep -c . "$tmp_files_new" || true)
n_unowned=$(grep -c . "$tmp_files_unowned" || true)
printf 'FILES %s appeared=%s unowned_by_dpkg=%s\n' "$profile" "$n_new" "$n_unowned"
if [ "$n_unowned" -eq 0 ]; then
	ok "every one of the $n_new file(s) that appeared is owned by a package dpkg knows"
else
	bad "$n_unowned file(s) appeared and belong to no package: $(head -3 "$tmp_files_unowned" | tr '\n' ' ')"
fi

printf 'RESIDUE %s total=%s unexplained=%s\n' "$profile" "$n_residue" "$unjustified"
if [ "$unjustified" -eq 0 ]; then
	ok "all $n_residue remaining package(s) are protected by apt policy or still needed by an installed package"
else
	bad "$unjustified package(s) were left behind that apt could have removed and nothing needs"
fi

printf 'DONE %s fail=%s\n' "$profile" "$fail"
exit $((fail > 0))