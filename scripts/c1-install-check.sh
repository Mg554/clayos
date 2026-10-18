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
# NAMES ONLY, for the comparisons that ask "was this already here?". The first version of
# this check compared a bare name against before.list, whose lines are "name status" — so
# `grep -xFf` never matched, every "kept by something pre-existing" came out FALSE, and the
# mechanism then had to be invented. It was.
dpkg-query -W -f='${binary:Package}\n' | LC_ALL=C sort >/tmp/before-names.txt

# Scratch files for the filesystem comparison. All inside the container's own /tmp, which the
# snapshot deliberately prunes.
tmp_files_before=/tmp/files-before.txt
tmp_files_after=/tmp/files-after.txt
tmp_files_owned=/tmp/files-owned.txt
tmp_files_new=/tmp/files-new.txt
tmp_files_unowned=/tmp/files-unowned.txt
tmp_files_runtime=/tmp/files-runtime.txt

# Filesystem snapshot BEFORE anything is installed. Measured: the first version took it here
# — which is AFTER the purge — so both snapshots were seconds apart and nothing could ever
# "appear". A file a maintainer script wrote at INSTALL time was in both, the check could not
# fail on the exact thing it exists to catch, and the commit that introduced it claimed
# otherwise. Snapshot first, install, purge, snapshot again.
snapshot_files() {
	find / -xdev \
		\( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp \
		-o -path /var/cache/apt -o -path /var/lib/apt/lists -o -path /var/log \) -prune \
		-o -type f -print 2>/dev/null | LC_ALL=C sort
}
snapshot_files >"$tmp_files_before"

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
dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' | LC_ALL=C sort >/tmp/after-default.list
n_default_residue=$(comm -13 /tmp/before.list /tmp/after-default.list | grep -c . || true)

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
# --- 4. the residue, classified with APT'S OWN ANSWER, not with our parsing ----
#
# The previous version of this check explained any residue package by "something installed
# depends on it", which is satisfied by another residue package and therefore explains
# everything, including things we should not tolerate. Its stated reason — that apt cannot
# remove a circular dependency group — was WRONG, and is retracted: apt's autoremove is a
# mark-and-sweep from the manually-installed set, so a cycle nothing manual reaches is
# removable. Measured mechanism, on a real run of clayos-base + clayos-desktop:
#
#   * residue after purge + two `apt-get autoremove --purge` passes: 77 packages
#   * `apt-get autoremove -o APT::AutoRemove::RecommendsImportant=false` removes 20 MORE
#     per pass, and taking that option through to the end leaves 19
#   * APT::AutoRemove::RecommendsImportant DEFAULTS TO TRUE, so apt keeps everything a
#     still-installed package Recommends. That single default is worth 58 of the 77.
#   * the remaining 19 are apt-protected or hung off things that are: Priority
#     required/important (systemd, udev, adduser, ...) and apt's own
#     APT::NeverAutoRemove, which on this system is "^firmware-linux.* ^linux-firmware$
#     ^linux-image-*" — read from `apt-config dump`, not hard-coded here.
#   * APT::AutoRemove::RecommendsImportant=false is used for the MEASUREMENT only. It is a
#     change to apt's policy, so it is recorded and reported rather than assumed, and the
#     number with and without it is printed on every run.
#
# The justification test is then one question per package: is anything still installed that
# was already here before the profile was installed, and wants it? Recommends counts, because
# Recommends is the mechanism that keeps these packages. A package that is neither
# apt-protected nor wanted by anything pre-existing is unexplained, and unexplained residue
# is a failure, not a note.
apt-get autoremove --purge -y -o APT::AutoRemove::RecommendsImportant=false >/tmp/ar3.log 2>&1
dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' | LC_ALL=C sort >/tmp/after.list
comm -13 /tmp/before.list /tmp/after.list | cut -d' ' -f1 | LC_ALL=C sort >/tmp/residue.txt
n_residue=$(grep -c . /tmp/residue.txt || true)

apt-mark showmanual 2>/dev/null | LC_ALL=C sort >/tmp/manual.txt
n_manual=$(LC_ALL=C comm -12 /tmp/residue.txt /tmp/manual.txt | grep -c . || true)
if [ "$n_manual" -eq 0 ]; then
	ok "no residue package is marked manually installed ($n_residue residue package(s))"
else
	bad "$n_manual residue package(s) are marked MANUAL — that is ours, not apt's: $(LC_ALL=C comm -12 /tmp/residue.txt /tmp/manual.txt | tr '\n' ' ')"
fi

# apt's own protections, read from apt rather than hard-coded:
#   * APT::NeverAutoRemove — on this system "^firmware-linux.* ^linux-firmware$
#     ^linux-image-[a-z0-9]*$ ^linux-image-[a-z0-9]*-[a-z0-9]*$"
#   * Priority required/important, which apt never auto-removes
apt-config dump 2>/dev/null | sed -n 's/^APT::NeverAutoRemove:: "\(.*\)";$/\1/p' >/tmp/never.txt
# dpkg's own dependency data, read once. apt-cache rdepends was tried first and gave a
# confidently wrong answer: `tr -d ' '` rewrites its header "Reverse Depends:" into
# "ReverseDepends:", the header then survived `sed -n '2,200p'` (apt-cache emits a blank
# first line), and alternatives are printed with a leading "|". Every "kept by something
# pre-existing" came out FALSE and the mechanism had to be invented — it was. dpkg's
# control data has none of those failure modes.
dpkg-query -W -f='${binary:Package}|${Depends}|${Pre-Depends}|${Recommends}|${Suggests}\n' \
	2>/dev/null >/tmp/deps.tsv

n_protected=0
n_kept=0
n_unexplained=0
: >/tmp/unexplained.txt
: >/tmp/classified.txt
: >/tmp/roots.txt
while read -r p; do
	[ -n "$p" ] || continue
	name=${p%%:*}
	prio=$(dpkg-query -W -f='${Priority}' "$name" 2>/dev/null)
	# Both hard and soft edges, because APT::AutoRemove::RecommendsImportant defaults to
	# true and a Recommends is what actually keeps these packages installed.
	keepers=$(
		awk -F'|' -v t="$name" '
			NR==FNR { split($1,a,":"); pre[a[1]]=1; next }
			{ split($1,b,":"); if (!(b[1] in pre)) next
			  for (i=2;i<=5;i++) { n=split($i,parts,",")
				for (j=1;j<=n;j++) { m=split(parts[j],alt,"|")
				  for (k=1;k<=m;k++) { gsub(/^[ \t(<]+|[ \t)]+$/,"",alt[k])
				    split(alt[k],tok," "); split(tok[1],nm,":")
				    if (nm[1]==t) { print b[1]; exit } } } } }
		' /tmp/before-names.txt /tmp/deps.tsv
	)
	if [ "$prio" = required ] || [ "$prio" = important ]; then
		printf '%s apt_protected(priority=%s)\n' "$p" "$prio" >>/tmp/classified.txt
		n_protected=$((n_protected + 1))
	elif printf '%s\n' "$name" | grep -qE -f /tmp/never.txt 2>/dev/null; then
		printf '%s apt_protected(NeverAutoRemove)\n' "$p" >>/tmp/classified.txt
		n_protected=$((n_protected + 1))
	elif [ -n "$keepers" ]; then
		printf '%s kept_by_pre_existing(%s)\n' "$p" "$keepers" >>/tmp/classified.txt
		n_kept=$((n_kept + 1))
	else
		# Who DOES want it? If the answer is another residue package, the residue has roots,
		# and the honest question is whether those roots are justified.
		mate=$(
			awk -F'|' -v t="$name" '
				NR==FNR { split($1,a,":"); pre[a[1]]=1; next }
				{ split($1,b,":"); if (pre[b[1]]) next
				  for (i=2;i<=5;i++) { n=split($i,parts,",")
				    for (j=1;j<=n;j++) { m=split(parts[j],alt,"|")
				      for (k=1;k<=m;k++) { gsub(/^[ \t(<]+|[ \t)]+$/,"",alt[k])
				        split(alt[k],tok," "); split(tok[1],nm,":")
				        if (nm[1]==t) { print b[1]; exit } } } } }
			' /tmp/before-names.txt /tmp/deps.tsv
		)
		printf '%s unexplained(wanted_by=%s)\n' "$p" "${mate:--}" >>/tmp/classified.txt
		printf '%s\n' "$p" >>/tmp/unexplained.txt
		n_unexplained=$((n_unexplained + 1))
	fi
done </tmp/residue.txt

# A residue package wanted by another residue package is only as innocent as the ROOT of that
# chain. Count the roots — residue packages no other residue package wants — and how many of
# those roots are justified. This is the number that decides whether the residue is explainable
# at all, so it is printed on every run rather than argued about.
: >/tmp/roots.txt
while read -r p; do
	[ -n "$p" ] || continue
	mate=$(
		awk -F'|' -v t="${p%%:*}" '
			NR==FNR { split($1,a,":"); pre[a[1]]=1; next }
			{ split($1,b,":"); if (pre[b[1]]) next
			  for (i=2;i<=5;i++) { n=split($i,parts,",")
			    for (j=1;j<=n;j++) { m=split(parts[j],alt,"|")
			      for (k=1;k<=m;k++) { gsub(/^[ \t(<]+|[ \t)]+$/,"",alt[k])
			        split(alt[k],tok," "); split(tok[1],nm,":")
			        if (nm[1]==t) { print b[1]; exit } } } } }
		' /tmp/before-names.txt /tmp/deps.tsv
	)
	[ -z "$mate" ] && printf '%s\n' "$p" >>/tmp/roots.txt
done </tmp/residue.txt
n_roots=$(grep -c . /tmp/roots.txt || true)
n_roots_bad=$(LC_ALL=C comm -12 /tmp/roots.txt /tmp/unexplained.txt | grep -c . || true)
# For each unjustified root, ask apt itself whether it would remove it if asked. If apt says
# yes, the residue is ours. If apt refuses, the refusal is the reason and it is apt's own.
while read -r r; do
	[ -n "$r" ] || continue
	prio=$(dpkg-query -W -f='${Priority}' "${r%%:*}" 2>/dev/null)
	never=$(printf '%s\n' "${r%%:*}" | grep -qE -f /tmp/never.txt 2>/dev/null && echo MATCHES || echo no)
	verdict=$(apt-get -s purge "${r%%:*}" 2>/dev/null | grep -c '^Purg ')
	printf 'ROOT  %s priority=%s never_autoremove=%s apt_would_purge_it=%s\n' "$r" "$prio" "$never" "$verdict"
done </tmp/roots.txt
printf 'RESIDUE %s total=%s default_policy=%s manual=%s apt_protected=%s kept_by_pre_existing=%s unexplained=%s roots=%s unjustified_roots=%s\n' \
	"$profile" "$n_residue" "$n_default_residue" "$n_manual" "$n_protected" "$n_kept" \
	"$n_unexplained" "$n_roots" "$n_roots_bad"
if [ "$n_manual" -eq 0 ]; then
	ok "no residue package is marked manually installed"
else
	bad "$n_manual residue package(s) are marked MANUAL — ours, not apt's: $(LC_ALL=C comm -12 /tmp/residue.txt /tmp/manual.txt | tr '\n' ' ')"
fi
if [ "$n_unexplained" -eq 0 ]; then
	ok "every remaining package is apt-protected or needed by something that was already installed"
else
	# The names go INSIDE the message. Measured: they used to be dumped on the line above,
	# by `head -6 … | tr '\n' ' '`, which leaves no trailing newline — so the dump and the
	# verdict became ONE line and "RESULT fail" was no longer at the start of a line. The
	# gate matches '^RESULT fail', so this failure was invisible to it: four profiles
	# reported unexplained=14 in the same breath as a PASS. An unterminated dump ate the
	# check's own verdict.
	bad "$n_unexplained residue package(s) are neither apt-protected nor needed by a pre-existing package: $(head -6 /tmp/unexplained.txt | tr '\n' ' ')"
fi

# The second half of the filesystem check: everything that appeared, minus everything dpkg
# owns, must be empty. This is what catches a maintainer script that writes a file — the
# mutation proof's /etc/clayos-mutation-marker — and it only works because the "before"
# snapshot is taken before the install rather than after the purge.
snapshot_files >"$tmp_files_after"
# Measured: `dpkg-query -L` lists NOTHING here, with no argument AND with '*' — both gave an
# empty ownership set, so every file the profile installed (5178 of them) looked unowned.
# dpkg's own per-package manifests are the authoritative record of what dpkg owns.
#
# dpkg's bookkeeping files are dpkg's own records OF those manifests, so they are owned too.
# Without this they compare against themselves: 84 of the 90 "unowned" files in the first
# working version of this check were /var/lib/dpkg/info/*.list — the very files the ownership
# set is built from, each claiming to be owned by nobody.
{
	cat /var/lib/dpkg/info/*.list 2>/dev/null
	find /var/lib/dpkg/info /var/lib/dpkg/triggers -type f 2>/dev/null
	printf '%s\n' /var/lib/dpkg/statoverride /var/lib/dpkg/statoverride-old
} | LC_ALL=C sort -u >"$tmp_files_owned"

# Files that dpkg cannot attribute to a manifest, because a postinst creates them at run time
# and never declares them. This list is MEASURED, not accumulated: it was emptied, all four
# profiles were run, and exactly these paths came back. One entry is a directory, matched by
# prefix (the filter below), and it covers the e2scrub unit symlinks e2fsprogs leaves.
#
# Who creates each one, and why it is not a CLAYOS file:
#   /etc/machine-id, /var/lib/systemd/catalog/database  — systemd, at boot and on first run
#   /etc/shadow-, /etc/gshadow-                          — adduser, as backups of the shadow files
#   /var/lib/systemd/deb-systemd-helper-enabled/         — deb-systemd-helper, for any package
#                                                           that ships units (e2fsprogs' e2scrub)
#   /etc/aliases, /etc/mailname                           — exim4-config, which clayos-server
#                                                           Depends on deliberately; see the
#                                                           written reason in its debian/control
#
# EXACT paths, never a pattern: a wildcard such as "/etc/*" would hide the very thing this
# check exists to catch (/etc/clayos-mutation-marker), which is the whole reason the
# postinst-marker mutation proof works.
#
# /etc/inputrc WAS in this list, on the claim that readline-common.postinst writes it. That
# claim was never shown — `dpkg-query -S /etc/inputrc` returns nothing, which only says dpkg
# cannot attribute it — and after the note-9 removals the file no longer appears at all, so
# the entry is withdrawn rather than left resting on an unproven story.
: >"$tmp_files_runtime"
cat <<'RUNTIME' >"$tmp_files_runtime"
/etc/machine-id
/etc/shadow-
/etc/gshadow-
/var/lib/systemd/catalog/database
/var/lib/systemd/deb-systemd-helper-enabled
/etc/aliases
/etc/mailname
RUNTIME
LC_ALL=C sort -u "$tmp_files_before" -o "$tmp_files_before"
LC_ALL=C sort -u "$tmp_files_after" -o "$tmp_files_after"
comm -13 "$tmp_files_before" "$tmp_files_after" >"$tmp_files_new"
# Filter by prefix, not with `grep -x`: a plain whole-line match lets every CHILD of a listed
# directory through, so /var/lib/systemd/deb-systemd-helper-enabled/grub-common.service.dsh-also
# survived the exclusion and the check's result depended on whether that file happened to be
# created in a given run. Measured: the same profile was green once and would have been red
# the next time.
#
# The exclusion list is read in BEGIN, NOT with the `NR==FNR` idiom. Measured: the old form
# was `awk 'NR==FNR{rt[$0]=1; next} {...}' "$tmp_files_runtime" < <(comm ...)` — the runtime
# list is the ONLY file operand and the paths arrive on stdin. POSIX awk does not read stdin
# when any file operand is given, so the second block NEVER RAN AT ALL. Measured both ways:
#     awk 'NR==FNR{...;next}{print}' rt < <(printf x)    -> 0 lines
#     awk 'NR==FNR{...;next}{print}' rt - < <(printf x)  -> prints x
# That is why unowned=0 while /etc/clayos-mutation-marker sat in the input: the filter was
# not filtering, it was discarding everything. BEGIN/getline does not depend on the idiom and
# cannot fail this way.
#
# (An earlier version of this comment blamed mawk for not resetting FNR on a pipe. That was
# wrong, and wrong causes are how the "dependency cycle" story got written in the first
# place. mawk is the awk here — 1.3.4 — and the behaviour above is awk's, not mawk's.)
awk -v rtfile="$tmp_files_runtime" '
	BEGIN { while ((getline line < rtfile) > 0) rt[line]=1 }
	{ hit=0; for (r in rt) if ($0==r || index($0, r "/")==1) { hit=1; break } if (!hit) print }
' < <(comm -23 "$tmp_files_new" "$tmp_files_owned") >"$tmp_files_unowned"
n_new=$(grep -c . "$tmp_files_new" || true)
n_unowned=$(grep -c . "$tmp_files_unowned" || true)
printf 'FILES %s appeared=%s unowned_by_dpkg=%s\n' "$profile" "$n_new" "$n_unowned"
if [ "$n_unowned" -eq 0 ]; then
	ok "every one of the $n_new file(s) that appeared is owned by a package dpkg knows"
else
	echo "--- every file that appeared and that no dpkg manifest claims ---"
	cat "$tmp_files_unowned"
	echo "--- end of list ---"
	# The FILES go IN the failing line, not only into the dump above. Supervisor note 5 asks
	# for the proof log to show the failing line naming /etc/clayos-mutation-marker, and the
	# gate quotes this line as the check's detail — a dump nobody reads would not be that.
	bad "$n_unowned file(s) appeared and belong to no package: $(head -3 "$tmp_files_unowned" | tr '\n' ' ')"
fi

printf 'DONE %s fail=%s\n' "$profile" "$fail"
exit $((fail > 0))