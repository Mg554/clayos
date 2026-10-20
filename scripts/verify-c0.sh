#!/usr/bin/env bash
# verify-c0.sh — the CLAYOS C0 gate.
#
#   scripts/verify-c0.sh
#
# Six checks. Each one can fail on its own, and each one names the command that fixes it.
# The gate is run against a CLEAN CLONE in a temporary directory, not against the working
# tree, so nothing that exists only uncommitted can pass it.
#
#   C0.1  the working tree is clean and committed
#   C0.2  build-env/Dockerfile builds from that clean clone
#   C0.3  lintian, mmdebstrap, lb and dpkg-buildpackage run inside that image, print their
#         versions, and produce their real output
#   C0.4  shellcheck passes on scripts/*.sh, at severity style and above
#   C0.5  every relative link in every *.md resolves
#   C0.6  docker safety: nothing on this host changed except clayos-* things that were
#         created and removed
#
# ---------------------------------------------------------------------------
# DOCKER SAFETY — READ THIS BEFORE CHANGING ANYTHING IN THIS FILE
#
# This host is the user's 24/7 home server. It runs immich_server,
# immich_machine_learning, immich_redis, immich_postgres, nextcloud-app-1,
# nextcloud-db-1, openwebui-app-1 and portainer. The gate must not disturb any of them.
#
# The rules, and how each is enforced here:
#   * only clayos-* containers/images are created  -> enforced by the static check at the
#     end of C0.6, which greps every script for a non-clayos docker command
#   * always --rm                                   -> in scripts/in-build-env.sh
#   * no -p in C0                                   -> in scripts/in-build-env.sh; there is
#                                                       not even an option for it
#   * --memory 4g --cpus 2                          -> in scripts/in-build-env.sh
#   * no prune / rm / stop / kill / restart / compose down
#                                                    -> FORBIDDEN. The only docker command
#                                                       this project's tooling issues is
#                                                       `docker run --rm`, plus the read-only
#                                                       `docker ps/images/volume/network/inspect`
#                                                       in the checks below.
#
# C0.6 compares the host's containers, images, volumes and networks before and after, and
# fails if anything differs. That is the empirical proof; the rest of this comment is the
# intent. Neither is a substitute for the other.
#
# EXIT STATUS: 0 if every check passed, 1 if any failed.
set -uo pipefail
export LC_ALL=C

PROG=${0##*/}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root" || {
	printf '%s: cannot cd to %s\n' "$PROG" "$project_root" >&2
	exit 1
}

host_uid=$(id -u)
pass=0
fail=0
failed=()

report() { # name rc detail
	if [ "$2" -eq 0 ]; then
		printf 'PASS  %-34s %s\n' "$1" "$3"
		pass=$((pass + 1))
	else
		printf 'FAIL  %-34s %s\n' "$1" "$3"
		failed+=("$1")
		fail=$((fail + 1))
	fi
}
rule() { printf '\n--- %s %s\n' "$*" "$(printf '%.0s-' $(seq 1 $((70 - ${#1}))))"; }

# --- preconditions ---------------------------------------------------------------
command -v docker >/dev/null 2>&1 || {
	printf '%s: docker is required and was not found\n' "$PROG" >&2
	exit 1
}
command -v git >/dev/null 2>&1 || {
	printf '%s: git is required and was not found\n' "$PROG" >&2
	exit 1
}

# A fresh temp dir per run, cleaned up on any exit including Ctrl-C. mktemp -d honours
# TMPDIR, so the gate never assumes /tmp is writable.
tmp=$(mktemp -d "${TMPDIR:-/tmp}/clayos-c0-gate.XXXXXX") || exit 1
# shellcheck disable=SC2317
# SC2317 is a false positive here and ONLY here: shellcheck cannot see that this function is
# invoked by the traps three lines below, so it reports the body as unreachable. The
# alternative — removing the trap — would leave a clone, a 755 MB image build context and the
# whole temp tree on the host whenever the gate is interrupted, which is a real cost on a
# 24/7 server. Two lines are suppressed, the gate is not relaxed, and the reason is recorded
# here so it can be revisited.
#
# cleanup EXITS, and it exits with the status it was handed — both parts matter, and getting
# both right is the subject of supervisor note C1-2.
#
# Measured twice in this repository, in opposite directions:
#   * THIS FILE previously had ONE trap for EXIT, INT and TERM, with a cleanup that only
#     deleted the tree and returned. On SIGINT/SIGTERM that deleted $tmp and then RETURNED,
#     so the gate carried on reading logs and taking snapshots from a directory that no
#     longer existed. The same shape in verify-c1.sh produced a cascade of meaningless
#     failures: "install failed: " with an empty reason, and "THE HOST CHANGED during the
#     gate: 0 difference(s)".
#   * the first fix in verify-c1.sh then used a single EXIT trap that called cleanup with a
#     constant 0. That is worse in the other direction: an EXIT trap REPLACES the exit
#     status, so a failing gate printed FAIL and exited 0 — a gate a pipeline accepts.
# Hence two traps: EXIT preserves whatever status the script was exiting with, and a signal
# exits 130 (128 + SIGINT) rather than continuing on a missing directory.
cleanup() {
	local rc=${1:-0}
	# rm of our own temp directory only. Not a docker volume, not a container.
	#
	# C0 starts no long-lived container of its own: every container here is a build or a
	# smoke test created by scripts/in-build-env.sh, which names it clayos-build-<random> and
	# always passes --rm. C1 is the gate that starts containers it must be able to clean up,
	# and its cleanup is in verify-c1.sh.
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
# The build image is TAGGED BY THE HASH of the clone's build-env/Dockerfile, so an
# unchanged Dockerfile reuses the cached image and a changed one cannot be skipped by a
# stale tag. The same rule as verify-c1.sh and verify-c2.sh.
image=""

printf '%s — CLAYOS C0 gate\n' "$PROG"
printf 'repository %s\n' "$project_root"
printf 'clean clone %s\n' "$clone"
printf 'image       %s\n' "$image"
printf 'temp dir    %s (removed on exit)\n' "$tmp"

# --- the host snapshot, taken BEFORE anything is built ---------------------------
# Container identity is ID + Name + State, and State is deliberately the STATE and not the
# STATUS: "Up 30 hours (healthy)" changes by itself as time passes, so a status-based
# comparison would fail a correct gate at the top of the hour. State is one of
# running/exited/created/paused/restarting/dead and does not drift during a run.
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
before="$tmp/docker-before.txt"
after="$tmp/docker-after.txt"
snapshot "$before"
# Counted per section. The label has to say what it counts: an earlier version printed
# "non-clayos containers: 99" where 99 was every entry in the file — 14 containers, 20
# image tags, 55 volumes, 15 networks. A wrong number in a gate's own output is how a
# reader stops trusting the numbers that matter.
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
rule "host state before"
printf 'containers %s (%s running) | images %s | volumes %s | networks %s   [all excluding clayos-*]\n' \
	"$(snap_count "$before" containers)" "$(snap_running "$before")" \
	"$(snap_count "$before" images)" "$(snap_count "$before" volumes)" \
	"$(snap_count "$before" networks)"

# --- C0.1 -------------------------------------------------------------------------
rule "C0.1"
dirty=$(git status --porcelain)
untracked=$(git ls-files --others --exclude-standard)
if [ -n "$dirty" ]; then
	rc=1
	detail="$(printf '%s' "$dirty" | wc -l) changed path(s); the gate tests a clean clone, so an uncommitted change is invisible to it: commit, or stash"
else
	rc=0
	detail="working tree clean at $(git rev-parse --short HEAD)"
fi
[ -z "$untracked" ] || detail="$detail; UNTRACKED (not ignored by .gitignore): $(printf '%s' "$untracked" | tr '\n' ' ')"
[ -z "$untracked" ] || rc=1
report "C0.1 clean committed tree" "$rc" "$detail"

# --- C0.2 -------------------------------------------------------------------------
# --no-hardlinks is not cosmetic. With hardlinks, a file written in the working tree
# during the run would be visible INSIDE the clone, and the clone would no longer be a
# measurement of the committed tree.
rule "C0.2"
if git clone --quiet --no-hardlinks "$project_root" "$clone" >"$tmp/clone.log" 2>&1; then
	rc=0
	detail="cloned $(git -C "$clone" rev-parse --short HEAD) into a temp dir, no hardlinks"
else
	rc=1
	detail="git clone failed: $(tail -2 "$tmp/clone.log" | tr '\n' ' ')"
fi
report "C0.2 clean clone" "$rc" "$detail"

if [ "$rc" -eq 0 ]; then
	dockerfile_sha=$(sha256sum "$clone/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
image=${CLAYOS_GATE_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}
if docker build --quiet --file "$clone/build-env/Dockerfile" --tag "$image" "$clone" >"$tmp/build.log" 2>&1; then
		rc=0
		detail="built $image from the clean clone, sha256 ${dockerfile_sha} of its build-env/Dockerfile ($(docker images --format '{{.Size}}' "$image" | head -1))"
	else
		rc=1
		detail="docker build failed; last line: $(tail -3 "$tmp/build.log" | tr '\n' ' ')"
	fi
	report "C0.2 image builds" "$rc" "$detail"
	build_ok=$rc
else
	build_ok=1
	report "C0.2 image builds" 1 "skipped: no clean clone to build from"
fi

# Every container-based check goes through in-build-env.sh, from the CLONE, so the
# committed version of the script is what runs.
env_run() {
	"$clone/scripts/in-build-env.sh" --repo "$clone" --image "$image" "$@"
}

# --- C0.3 -------------------------------------------------------------------------
rule "C0.3"
if [ "$build_ok" -eq 0 ]; then
	if env_run -- scripts/c0-toolchain-smoke.sh packaging >"$tmp/smoke-packaging.log" 2>&1; then
		rc=0
		detail="$(grep -E '^(debian|architecture) ' "$tmp/smoke-packaging.log" | tr '\n' ' ')| .deb $(basename "$(grep -oE 'clayos-c0-smoke_[^ ]*\.deb' "$tmp/smoke-packaging.log" | head -1)") | lintian $(grep -oE '^lintian: .*' "$tmp/smoke-packaging.log" | head -1 | sed 's/^lintian: //')"
	else
		rc=1
		detail="dpkg-buildpackage/lintian smoke failed: $(grep -E 'FAIL:' "$tmp/smoke-packaging.log" | tail -1 | cut -c1-120)"
	fi
	report "C0.3 packaging (buildpackage+lintian)" "$rc" "$detail"

	if env_run --root -- scripts/c0-toolchain-smoke.sh rootfs >"$tmp/smoke-rootfs.log" 2>&1; then
		rc=0
		detail="$(grep -m1 'rootfs really is' "$tmp/smoke-rootfs.log" | sed 's/rootfs really is: //') | $(grep -m1 'lb config/:' "$tmp/smoke-rootfs.log")"
	else
		rc=1
		detail="mmdebstrap/lb smoke failed: $(grep -E 'FAIL:' "$tmp/smoke-rootfs.log" | tail -1 | cut -c1-120)"
	fi
	report "C0.3 rootfs (mmdebstrap+lb)" "$rc" "$detail"
else
	report "C0.3 packaging (buildpackage+lintian)" 1 "skipped: no image (C0.2 failed)"
	report "C0.3 rootfs (mmdebstrap+lb)" 1 "skipped: no image (C0.2 failed)"
fi

# --- C0.4 -------------------------------------------------------------------------
rule "C0.4"
if [ "$build_ok" -eq 0 ]; then
	if env_run -- bash -c 'shellcheck --severity=style --version >/dev/null && shellcheck --severity=style /clayos/scripts/*.sh' >"$tmp/shellcheck.log" 2>&1; then
		rc=0
		n_scripts=$(find "$clone/scripts" -maxdepth 1 -name '*.sh' | wc -l)
		detail="shellcheck $(env_run -- shellcheck --version 2>/dev/null | grep -m1 -oE '[0-9]+\.[0-9]+\.[0-9]+') clean on $n_scripts script(s) at severity style"
	else
		rc=1
		detail="$(grep -cE 'SC[0-9]+' "$tmp/shellcheck.log") finding(s): $(grep -m1 -oE 'SC[0-9]+.*' "$tmp/shellcheck.log" | cut -c1-110)"
	fi
	report "C0.4 shellcheck" "$rc" "$detail"
else
	report "C0.4 shellcheck" 1 "skipped: no image (C0.2 failed)"
fi

# --- C0.5 -------------------------------------------------------------------------
# Markdown links, checked against the CLONE. A link that resolves only on this machine
# (for example to a path outside the repository) is a link that is broken for everyone
# else, and the gate must say so.
#
# Parsing rules, so this is not a trap for the next person: fenced code blocks are skipped
# entirely; inline code spans are stripped; inline links `](target)`, angle-bracket links
# `](<target>)` and reference definitions `[id]: target` are all collected. Targets that are
# absolute URLs (any scheme:), bare anchors (#...), or empty are not filesystem paths and
# are not checked. Everything else must exist relative to the file containing it.
rule "C0.5"
check_tree=$clone
[ -d "$clone" ] || check_tree=$project_root
md_count=$(git -C "$check_tree" ls-files '*.md' | wc -l)
if [ "$md_count" -eq 0 ]; then
	report "C0.5 markdown links" 1 "no *.md files found in $check_tree"
else
	git -C "$check_tree" ls-files '*.md' >"$tmp/md-files.txt"
	# One argument per file, via an array — NOT "$(cat file)" as one quoted string.
	# Measured: a quoted command substitution handed mawk a SINGLE argument containing
	# embedded newlines, mawk could not open it, printed to stderr, and wrote nothing to
	# stdout. Because stderr was sent to /dev/null, C0.5 reported "0 relative links across
	# 3 files: PASS" twice while having checked nothing. A checker that silently checks
	# nothing is worse than no checker, so:
	#   * awk's stderr is KEPT and shown,
	#   * awk's exit status is a FAIL,
	#   * collecting zero links out of non-zero Markdown files is also a FAIL.
	mapfile -t md_rel <"$tmp/md-files.txt"
	md_abs=()
	for f in "${md_rel[@]}"; do
		md_abs+=("$check_tree/$f")
	done
	awk '
		/^[ \t]*(```|~~~)/ { fence = !fence; next }
		fence { next }
		{
			line = $0
			# strip inline code spans so [x](y) inside `code` is not a link
			gsub(/`[^`]*`/, "", line)
			rest = line
			while (match(rest, /\]\(<?[^)<>[:space:]]+>?[[:space:]]*(["'"'"'][^)]*["'"'"'])?\)/)) {
				t = substr(rest, RSTART + 2, RLENGTH - 3)
				sub(/^</, "", t); sub(/>$/, "", t)
				sub(/[[:space:]].*$/, "", t)
				printf "%s:%d:%s\n", FILENAME, FNR, t
				rest = substr(rest, RSTART + RLENGTH)
			}
			# reference-style definitions:  [id]: target
			if (match($0, /^[ \t]*\[[^]]+\]:[ \t]*<?[^[:space:]]+>?/)) {
				t = $0
				sub(/^[ \t]*\[[^]]+\]:[ \t]*/, "", t)
				sub(/^</, "", t); sub(/>$/, "", t)
				printf "%s:%d:%s\n", FILENAME, FNR, t
			}
		}
	' "${md_abs[@]}" >"$tmp/md-links.txt" 2>"$tmp/md-links.err"
	awk_rc=$?
	if [ "$awk_rc" -ne 0 ]; then
		printf '      awk failed (exit %s):\n' "$awk_rc"
		sed 's/^/        /' "$tmp/md-links.err"
	fi
	total_links=$(grep -c '' "$tmp/md-links.txt")

	missing=0
	checked=0
	skipped=0
	while IFS=: read -r mdfile line target; do
		[ -n "$target" ] || continue
		case $target in
		*://* | mailto:* | tel:* | \#* | '' | '<'*)
			skipped=$((skipped + 1))
			continue
			;;
		esac
		# strip the fragment and any query; the file is what must exist
		target=${target%%#*}
		target=${target%%\?*}
		[ -n "$target" ] || continue
		checked=$((checked + 1))
		dir=$(dirname -- "$mdfile")
		if [ ! -e "$dir/$target" ]; then
			missing=$((missing + 1))
			printf '      broken link: %s:%s -> %s\n' "${mdfile#"$check_tree"/}" "$line" "$target"
		fi
	done <"$tmp/md-links.txt"

	if [ "$missing" -eq 0 ] && [ "$awk_rc" -eq 0 ] && [ "$total_links" -gt 0 ]; then
		rc=0
		detail="$checked relative link(s) across $md_count file(s) resolve, $skipped non-path link(s) skipped"
	elif [ "$missing" -gt 0 ]; then
		rc=1
		detail="$missing broken relative link(s); a link that resolves only on this machine is broken for everyone who clones"
	elif [ "$awk_rc" -ne 0 ]; then
		rc=1
		detail="the link extractor itself failed (exit $awk_rc) — nothing was checked"
	else
		rc=1
		detail="collected $total_links link(s) from $md_count file(s): the extractor is broken, not the docs; a gate that silently checks nothing is not a gate"
	fi
	report "C0.5 markdown links" "$rc" "$detail"
fi

# --- C0.6 -------------------------------------------------------------------------
rule "C0.6"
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
report "C0.6 host state unchanged" "$rc" "$safety_detail"

# Independently of the diff: everything that WAS running must still be running. The diff
# already covers this, but a gate that says so in those words is worth more than one that
# implies it.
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
report "C0.6 live containers still up" "$([ "$not_running" -eq 0 ] && printf 0 || printf 1)" \
	"$not_running of $(snap_running "$before") running container(s) disturbed"

leftover=$(docker ps -a --filter 'name=^clayos-' --format '{{.Names}}' 2>/dev/null | wc -l)
report "C0.6 no clayos-* container left" "$([ "$leftover" -eq 0 ] && printf 0 || printf 1)" \
	"$leftover clayos-* container(s) still exist; every build container is --rm"

# The build ran as root for mmdebstrap. Files it left in the bind mount must belong to the
# host user, or the maintainer's next git or rm hits root-owned files. Asserting this is
# the only proof that the promise in in-build-env.sh --root is kept.
if [ -d "$clone" ]; then
	foreign=$(find "$clone" ! -uid "$host_uid" -printf '%u %p\n' 2>/dev/null | head -5)
	n_foreign=$(find "$clone" ! -uid "$host_uid" 2>/dev/null | wc -l)
	report "C0.6 files belong to host user" "$([ "$n_foreign" -eq 0 ] && printf 0 || printf 1)" \
		"$n_foreign path(s) in the clone not owned by uid $host_uid${foreign:+; first: ${foreign%% *}}"
else
	report "C0.6 files belong to host user" 1 "skipped: no clone to inspect"
fi

# Static check: no script may contain a docker command other than `docker run --rm`.
# Checked against the CLONE, i.e. against what is actually committed.
#
# Every pattern below is written with regex metacharacters (`[[:space:]]+`) so that these
# lines cannot match themselves. An earlier version used a plain `--publish` and a
# `grep -v` to hide its own source line; the grep -v was the tell, and a check that has to
# exclude itself is a check that will one day exclude the thing it was looking for.
scan_tree=$clone
[ -d "$clone" ] || scan_tree=$project_root
forbidden='docker[[:space:]]+(system|image|volume|network|container)[[:space:]]+prune
docker[[:space:]]+(rm|rmi|stop|kill|restart|pause|unpause)[[:space:]]+[a-zA-Z0-9]
docker[[:space:]]+compose[[:space:]]+(down|rm|kill|stop|pull|build|up)
docker[[:space:]]+container[[:space:]]+(rm|stop|kill|prune|exec)
docker[[:space:]]+(exec|attach|logs)[[:space:]]+[a-zA-Z0-9]'
violations=$(grep -rnE "$forbidden" --include='*.sh' "$scan_tree" 2>/dev/null || true)

# Port publishing is checked separately, and only on docker run lines: `-p` is far too
# common a flag to ban outright (mkdir -p, cp -p), so the ban has to be scoped to the
# command it belongs to.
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
report "C0.6 no forbidden docker command" "$rc" "$detail"

# Supervisor note C1-4: a container removal that passes an ID, or a variable with nothing to
# prove what it holds, cannot be told apart from the user's containers by anyone reading the
# process list. The rule is deliberately simple so it cannot be argued with: every
# docker rm/rmi/stop/kill/restart in any script must name a clayos-* container ON THE SAME
# LINE. This pattern cannot match its own source, because it is written with [[:space:]]+.
unsafe_removals=$(
	grep -rnE 'docker[[:space:]]+(rm|rmi|stop|kill|restart|pause|unpause)[[:space:]]' \
		--include='*.sh' "$scan_tree" 2>/dev/null |
		# Test the COMMAND, never the whole grep line. Measured: this was `grep -v 'clayos-'`
		# applied to grep's "path:lineno:text" output — and the gate scans a clone inside
		# /tmp/clayos-c0-gate.XXXXXX/clone, so the PATH of every line contains "clayos-",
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
report "C0.6 container removal by name" "$rc" "$detail"

# --- result ----------------------------------------------------------------------
rule "result"
for name in "${failed[@]+"${failed[@]}"}"; do
	printf 'FAILED: %s\n' "$name"
done
printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then
	printf '\nC0 gate PASS. The toolchain runs, the docs resolve, and this host was not touched.\n'
	printf 'Still true and still false: no configuration package, no repository, no ISO.\n'
	printf 'And what this gate does NOT cover: the clayos-* packages that later milestones\n'
	printf 'add. Those are gated by scripts/verify-c1.sh and after — a green C0 gate says\n'
	printf 'nothing about whether clayos-desktop still builds or installs.\n'
	exit 0
fi
printf '\nC0 gate FAIL. A gate is never weakened to pass; fix the cause.\n'
exit 1