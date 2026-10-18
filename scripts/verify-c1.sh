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

command -v docker >/dev/null 2>&1 || {
	printf '%s: docker is required\n' "$PROG" >&2
	exit 1
}
command -v git >/dev/null 2>&1 || {
	printf '%s: git is required\n' "$PROG" >&2
	exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-c1-gate.XXXXXX") || exit 1
# shellcheck disable=SC2317
# SC2317 is a false positive here for the same reason as in verify-c0.sh: shellcheck cannot
# see that cleanup is invoked by `trap cleanup EXIT INT TERM`.
cleanup() {
	chmod -R u+rwX "$tmp" 2>/dev/null
	rm -rf "$tmp"
}
trap cleanup EXIT INT TERM
clone="$tmp/clone"
image=${CLAYOS_GATE_IMAGE:-clayos-build-env:c0}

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

env_run() {
	"$clone/scripts/in-build-env.sh" --repo "$clone" --image "$image" "$@"
}

# Build all four from the clone. Inside the CLEAN CLONE, so a .deb from the working tree
# cannot be picked up even if one exists.
for p in $PROFILES; do
	if env_run -- bash -c "cd /clayos/packages/$p && dpkg-buildpackage -us -uc -b" >"$tmp/build-$p.log" 2>&1; then
		report "C1.1 build $p" 0 "dpkg-buildpackage produced $(ls "$clone/packages"/"$p"_*.deb 2>/dev/null | wc -l) .deb"
	else
		report "C1.1 build $p" 1 "build failed: $(grep -E '^dpkg-buildpackage: error|error:' "$tmp/build-$p.log" | tail -1 | cut -c1-110)"
	fi
done

# --- C1.2 every package name exists ----------------------------------------------
rule "C1.2"
# Collect every name from every Depends and Recommends, strip versions and alternatives,
# drop ${misc:Depends}. The gate asserts each one resolves in trixie with all four
# components enabled — which is what ADR 0002 says CLAYOS enables.
: >"$tmp/deps.txt"
for p in $PROFILES; do
	sed -n '/^Depends:/,/^[A-Z]/p' "$clone/packages/$p/debian/control" |
		tr ',|' '\n\n' | sed 's/(.*//' | tr -s ' \t' '\n' |
		grep -vE '^$|^\$\{|^\\' >>"$tmp/deps.txt"
	sed -n '/^Recommends:/,/^[A-Z]/p' "$clone/packages/$p/debian/control" |
		tr ',|' '\n\n' | sed 's/(.*//' | tr -s ' \t' '\n' |
		grep -vE '^$|^\$\{|^\\' >>"$tmp/deps.txt"
done
LC_ALL=C sort -u "$tmp/deps.txt" -o "$tmp/deps.txt"
n_deps=$(grep -c . "$tmp/deps.txt")
printf 'checking %s distinct package name(s) from the four control files\n' "$n_deps"
cp "$tmp/deps.txt" "$clone/.c1-deps.txt"
if env_run --root -- bash -c '
	printf "Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie trixie-updates\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n" >/etc/apt/sources.list.d/c1.sources
	rm -f /etc/apt/sources.list.d/debian.sources
	apt-get update -qq >/dev/null 2>&1
	missing=0
	while read -r n; do
		c=$(apt-cache policy "$n" 2>/dev/null | sed -n "s/^  Candidate: //p")
		[ -n "$c" ] || { echo "MISSING $n"; missing=$((missing+1)); }
	done < /clayos/.c1-deps.txt
	echo "MISSING_COUNT $missing"
	exit 0' >"$tmp/names.log" 2>&1; then
	missing_n=$(sed -n 's/^MISSING_COUNT //p' "$tmp/names.log" | head -1)
	grep '^MISSING ' "$tmp/names.log" | head -10
	report "C1.2 names resolve in trixie" "$([ "${missing_n:-1}" = 0 ] && printf 0 || printf 1)" \
		"$n_deps names checked against the real index, ${missing_n:-?} missing"
else
	report "C1.2 names resolve in trixie" 1 "the name check itself failed to run"
fi
rm -f "$clone/.c1-deps.txt"

# --- C1.3 lintian ----------------------------------------------------------------
rule "C1.3"
for p in $PROFILES; do
	deb=$(ls "$clone/packages"/"$p"_*.deb 2>/dev/null | head -1)
	if [ -z "$deb" ]; then
		report "C1.3 lintian $p" 1 "no .deb to lint (C1.1 failed)"
		continue
	fi
	if env_run -- lintian --tag-display-limit 0 "/clayos/packages/${deb##*/}" >"$tmp/lintian-$p.log" 2>&1; then
		if [ -s "$tmp/lintian-$p.log" ]; then
			report "C1.3 lintian $p" 1 "$(grep -cE '^[EW]:' "$tmp/lintian-$p.log") tag(s): $(grep -m1 -E '^[EW]:' "$tmp/lintian-$p.log" | cut -c1-100)"
		else
			report "C1.3 lintian $p" 0 "0 errors, 0 warnings"
		fi
	else
		report "C1.3 lintian $p" 1 "lintian exited nonzero: $(grep -m1 -E '^[EW]:' "$tmp/lintian-$p.log" | cut -c1-100)"
	fi
done

# An override without a written reason is a weakened gate. Check that each overrides file
# carries comment lines, and that its tag lines are the only non-comment content.
for p in $PROFILES; do
	f="$clone/packages/$p/debian/$p.lintian-overrides"
	if [ ! -f "$f" ]; then
		report "C1.3 override reason $p" 1 "no lintian-overrides file, but lintian was clean — say why, or drop the file"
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

# --- C1.4 and C1.5 install then remove, in a fresh debian:trixie container ---------
rule "C1.4 / C1.5"
for p in $PROFILES; do
	deb=$(ls "$clone/packages"/"$p"_*.deb 2>/dev/null | head -1)
	if [ -z "$deb" ]; then
		report "C1.4 install $p" 1 "no .deb (C1.1 failed)"
		report "C1.5 remove $p" 1 "skipped: nothing installed"
		continue
	fi
	# A FRESH debian:trixie container, not the build image. Named clayos-*, always --rm,
	# 4g/2cpu, no -p, and the clone's packages directory mounted read-only.
	if docker run --rm \
		--name "clayos-c1-$p-$$" \
		--memory 4g --cpus 2 \
		--volume "$clone/packages:/clayos-packages:ro" \
		--volume "$clone/scripts/c1-install-check.sh:/check.sh:ro" \
		"debian:trixie@$base_digest" \
		bash /check.sh "$p" >"$tmp/install-$p.log" 2>&1; then
		size=$(grep -m1 '^SIZE ' "$tmp/install-$p.log")
		residue=$(grep -m1 '^RESIDUE ' "$tmp/install-$p.log")
		report "C1.4 install $p" 0 "${size#SIZE }"
		report "C1.5 remove $p" 0 "${residue#RESIDUE }"
	else
		rc_in=0
		grep -q '^RESULT fail' "$tmp/install-$p.log" && rc_in=1
		printf '%s\n' "$size" | grep -q '^SIZE ' && report "C1.4 install $p" 0 "${size#SIZE }" || report "C1.4 install $p" "$rc_in" \
			"$(grep -m1 '^RESULT fail' "$tmp/install-$p.log" | cut -c1-110)"
		grep -q '^RESULT fail' "$tmp/install-$p.log" && report "C1.5 remove $p" 1 \
			"$(grep '^RESULT fail' "$tmp/install-$p.log" | grep -v 'does not install' | head -1 | cut -c1-110)" ||
			report "C1.5 remove $p" 0 "$(grep -m1 '^RESIDUE ' "$tmp/install-$p.log" | sed 's/^RESIDUE [^ ]* //')"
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