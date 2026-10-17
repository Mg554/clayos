# 0001 — CLAYOS is a blend, not a distribution

Status: **accepted (C0, 2026-10-17)**

## Context

CLAYOS grew out of CLAY, a project that built an operating system from source the way Linux
From Scratch does: compile the toolchain, compile libc, compile the kernel, package the
result. CLAY reached v0.3.0 and was frozen. It is a large project, it works, and it is
enormously expensive: every package, every bug fix and every security update has to pass
through the project's own hands.

The question for CLAYOS is what to keep and what to throw away.

## Decision

1. **Base: Debian 13 "trixie", amd64.** The base is Debian, unmodified and unpatched. It is
   pinned by digest where it is built (`build-env/Dockerfile`), and it is not pinned in the
   finished system, because a finished CLAYOS machine must receive Debian's security updates
   like any other Debian machine.

2. **No kernel, no libc, no toolchain of ours.** The layer adds no replacement for any part
   of the base system. If something in Debian is wrong, the answer is an upstream Debian
   bug and a wait, or a `clayos-` configuration package that does not require patching
   Debian.

3. **The CLAYOS layer is exactly four things:**
   - meta-packages selecting a profile,
   - configuration packages carrying the defaults,
   - a signed apt repository for them,
   - a live-build installer ISO offering the profile choice.

4. **Three profiles**, expressed as meta-packages:

   | Profile | Meta-package | Contains |
   |---|---|---|
   | base | `clayos-base` | what every CLAYOS machine needs: repo client config, apt policy, CLAYOS defaults |
   | desktop | `clayos-desktop` | sway, waybar, foot, greetd, PipeWire, NetworkManager |
   | server | `clayos-server` | Immich (official compose in systemd), restic backups + restore test, Netdata, nftables, unattended-upgrades, SSH hardening |
   | full | `clayos-desktop` + `clayos-server` on one host | both profiles |

5. **One architecture: amd64.** It matches the build host and the machines CLAYOS is meant
   for. Multi-arch would multiply the testing burden for no user in this project's scope.

6. **The trust anchor is Debian's signed archive, not our own key.** Our key signs a handful
   of packages in our repository. It does not sign the base system.

## Explicitly out of scope

Naming these here so that later "we should just add…" does not quietly expand the project
without a decision:

- **Rebuilding, forking or patching any Debian source package.** No ` quilt` patches to
  Debian, no vendored Debian tarballs, no rebuild-from-source pipeline.
- **Shipping our own kernel or bootloader.** Debian's are used unmodified.
- **A second init system or a new package format.** apt and dpkg as Debian has them.
- **Replacing apt at install time.** The ISO installs with `debootstrap`/`mmdebstrap` +
  Calamares-style or debian-installer flows that are Debian's, not ours.
- **Bundled third-party services as our own product.** Immich is used via its official
  compose file and its own licence; CLAYOS only wires it into systemd and backs it up.
- **Multi-architecture** beyond amd64.
- **A rolling or unstable base.** "Blend" means stable Debian plus a small layer.
- **Rebranding.** No `clayos` wallpaper-and-nameplate packaging of a stock Debian install
  sold as a product; the layer has to earn its place with configuration the user asked for.
- **A proprietary updater or telemetry.** Updates are `apt upgrade`, from Debian plus our
  signed repository, and nothing phones home.

## Consequences

**Good**

- Security updates are Debian's problem and arrive through the normal channel, on the normal
  schedule. This is the single biggest thing bought by the decision.
- Effort goes where it is actually differentiated: the desktop profile, the server profile,
  the backups and their restore test.
- A user's `apt upgrade`, `apt source`, `debian-security-support` behaviour is unchanged.

**Bad, and accepted**

- CLAYOS cannot fix a Debian bug on the Debian schedule; it waits or works around it in a
  configuration package.
- CLAYOS inherits every Debian opinion, including ones it would have chosen differently.
- Because there is no rebuild, there is no "we verified every byte of the base" story. The
  base is trusted exactly as much as Debian's signed archive is, which is the intended trust
  model, stated plainly instead of hidden behind a build.
- The ISO is a delivery mechanism, not a security boundary. Nothing about a machine becomes
  more trustworthy by being installed from it.

## How this is enforced

- `scripts/verify-c0.sh` fails if a relative link in any Markdown file does not resolve, so
  the documentation cannot drift into describing things that are not here.
- The gate builds the build image **from a clean clone in a temp directory**, so the README
  cannot claim a toolchain that only exists in an uncommitted working tree.
- The gate asserts the host's own containers are untouched, before and after, so the project
  cannot quietly damage the machine it is being built on.