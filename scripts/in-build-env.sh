#!/usr/bin/env bash
# in-build-env.sh — run ONE command inside the CLAYOS build container.
#
#   scripts/in-build-env.sh <cmd> [args...]
#
# The container is:
#   * named        clayos-build-<random>, so it can never collide with, or be confused
#                  for, one of the live services on this host;
#   * --rm         always, on success and on failure. Nothing is left behind to prune;
#   * limited      to --memory 4g --cpus 2, so a runaway build cannot starve the
#                  Immich/Nextcloud containers this machine actually serves;
#   * published    nothing. There is deliberately no -p option at all in C0: a build
#                  container has no reason to hold a host port;
#   * bind-mounting this repository at /clayos, run as the host user so everything it
#                  writes belongs to the host user;
#   * running as root ONLY when asked with --root, because a few tools genuinely need
#                  it (mmdebstrap's chroot mode). See --root below for who owns the
#                  files afterwards.
#
# NOTHING ELSE ON THIS HOST IS TOUCHED. This script issues exactly one docker command:
# `docker run --rm ...`. It contains no `docker rm/stop/kill/prune/rmi/compose`, by
# design — the absence is the guarantee, and scripts/verify-c0.sh check C0.6 proves it
# empirically by comparing the host's container set before and after.
#
# EXIT STATUS: the container's exit status, or 2 for a usage/environment error.
# Nothing is wrapped, retried or swallowed.
set -euo pipefail
export LC_ALL=C

PROG=${0##*/}
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
self_repo=$(cd -- "$here/.." && pwd)

# --- defaults (all overridable from the environment) ------------------------------
# The image this project builds from build-env/Dockerfile. scripts/verify-c0.sh builds
# it from a clean clone and sets CLAYOS_BUILD_IMAGE to match.
image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:c0}
repo=$self_repo
mem=${CLAYOS_BUILD_MEM:-4g}
cpus=${CLAYOS_BUILD_CPUS:-2}
cap_args=()
run_as=host
usage() {
	cat <<-EOF
		Usage: $PROG [--repo DIR] [--image IMG] [--mem LIMIT] [--cpus N] [--root] [--] <cmd> [args...]
		  --repo DIR   bind-mount DIR at /clayos instead of this repository
		  --image IMG   use IMG instead of $image
		  --mem LIMIT   memory ceiling per container (default $mem)
		  --cpus N      cpu ceiling per container (default $cpus)
		  --root        run as root instead of the host user. Files then belong to
		                root; a script run this way MUST chown its own output back
		                using CLAYOS_HOST_UID/CLAYOS_HOST_GID, which are exported.
		                Prefer not to use it.
		  --net-admin  grant NET_ADMIN -- opt-in, for the family unit test's
		              \`nft -c\` only (the container's own namespace, never
		              the host's).
	EOF
}

die() {
	printf '%s: %s\n' "$PROG" "$*" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case $1 in
	--repo)
		[ $# -ge 2 ] || die "--repo needs a directory"
		repo=$2
		shift 2
		;;
	--image)
		[ $# -ge 2 ] || die "--image needs an image name"
		image=$2
		shift 2
		;;
	--mem)
		[ $# -ge 2 ] || die "--mem needs a value"
		mem=$2
		shift 2
		;;
	--cpus)
		[ $# -ge 2 ] || die "--cpus needs a value"
		cpus=$2
		shift 2
		;;
	--root)
		run_as=root
		shift
		;;
	--net-admin)
		# OPT-IN (supervisor note 7, addendum 2): the capability is NOT
		# added to every build container. It reaches only the container's
		# own network namespace (no --network host here), and the ONE
		# measured user is the family package's build-time unit test,
		# which runs `nft -c` -- nft talks to the kernel's netfilter
		# subsystem for its check too, so even root without the
		# capability fails its first probe with "cache initialization
		# failed: Operation not permitted". A build environment that did
		# not opt in FAILS that test; the test never skips it.
		cap_args=(--cap-add=NET_ADMIN)
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	--)
		shift
		break
		;;
	*)
		break
		;;
	esac
done

[ $# -ge 1 ] || {
	usage >&2
	die "no command given"
}
command -v docker >/dev/null 2>&1 || die "docker not found in PATH"

# An absolute path is required for -v; a relative one would be resolved by the daemon
# against its own working directory, which is not the repository.
case $repo in
/*) ;;
*) repo=$(cd -- "$repo" && pwd) || die "cannot resolve --repo" ;;
esac
[ -d "$repo" ] || die "not a directory: $repo"

# Lowercase hex, so the name is always a legal Docker container name.
name="clayos-build-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"

# Home must be writable when we are not root, and /tmp is the only directory that
# always is. Without this, tools that read $HOME (apt, live-build) fail as uid 1000.
user_args=(-u "$(id -u):$(id -g)" -e HOME=/tmp)
[ "$run_as" = root ] && user_args=(-e HOME=/root)

printf '%s: %s in %s (repo %s, as %s)\n' "$PROG" "$*" "$name" "$repo" "$run_as" >&2

# --- the handover, and WHERE it has to run ---------------------------------------
# A --root run writes into the bind mount as container-root, so what it writes is root-owned
# on the host and the host user cannot delete it. The fix is a chown back to the host user,
# on EXIT, including failure. WHERE it runs is the whole point, and the first attempt got it
# wrong (commit 4bf13df): `chown -R "$(id -u):$(id -g)" "$repo"` on the HOST cannot change the
# owner of a root-owned file — only root can — and `2>/dev/null || true` swallowed the EPERM,
# so the handover looked like it worked while leaving
# packages/clayos-desktop-config_0.1.0_amd64.buildinfo and debian/.debhelper behind (measured
# with `find /mnt/WD/clayos ! -user "$(id -u)"`). It must therefore run INSIDE the container,
# as root, when the container exits. No sudo anywhere: sudo is refused (note C2-4).
#
# The wrapper also exports CLAYOS_HOST_UID/GID, because scripts that chown their OWN output
# (c2-make-rootfs.sh) read those names. One source of truth, two spellings.
if [ "$run_as" = root ]; then
	# shellcheck disable=SC2016
	# The single quotes are deliberate: the wrapper expands $HOST_UID and $HOST_GID
	# INSIDE the container, where they are set.
	wrapper=(bash -c 'trap "chown -R $HOST_UID:$HOST_GID /clayos" EXIT; export CLAYOS_HOST_UID="$HOST_UID" CLAYOS_HOST_GID="$HOST_GID"; "$@"' bash)
else
	wrapper=()
fi

# THE ONLY DOCKER COMMAND IN THIS PROJECT'S TOOLING. Do not add flags to it without
# reading the DOCKER SAFETY rules in the C0 brief: no -p, ever; never a non-clayos name.
#
# --cap-add=NET_ADMIN, MEASURED: the helper's build-time unit test
# (test_nft_ruleset.py) runs `nft -c`, and even AS ROOT a container without the
# capability fails the netlink probe with "cache initialization failed: Operation
# not permitted" -- nft talks to the kernel's netfilter subsystem for its check
# too. The capability reaches ONLY the container's own network namespace: no
# --network host is ever used here, so this does not touch the host's firewall; it
# lets THE BUILD CONTAINER check the firewall rules it is about to ship.
docker run --rm \
	--name "$name" \
	--memory "$mem" \
	--cpus "$cpus" \
	"${cap_args[@]+"${cap_args[@]}"}" \
	--volume "$repo:/clayos" \
	--workdir /clayos \
	"${user_args[@]}" \
	-e HOST_UID="$(id -u)" \
	-e HOST_GID="$(id -g)" \
	-e CLAYOS_BUILD_IMAGE="$image" \
	"$image" \
	"${wrapper[@]+"${wrapper[@]}"}" \
	"$@"
rc=$?
set -e

if [ "$rc" -ne 0 ]; then
	printf '%s: FAILED (exit %s) — container %s was removed automatically by --rm\n' \
		"$PROG" "$rc" "$name" >&2
fi
exit "$rc"