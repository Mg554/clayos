# CLAYOS build environment.
#
# This image is the PROJECT'S TOOLCHAIN, not the product. Nothing here ships to a user;
# it exists so that every CLAYOS build happens in a container instead of on the host,
# reproducibly, without installing one package on the maintainer's server.
#
# WHY PINNED BY DIGEST: `debian:trixie` is a moving tag. A tag can be re-pointed, so a
# build started today and one started next month can silently get different bytes and a
# different package set. A digest cannot move.
#
#   digest: sha256:913f6706df59a68922d1dd08f78c2476560a8d367897200a6005b00e5f67c2d5
#   measured 2026-10-17 from the Docker Hub registry API for library/debian:trixie,
#   content-type application/vnd.oci.image.index.v1+json (a multi-arch index; this host
#   resolves it to linux/amd64).
#
# The tag is kept in the FROM line so a human can read which release this is; the digest
# after it is what Docker actually enforces. Both must be kept: the tag alone is not
# reproducible, the digest alone is unreadable.
#
# WHY PACKAGE VERSIONS ARE NOT PINNED: CLAYOS is a blend, not a distribution (ADR 0001).
# A finished CLAYOS machine takes Debian's security updates through the normal apt path,
# so freezing the toolchain's package versions here would be against the whole point. The
# base image — which IS the distribution base — is pinned; the tools on top of it track
# Debian. What a run actually resolved is recorded, not guessed: scripts/c0-toolchain-smoke.sh
# prints every tool's version, so each gate run records its own toolchain.
#
# WHY NO `--platform` FLAG: hard-coding it would make the build *claim* a platform instead
# of *being* one. The architecture is asserted inside the image instead
# (dpkg --print-architecture == amd64), so a wrong-architecture base fails the C0 gate
# rather than being assumed away.
#
# NO HOST NETWORK, NO PORTS, NO VOLUMES ARE NEEDED HERE. See scripts/in-build-env.sh for
# the resource limits and the rules the build obeys on a host running live services.

# syntax=docker/dockerfile:1
FROM debian:trixie@sha256:913f6706df59a68922d1dd08f78c2476560a8d367897200a6005b00e5f67c2d5

LABEL org.opencontainers.image.title="clayos-build-env" \
      org.opencontainers.image.description="CLAYOS project toolchain: Debian packaging, live-build, mmdebstrap, aptly, lintian. Not the CLAYOS product." \
      org.opencontainers.image.source="https://github.com/Mg554/clayos" \
      org.opencontainers.image.version="c0"

# apt must never stop for a question, and the gate's output must not depend on the
# maintainer's locale.
ENV DEBIAN_FRONTEND=noninteractive \
    LC_ALL=C \
    LANG=C.UTF-8

# --- packaging (C1, C3, C4) ------------------------------------------------------
#   build-essential, debhelper, devscripts   the Debian packaging chain
#   fakeroot                                 dpkg-buildpackage's gain-root command
#   debian-archive-keyring                   apt/mmdebstrap trust store; aptly signs with it
#   file                                     lintian reads file types from it
# --- rootfs building (C0, C5) ----------------------------------------------------
#   mmdebstrap, live-build                   rootfs and installer ISO
#   e2fsprogs                                mkfs.ext4, for the C2 gate's whole-disk image
#                                           (mkfs.ext4 -d builds a filesystem from a
#                                           directory with no mount, no loop device and no
#                                           privilege on the host, which is the only way
#                                           left to build a disk image rootlessly)
# --- image quality gate ----------------------------------------------------------
#   lintian                                  the package quality gate
# --- the CLAYOS signed apt repository (C4) --------------------------------------
#   aptly, gnupg                             repository, and the key that signs it
# --- the gate itself --------------------------------------------------------------
#   shellcheck                               runs scripts/verify-c0.sh's C0.4 check
# --- the L1 translation build ----------------------------------------------------
#   gettext                                  msgfmt, which compiles po/ar.po into the
#                                           .mo the hub is translated with. The
#                                           build of clayos-learn-hub FAILS if the
#                                           Arabic is not complete (no untranslated
#                                           message and no fuzzy one), and that
#                                           check needs msgfmt to be here.
# --- the L2 gate helpers --------------------------------------------------------
#   libpam0g-dev                            the headers of the PAM library, so that
#                                            scripts/l2-pamcheck.c and
#                                            scripts/l2-pamsession.c can be COMPILED
#                                            here, in the build container, rather
#                                            than in the guest image -- where a
#                                            compiler would be a build environment on
#                                            every user's machine, to measure one
#                                            thing.
# --- supporting, each with a reason ----------------------------------------------
#   ca-certificates                          https for apt
#   git                                      dpkg-source 3.0 needs it for every package
#   xz-utils                                 squashfs/live-build compression
#   nftables                                 `nft -c` (the CHECK, not the load): the
#                                             helper's own unit test
#                                             (test_nft_ruleset.py) hands the ruleset
#                                             nft_rules_for generates to nft itself at
#                                             build time, so a syntax error is found in
#                                             seconds instead of by an hour in QEMU --
#                                             measured twice now in L2 (the missing
#                                             commas, then meta nfproto nfproto ipv6).
#
# NOT --no-install-recommends by accident: it IS deliberate. Recommends pull in
# live-build's optional extras, which are only needed when a real ISO is produced in C5,
# not when `lb config` is run in C0. Keeping them out keeps the image small and the gate
# fast; C5 adds back whatever it measures to be missing.
#
# NOTE ON THE COMMENTS ABOOW: they sit OUTSIDE the RUN on purpose. A `#` inside a
# line-continued RUN is a shell comment that would swallow the rest of the command —
# the package list would vanish and `apt-get install` would be called with no packages.
# The last loop fails the BUILD, not the gate, if a promised tool is somehow absent.
# A gate that discovers a missing tool is still correct, but it should not have to.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        build-essential \
        debhelper \
        devscripts \
        fakeroot \
        debian-archive-keyring \
        file \
        mmdebstrap \
        live-build \
        e2fsprogs \
        lintian \
        config-package-dev \
        aptly \
        gnupg \
        shellcheck \
        gettext \
        libpam0g-dev \
        nftables \
        ca-certificates \
        git \
        xz-utils \
    ; \
    rm -rf /var/lib/apt/lists/*; \
    for tool in gcc dpkg-buildpackage debuild lintian mmdebstrap lb aptly shellcheck fakeroot git msgfmt cc nft; do \
        command -v "$tool" >/dev/null || { echo "MISSING TOOL: $tool" >&2; exit 1; }; \
    done

# The repository is bind-mounted at /clayos by scripts/in-build-env.sh, not copied in:
# a toolchain image must not carry a copy of the sources, or it would go stale silently.
WORKDIR /clayos

# No ENTRYPOINT and no CMD on purpose. `docker run <image>` with no command must fail
# loudly rather than start a shell that looks like a successful build.