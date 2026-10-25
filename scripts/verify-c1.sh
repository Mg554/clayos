#!/usr/bin/env bash
# verify-c1.sh — the CLAYOS C1 gate: the meta-packages.
#
#   scripts/verify-c1.sh
#
# Six checks. Each can fail on its own, and each names what fixes it. Everything runs
# against a CLEAN CLONE in a temporary directory, so nothing that exists only uncommitted
# can pass it — including the .deb files a previous build left in packages/.
#
#   C1.1  working tree clean, and all four packages build with dpkg-buildpackage from the
#         clean clone (so a .deb lying around in the tree is never mistaken for a build)
#   C1.2  every package name in every Depends/Recommends exists in the trixie index — a
#         name that does not resolve is a FAIL, not a warning and not a guess
#   C1.3  lintian: zero errors AND zero warnings; every override carries a written reason
#   C1.4  each profile installs into a fresh debian:trixie container with every dependency
#         resolved from the real archive, and its size is measured
#   C1.5  removing a profile leaves no clayos-* package, no clayos-* file, nothing apt can
#         still remove, and nothing that apt could have removed
#   C1.6  docker safety — the C0.6 block, copied verbatim and deliberately not re-derived
#
# ---------------------------------------------------------------------------
# DOCKER SAFETY — see C0's README-level notes. In short: only clayos-* containers, always
# --rm, --memory 4g --cpus 2, never -p, no prune, and nothing of the user's own is touched.
# The C0.6 block at the end of this file is a VERBATIM COPY of verify-c0.sh's. It is a copy
# rather than a call or a shared library on purpose: if C1 called into C0's gate, a change
# to C0 could silently loosen C1's safety, and a shared file could be edited in a way that
# weakens both at once. Duplication that is checked by the supervisor's eye beats a shared
# dependency that is checked by nobody. Keep the two blocks identical.
#
# EXIT STATUS: 0 if every check passed, 1 if any failed.
set -uo pipefail
export LC_ALL=C

PROG=${0##*/}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root" || exit 1

host_uid=$(id -u)
pass=0
fail=0
failed=()
report() { # name rc detail
	if [ "$2" -eq 0 ]; then
		printf 'PASS  %-40s %s\n' "$1" "$3"
		pass=$((pass + 1))
	else
		printf 'FAIL  %-40s %s\n' "$1" "$3"
		failed+=("$1")
		fail=$((fail + 1))
	fi
}
rule() { printf '\n--- %s %s\n' "$*" "$(printf '%.0s-' $(seq 1 $((68 - ${#1}))))"; }

PROFILES="clayos-base clayos-desktop clayos-server clayos-learn"
# THE C2 CONFIGURATION PACKAGE IS ONE OF OURS TOO, and clayos-desktop depends on it, so
# this gate has to build it and has to know its name. Measured, at the C2 head: the gate
# failed five checks with
#     C1.2 names resolve in trixie :: 98 names checked against the real index, 1 missing
#     C1.4 install clayos-desktop :: RESULT fail no .deb for clayos-desktop-config
# because "clayos-desktop-config" is a clayos-* name that is not in the profile list, and
# because the .deb it needs was never built. It is not a PROFILE - it is not installed and
# removed on its own here - but it is a package of this project.
#
# THE SAME IS TRUE OF clayos-learn-hub, since L1: clayos-learn DEPENDS on it, so the
# install of clayos-learn cannot resolve without it, and a package that is not built is a
# package that cannot be installed. It is not a PROFILE either: it is a program, and the
# profile pulls it in.
#
# AND OF clayos-family, since L2: clayos-learn DEPENDS on it, for the same reason. It is
# a program too, with files and dependencies of its own.
# AND OF clayos-learn-apps, since L3: clayos-learn DEPENDS on it, for the same reason.
OUR_PACKAGES="$PROFILES clayos-desktop-config clayos-learn-hub clayos-family clayos-learn-apps"
# EVERY PACKAGE OF OURS IS LINTED, not only the four profiles. clayos-learn-hub was
# added to the lint list with L1: a new package that nobody lints is a new package whose
# lintian errors nobody sees.
LINT_PACKAGES="$OUR_PACKAGES"

command -v docker >/dev/null 2>&1 || {
	printf '%s: docker is required\n' "$PROG" >&2
	exit 1
}
command -v git >/dev/null 2>&1 || {
	printf '%s: git is required\n' "$PROG" >&2
	exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-c1-gate.XXXXXX") || exit 1
# The names of containers THIS gate started, filled in as the install tests run. Nothing else
# is ever touched, and nothing is matched by pattern: cleanup uses the exact names constructed
# here, each of which carries this run's PID.
gate_containers=()
# shellcheck disable=SC2317
# SC2317 is a false positive here for the same reason as in verify-c0.sh: shellcheck cannot
# see that cleanup is invoked by `trap cleanup EXIT INT TERM`.
#
# cleanup EXITS, and it exits with the status it was handed — both parts matter.
#
# Measured, twice, the hard way:
#   * a version that only deleted the tree, and did not exit, let an interrupted script carry
#     on reading logs from a directory that no longer existed, reporting a cascade of
#     meaningless failures. An interruption turned into a plausible-looking failure list.
#   * the first fix then used trap-cleanup-0-EXIT, which is worse in the other direction: an
#     EXIT trap REPLACES the exit status, so the gate printed "C1 gate FAIL ... 4 failed"
#     and then exited 0. A gate that reports failure and exits 0 is a gate a pipeline
#     accepts. It was caught only because the mutation-proof harness asserts on the exit code
#     as well as on the failed list, which is the only reason that harness checks twice.
#     trap-cleanup-DOLLAR-EXIT preserves whatever status the script was exiting with.
cleanup() {
	local rc=${1:-0} c
	# Remove what THIS gate started, by name, before removing the temp tree.
	#
	# Measured, and it is why this is here: interrupting the gate while `docker run --rm` was
	# in flight left a clayos-c1-* container running. Killing the CLI stops it from forwarding
	# the stop to the container, and --rm only removes a container that exits — so the gate
	# was leaving its own debris on the user's server. An interrupted gate is exactly when
	# cleanup matters most.
	#
	# The case pattern IS the guard, and it is on the same line as the removal deliberately:
	# the static check at the end of this file requires every container removal to name a
	# clayos-* container ON THE LINE THAT REMOVES IT, because an ID or a bare variable is
	# indistinguishable from the user's containers to anyone reading `ps` (note C1-4).
	for c in ${gate_containers[@]+"${gate_containers[@]}"}; do
		case $c in
		clayos-c1-*-$$) docker rm -f "$c" >/dev/null 2>&1 || : ;;
		esac
	done
	chmod -R u+rwX "$tmp" 2>/dev/null
	rm -rf "$tmp"
	exit "$rc"
}
trap 'cleanup $?' EXIT
# One code per signal, and they are the conventional 128+signal values, so a
# caller can tell an interruption from a failure: 129 SIGHUP, 130 SIGINT
# (which is what Ctrl-C sends), 143 SIGTERM.
trap 'cleanup 129' HUP
trap 'cleanup 130' INT
trap 'cleanup 143' TERM
clone="$tmp/clone"
# THE BUILD IMAGE IS BUILT FROM THE CLONE'S OWN build-env/Dockerfile, AND IT IS TAGGED
# BY THAT DOCKERFILE'S HASH.
#
# Measured: the gate defaulted to the image TAG "clayos-build-env:c0" - an image built
# before C2 changed the Dockerfile - so the gate was NOT using the build environment the
# commit describes. The C2 configuration package's build dependency (config-package-dev,
# which the Dockerfile installs) was simply not in the image, and the gate failed five
# checks with "no .deb for clayos-desktop-config".
#
# The tag is the hash of the Dockerfile: an unchanged Dockerfile reuses the cached image,
# and a changed one CANNOT be skipped by a stale tag. CLAYOS_GATE_IMAGE may still
# override it, and the detail line says which image was used and where it came from.
image=""

printf '%s — CLAYOS C1 gate\n' "$PROG"
printf 'repository %s\n' "$project_root"
printf 'clean clone %s\n' "$clone"
printf 'temp dir    %s (removed on exit)\n' "$tmp"

# --- the host snapshot, before anything is built ---------------------------------
# Container identity is ID + Name + State, and State rather than Status on purpose:
# "Up 30 hours (healthy)" drifts by itself and would fail a correct gate on the hour.
snapshot() { # file
	{
		printf '## containers\n'
		docker ps -a --no-trunc --format '{{.ID}} {{.Names}} {{.State}}' |
			awk '$2 !~ /^clayos-/ {print}' | LC_ALL=C sort
		printf '## images\n'
		docker images --no-trunc --format '{{.ID}} {{.Repository}} {{.Tag}}' |
			awk '$2 !~ /^clayos-/ {print}' | LC_ALL=C sort
		printf '## volumes\n'
		docker volume ls --format '{{.Name}}' | grep -v '^clayos-' | LC_ALL=C sort
		printf '## networks\n'
		docker network ls --format '{{.Name}}' | grep -v '^clayos-' | LC_ALL=C sort
	} >"$1" 2>&1
}
snap_count() { # file section
	awk -v want="## $2" '
		$0 == want { on = 1; next }
		/^## / { on = 0 }
		on && NF { n++ }
		END { print n + 0 }
	' "$1"
}
snap_running() { # file
	awk '/^## containers/{on=1; next} /^## /{on=0} on && $3=="running"{n++} END{print n+0}' "$1"
}
before="$tmp/docker-before.txt"
after="$tmp/docker-after.txt"
snapshot "$before"
rule "host state before"
printf 'containers %s (%s running) | images %s | volumes %s | networks %s   [all excluding clayos-*]\n' \
	"$(snap_count "$before" containers)" "$(snap_running "$before")" \
	"$(snap_count "$before" images)" "$(snap_count "$before" volumes)" \
	"$(snap_count "$before" networks)"

# --- C1.1 clean tree and build ---------------------------------------------------
rule "C1.1"
dirty=$(git status --porcelain)
untracked=$(git ls-files --others --exclude-standard)
if [ -n "$dirty" ]; then
	rc=1
	detail="$(printf '%s\n' "$dirty" | wc -l) changed path(s); the gate builds a clean clone, so an uncommitted change is invisible to it"
else
	rc=0
	detail="working tree clean at $(git rev-parse --short HEAD)"
fi
if [ -n "$untracked" ]; then
	rc=1
	detail="$detail; UNTRACKED: $(printf '%s' "$untracked" | tr '\n' ' ')"
fi
# A .deb sitting in packages/ must never be mistaken for a build. It is gitignored, so it
# does not make the tree dirty — which is exactly why it is called out here.
stray_debs=$(find "$project_root/packages" -name '*.deb' 2>/dev/null | wc -l)
if [ "$stray_debs" -gt 0 ]; then
	detail="$detail ($stray_debs stale .deb in packages/ — ignored by git, and NOT used by this gate: it builds from the clone)"
fi
report "C1.1 clean committed tree" "$rc" "$detail"

if git clone --quiet --no-hardlinks "$project_root" "$clone" >"$tmp/clone.log" 2>&1; then
	report "C1.1 clean clone" 0 "cloned $(git -C "$clone" rev-parse --short HEAD) into a temp dir, no hardlinks"
else
	report "C1.1 clean clone" 1 "git clone failed: $(tail -2 "$tmp/clone.log" | tr '\n' ' ')"
fi

# The base image digest is read from build-env/Dockerfile rather than repeated here, so
# there is one source of truth and a changed pin fails this gate instead of drifting.
base_digest=$(sed -n 's|^FROM debian:trixie@\(sha256:[0-9a-f]*\)|\1|p' "$clone/build-env/Dockerfile" 2>/dev/null | head -1)
if [ -z "$base_digest" ]; then
	report "C1.1 base digest" 1 "cannot read 'FROM debian:trixie@sha256:...' from build-env/Dockerfile"
	base_digest="sha256:0000000000000000000000000000000000000000000000000000000000000000"
else
	report "C1.1 base digest" 0 "$base_digest (read from build-env/Dockerfile, not repeated here)"
fi

# THE IMAGE, from the clone's Dockerfile, tagged by its hash.
dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
image=${CLAYOS_GATE_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
if [ -n "${CLAYOS_GATE_IMAGE:-}" ]; then
	image_source="the caller's CLAYOS_GATE_IMAGE ($image)"
else
	image_source="the clone's build-env/Dockerfile, sha256 ${dockerfile_sha} (the tag is the hash, so a changed Dockerfile cannot be skipped by a stale tag)"
fi
if docker build --quiet --file "$clone/build-env/Dockerfile" --tag "$image" "$clone" >"$tmp/build-image.log" 2>&1; then
	report "C1.1 build image" 0 "built $image from $image_source"
else
	report "C1.1 build image" 1 "docker build failed; last line: $(tail -3 "$tmp/build-image.log" | tr '\n' ' ')"
fi

env_run() {
	"$clone/scripts/in-build-env.sh" --repo "$clone" --image "$image" "$@"
}

# Build all four from the clone, and the C2 configuration package too - clayos-desktop
# DEPENDS on it, and a dependency that is not built cannot be installed. Inside the CLEAN
# CLONE, so a .deb from the working tree cannot be picked up even if one exists.
for p in $OUR_PACKAGES; do
#	--root --net-admin needed since 92595fe (Oct 23): clayos-family's build-time
#	unit test test_nft_ruleset.py runs `nft -c`, which needs the NET_ADMIN
#	capability AND root (a non-root uid holding the same capability still
#	measures EPERM on the netlink, repro'd here). verify-l3 already granted
#	both for its own full-package build; C1 must too. --root's own EXIT trap
#	chowns the build's output back to the host user (C1.6 stays green).
# shellcheck disable=SC2016
	if env_run --root --net-admin -- bash -c "cd /clayos/packages/$p && dpkg-buildpackage -us -uc -b" >"$tmp/build-$p.log" 2>&1; then
		report "C1.1 build $p" 0 "dpkg-buildpackage produced $(find "$clone/packages" -maxdepth 1 -name "${p}_*.deb" | wc -l) .deb"
	else
		report "C1.1 build $p" 1 "build failed: $(grep -E '^dpkg-buildpackage: error|error:' "$tmp/build-$p.log" | tail -1 | cut -c1-110)"
	fi
done

# --- C1.2 every package name exists ----------------------------------------------
rule "C1.2"
# Collect every name from every Depends and Recommends, strip versions and alternatives,
# drop ${misc:Depends}. The gate asserts each one resolves in trixie with all four
# components enabled — which is what ADR 0002 says CLAYOS enables.
#
# The field is read with awk, not a `sed` range. Two measured reasons:
#   * `sed -n '/^Depends:/,/^[A-Z]/p'` does not stop at the comment block after the field —
#     a comment line starts with '#', not with an upper-case letter — so it ran on and
#     reported "MISSING \"hardened", "MISSING C2", 185 names that were never dependencies
#     of anything;
#   * a first awk attempt ended the field only on `^[A-Za-z-]+:`, which a comment line does
#     not match either, so it still walked into the prose and reported 176 missing names
#     including "unsatisfiable", "uses" and "—".
# The rule that actually holds is deb822's own: a field continues only while the following
# lines begin with whitespace. A comment line and a blank line both end it.
: >"$tmp/deps.txt"
for p in $PROFILES; do
	awk '
		function emit(s) {
			gsub(/\([^)]*\)/, "", s)          # drop version constraints
			gsub(/\[[^]]*\]/, "", s)
			gsub(/\$\{[^}]*\}/, "", s)        # drop ${misc:Depends}
			n = split(s, parts, /[ \t,]+/)
			for (i = 1; i <= n; i++)
				if (parts[i] != "") print parts[i]
		}
		/^[ \t]*#/ { next }                  # a comment is never part of a field
		/^Depends:/ || /^Recommends:/ {
			in_field = 1
			line = $0
			sub(/^[A-Za-z-]+:[ \t]*/, "", line)
			emit(line)
			next
		}
		/^[ \t]/ { if (in_field) emit($0); next }
		{ in_field = 0 }                    # blank line or new field: paragraph ends
	' "$clone/packages/$p/debian/control" >>"$tmp/deps.txt"
done
LC_ALL=C sort -u "$tmp/deps.txt" -o "$tmp/deps.txt"
n_deps=$(grep -c . "$tmp/deps.txt")
printf 'checking %s distinct package name(s) from the four control files\n' "$n_deps"
cp "$tmp/deps.txt" "$clone/.c1-deps.txt"
# PROFILES is passed in rather than hard-coded in the container script, and clayos-* names
# are resolved against it: they are OURS, not Debian's. Looking them up in the trixie index
# reports them missing, which is true and useless; what matters is that clayos-desktop's
# dependency on "clayos-deskop" (a typo) fails here rather than on a user's machine.
# shellcheck disable=SC2086
printf '%s\n' $OUR_PACKAGES >"$clone/.c1-profiles.txt"
# The single quotes are deliberate and are the point: $n, $profiles and $missing must be
# expanded INSIDE the container, not here. Single quotes are how that is said, so the warning
# suggesting double quotes is exactly backwards for this line.
# shellcheck disable=SC2016
if env_run --root -- bash -c '
	printf "Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie trixie-updates\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n" >/etc/apt/sources.list.d/c1.sources
	rm -f /etc/apt/sources.list.d/debian.sources
	apt-get update -qq >/dev/null 2>&1
	profiles=$(tr "\n" " " < /clayos/.c1-profiles.txt)
	missing=0
	while read -r n; do
		case $n in
		clayos-*)
			case " $profiles " in
			*" $n "*) ;;
			*) echo "MISSING $n (not one of our profiles: $profiles)"; missing=$((missing+1)) ;;
			esac
			continue
			;;
		esac
		c=$(apt-cache policy "$n" 2>/dev/null | sed -n "s/^  Candidate: //p")
		# An empty Candidate line and "(none)" are BOTH failures, and the difference
		# matters. Measured by the mutation proof: an empty line means apt has never heard
		# of the name, while a candidate of "(none)" means the name IS known to the archive
		# but has no installation candidate in the components enabled here —
		# firmware-ralink is exactly that case. A check that only tests for an empty line
		# therefore passes a package that cannot be installed, which is the one thing this
		# check exists to prevent. (Double quotes, not single, because this whole script is
		# inside a single-quoted bash -c argument and must not contain a bare quote.)
		case "$c" in
		"" | "(none)") echo "MISSING $n (candidate=${c:-no such package})"; missing=$((missing + 1)) ;;
		esac
	done < /clayos/.c1-deps.txt
	echo "MISSING_COUNT $missing"
	exit 0' >"$tmp/names.log" 2>&1; then
	missing_n=$(sed -n 's/^MISSING_COUNT //p' "$tmp/names.log" | head -1)
	grep '^MISSING ' "$tmp/names.log" | head -10
	report "C1.2 names resolve in trixie" "$([ "${missing_n:-1}" = 0 ] && printf 0 || printf 1)" \
		"$n_deps names checked against the real index (clayos-* against our own profile list), ${missing_n:-?} missing"
else
	report "C1.2 names resolve in trixie" 1 "the name check itself failed to run"
fi
rm -f "$clone/.c1-deps.txt" "$clone/.c1-profiles.txt"

# --- C1.3 lintian ----------------------------------------------------------------
rule "C1.3"
for p in $LINT_PACKAGES; do
	deb=$(find "$clone/packages" -maxdepth 1 -name "${p}_*.deb" | head -1)
	if [ -z "$deb" ]; then
		report "C1.3 lintian $p" 1 "no .deb to lint (C1.1 failed)"
		continue
	fi
	# Count lintian TAGS, never the file's emptiness. Measured: in-build-env.sh writes its
	# own banner line ("in-build-env.sh: lintian … in clayos-build-xxxx") to stderr, which
	# lands in this log, so `[ -s logfile ]` was true for a perfectly clean package and the
	# gate reported "0 tag(s): " as a FAILURE. A gate that fails on its own noise is a gate
	# nobody trusts.
	if env_run -- lintian --tag-display-limit 0 "/clayos/packages/${deb##*/}" >"$tmp/lintian-$p.log" 2>&1; then
		tags=$(grep -cE '^[EW]: ' "$tmp/lintian-$p.log" || true)
		if [ "$tags" -eq 0 ]; then
			report "C1.3 lintian $p" 0 "0 errors, 0 warnings"
		else
			report "C1.3 lintian $p" 1 "$tags tag(s): $(grep -m1 -E '^[EW]: ' "$tmp/lintian-$p.log" | cut -c1-100)"
		fi
	else
		report "C1.3 lintian $p" 1 "lintian exited nonzero: $(grep -m1 -E '^[EW]: ' "$tmp/lintian-$p.log" | cut -c1-100)"
	fi
done

# An override without a written reason is a weakened gate, so every override file has to
# carry at least one comment line per tag line. A package with no override file is fine —
# C1.3 already proved it is lintian-clean, so there is nothing to justify.
for p in $LINT_PACKAGES; do
	f="$clone/packages/$p/debian/$p.lintian-overrides"
	if [ ! -f "$f" ]; then
		report "C1.3 override reason $p" 0 "no override file; lintian is clean, so nothing needs justifying"
		continue
	fi
	tags=$(grep -cvE '^\s*(#|$)' "$f")
	notes=$(grep -cE '^\s*#' "$f")
	if [ "$tags" -gt 0 ] && [ "$notes" -lt "$tags" ]; then
		report "C1.3 override reason $p" 1 "$tags override(s) but only $notes comment line(s): every override needs a written reason"
	else
		report "C1.3 override reason $p" 0 "$tags override(s), $notes lines of reason"
	fi
done

# --- the closure unit test, before the install loop -------------------------------
# A test nothing runs is a test that will rot in green: c1-closure-test.sh existed and was
# correct, and verify-c1.sh never called it, so any later edit to the closure would have
# shipped without complaint. This check is what makes it part of the gate.
#
# It runs from the CLEAN CLONE, like every other check, and it needs no container and takes
# under a second. It FAILS on a non-zero exit AND on fewer than four PASS lines: a test that
# silently runs nothing is a pass-shaped failure, and `grep -c` on empty output is 0.
rule "C1.5"
closure_out=$("$clone/scripts/c1-closure-test.sh" 2>&1) && closure_rc=0 || closure_rc=$?
closure_passes=$(printf '%s\n' "$closure_out" | grep -c '^PASS ' || true)
if [ "$closure_rc" -eq 0 ] && [ "$closure_passes" -ge 4 ]; then
	report "C1.5 closure unit test" 0 \
		"$closure_passes synthetic graph(s) checked, including a cycle with no seed; a self-justifying group cannot satisfy the residue rule"
else
	printf '%s\n' "$closure_out" | grep '^FAIL' | head -5
	report "C1.5 closure unit test" 1 \
		"closure test rc=$closure_rc with $closure_passes PASS line(s), needs at least 4: $(printf '%s\n' "$closure_out" | grep -m1 '^FAIL' | cut -c1-100)"
fi

# --- C1.4 and C1.5 install then remove, in a fresh debian:trixie container ---------
rule "C1.4 / C1.5"
for p in $PROFILES; do
	deb=$(find "$clone/packages" -maxdepth 1 -name "${p}_*.deb" | head -1)
	if [ -z "$deb" ]; then
		report "C1.4 install $p" 1 "no .deb (C1.1 failed)"
		report "C1.5 remove $p" 1 "skipped: nothing installed"
		continue
	fi
	# A FRESH debian:trixie container, not the build image. Named clayos-*, always --rm,
	# 4g/2cpu, no -p, and the clone's packages directory mounted read-only.
	own_container="clayos-c1-$p-$$"
	gate_containers+=("$own_container")
	if docker run --rm \
		--name "$own_container" \
		--memory 4g --cpus 2 \
		--volume "$clone/packages:/clayos-packages:ro" \
		--volume "$clone/scripts/c1-install-check.sh:/check.sh:ro" \
		"debian:trixie@$base_digest" \
		bash /check.sh "$p" >"$tmp/install-$p.log" 2>&1; then
		rc_run=0
	else
		rc_run=1
	fi
	size=$(grep -m1 '^SIZE ' "$tmp/install-$p.log" 2>/dev/null || true)
	residue=$(grep -m1 '^RESIDUE ' "$tmp/install-$p.log" 2>/dev/null || true)
	# Judge the INSTALL on the install's own evidence, never on the check script's exit code.
	# Measured: rc_run is the whole script's status, so a failure three checks later — the
	# residue, or the filesystem — was reported as "C1.4 install <profile>" with an EMPTY
	# detail, because there was no install failure to quote. An install check that fails for
	# a reason it cannot name is worse than no install check. The script exits 1 immediately
	# after an install failure, so "a SIZE line exists AND apt-get install exited 0" is the
	# install's own verdict.
	if [ -n "$size" ] && grep -q '^RESULT ok   apt-get install exited 0' "$tmp/install-$p.log" 2>/dev/null; then
		report "C1.4 install $p" 0 "${size#SIZE }"
	else
		# Quote the reason the INSTALL stopped, which is not always apt: an unresolvable
		# dependency fails in the chain-resolution step, before apt is ever run, so grepping for
		# "apt-get install" alone leaves the detail empty. Measured: the C14-install proof
		# failed C1.4 correctly and said nothing about why. The first RESULT fail before any
		# SIZE or DONE line is the install's own verdict; a failure after SIZE belongs to
		# C1.5 and must not be reported here.
		report "C1.4 install $p" 1 \
			"$(awk '/^(SIZE|DONE)/ { exit } /^RESULT fail/ { print; exit }' "$tmp/install-$p.log" 2>/dev/null | cut -c1-110)$(grep -m1 '^E:' "$tmp/install-$p.log" 2>/dev/null | cut -c1-90)"
	fi
	if grep -q '^RESULT fail' "$tmp/install-$p.log" 2>/dev/null; then
		report "C1.5 remove $p" 1 \
			"$(grep '^RESULT fail' "$tmp/install-$p.log" | grep -v 'does not install from the real' | head -1 | cut -c1-110)"
	elif [ -n "$residue" ]; then
		report "C1.5 remove $p" 0 "${residue#RESIDUE }"
	else
		# No RESIDUE line AND no RESULT fail line: the check script died before it could say
		# anything (an unbound variable, a truncated container). Its exit status is the only
		# evidence left, so keep it rather than reporting an unexplained pass-shaped failure.
		report "C1.5 remove $p" 1 "the check script exited $rc_run without reporting a RESIDUE line, so the uninstall path was never measured"
	fi
done

# --- C1.6 docker safety (verbatim copy of verify-c0.sh's C0.6 block) ---------------
rule "C1.6"
snapshot "$after"
diff_out=$(diff "$before" "$after" 2>&1)
if [ -z "$diff_out" ]; then
	rc=0
	safety_detail="containers, images, volumes and networks identical before and after ($(grep -c '^[^#]' "$before") entries compared)"
else
	rc=1
	safety_detail="THE HOST CHANGED during the gate: $(printf '%s' "$diff_out" | grep -c '^[<>]') difference(s)"
	printf '%s\n' "$diff_out" | head -20
fi
report "C1.6 host state unchanged" "$rc" "$safety_detail"

not_running=0
while read -r cid cname cstate; do
	case $cid in
	'#'*) continue ;;
	esac
	if [ "$cstate" = running ]; then
		now=$(docker inspect --format '{{.State.Running}}' "$cname" 2>/dev/null || printf 'missing')
		[ "$now" = true ] || {
			not_running=$((not_running + 1))
			printf '      NOT RUNNING ANY MORE: %s (%s)\n' "$cname" "$cid"
		}
	fi
done <"$before"
report "C1.6 live containers still up" "$([ "$not_running" -eq 0 ] && printf 0 || printf 1)" \
	"$not_running of $(snap_running "$before") running container(s) disturbed"

leftover=$(docker ps -a --filter 'name=^clayos-' --format '{{.Names}}' 2>/dev/null | wc -l)
report "C1.6 no clayos-* container left" "$([ "$leftover" -eq 0 ] && printf 0 || printf 1)" \
	"$leftover clayos-* container(s) still exist; every build container is --rm"

if [ -d "$clone" ]; then
	n_foreign=$(find "$clone" ! -uid "$host_uid" 2>/dev/null | wc -l)
	report "C1.6 files belong to host user" "$([ "$n_foreign" -eq 0 ] && printf 0 || printf 1)" \
		"$n_foreign path(s) in the clone not owned by uid $host_uid"
else
	report "C1.6 files belong to host user" 1 "skipped: no clone to inspect"
fi

forbidden='docker[[:space:]]+(system|image|volume|network|container)[[:space:]]+prune
docker[[:space:]]+(rm|rmi|stop|kill|restart|pause|unpause)[[:space:]]+[a-zA-Z0-9]
docker[[:space:]]+compose[[:space:]]+(down|rm|kill|stop|pull|build|up)
docker[[:space:]]+container[[:space:]]+(rm|stop|kill|prune|exec)
docker[[:space:]]+(exec|attach|logs)[[:space:]]+[a-zA-Z0-9]'
scan_tree=$clone
[ -d "$clone" ] || scan_tree=$project_root
violations=$(grep -rnE "$forbidden" --include='*.sh' "$scan_tree" 2>/dev/null || true)
publish_violations=$(
	grep -rnE 'docker[[:space:]]+run' --include='*.sh' "$scan_tree" 2>/dev/null |
		grep -E -- '-{1,2}publish|[[:space:]]-p[[:space:]]' || true
)
if [ -n "$violations" ] || [ -n "$publish_violations" ]; then
	rc=1
	[ -n "$violations" ] && printf '%s\n' "$violations"
	[ -n "$publish_violations" ] && printf '%s\n' "$publish_violations"
	detail="a script contains a forbidden docker command (see above)"
else
	rc=0
	detail="no prune, no container removal, no compose down, no exec, no port publishing, in any committed script"
fi
report "C1.6 no forbidden docker command" "$rc" "$detail"

# Supervisor note C1-4: a container removal that passes an ID, or a variable with nothing to
# prove what it holds, cannot be told apart from the user's containers by anyone reading the
# process list — and the C1 gate had exactly this shape during an interruption. The rule is
# deliberately simple so it cannot be argued with: every docker rm/rmi/stop/kill/restart in any
# script must name a clayos-* container ON THE SAME LINE. This pattern cannot match its own
# source, because it is written with [[:space:]]+.
unsafe_removals=$(
	grep -rnE 'docker[[:space:]]+(rm|rmi|stop|kill|restart|pause|unpause)[[:space:]]' \
		--include='*.sh' "$scan_tree" 2>/dev/null |
		# Test the COMMAND, never the whole grep line. Measured: this was `grep -v 'clayos-'`
		# applied to grep's "path:lineno:text" output — and the gate scans a clone inside
		# /tmp/clayos-c1-gate.XXXXXX/clone, so the PATH of every line contains "clayos-",
		# every real match was discarded, and the check could not fail. It had never been
		# enforced: the mutation that exposed it removes a container by its ID, in a file
		# the gate never executes. Strip the "path:lineno:" prefix and test what is left,
		# which is the only thing this rule is about. The wording of this comment matters
		# too: spelled out as a command, it would match the pattern below and the gate
		# would fail on its own source — which is the same mistake as the one it fixes.
		awk '{ line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /clayos-/) print }'
)
if [ -n "$unsafe_removals" ]; then
	rc=1
	printf '%s\n' "$unsafe_removals"
	detail="a container removal does not name a clayos-* container on the line that does it"
else
	rc=0
	detail="every container removal names its clayos-* target where the command is"
fi
report "C1.6 container removal by name" "$rc" "$detail"

# --- result ----------------------------------------------------------------------
rule "result"
for name in "${failed[@]+"${failed[@]}"}"; do
	printf 'FAILED: %s\n' "$name"
done
printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then
	printf '\nC1 gate PASS. The four meta-packages build, lint clean, install from the real\n'
	printf 'trixie archive, and uninstall without leaving a clayos-* package or file behind.\n'
	printf 'Still true and still false: no profile is configured, nothing is served, and the\n'
	printf 'apt repository that will serve these to users does not exist yet (C4).\n'
	exit 0
fi
printf '\nC1 gate FAIL. A gate is never weakened to pass; fix the cause.\n'
exit 1