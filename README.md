# CLAYOS

**A Debian blend, not a new distribution.**

CLAYOS is Debian 13 ("trixie", amd64) plus a thin CLAYOS layer on top of it. The layer is
only four things:

1. **meta-packages** that select a profile (`clayos-base`, `clayos-desktop`, `clayos-server`),
2. **configuration packages** that lay down the CLAYOS defaults,
3. **a signed apt repository** hosting those packages,
4. **an installer ISO** built with live-build, that lets you pick a profile at install time.

Everything else — every other package, and every security update — comes straight from
Debian. CLAYOS does not fork, patch, rebuild or re-release the base system.

---

## What CLAYOS is NOT

These are the claims CLAYOS deliberately does **not** make, because each one would be a
different and much larger project:

| Not this | Why not |
|---|---|
| **Not a distribution.** | There is no CLAYOS kernel, no CLAYOS libc, no CLAYOS toolchain, no CLAYOS init. `apt upgrade` on a CLAYOS machine is a normal Debian upgrade plus a handful of `clayos-*` packages. |
| **Not a fork.** | No Debian source package is patched, and none will be. If a Debian bug blocks a CLAYOS profile, the fix waits for Debian or goes in a `clayos-` configuration package, not in a patched base. |
| **Not a rebuild.** | CLAYOS does not compile its own software stack. There is no LFS-style bootstrap and no source tarball to trust; the trust anchor is Debian's signed archive. |
| **Not an appliance image.** | The server profile is Debian packages and systemd units on a normal Debian host, not an appliance with its own update mechanism. |
| **Not a fork of CLAY.** | CLAY (v0.3.0, frozen at `/mnt/WD/testproject` on the maintainer's machine) built everything from source. CLAYOS deliberately does the opposite: it reuses Debian's work. The only things carried over are ideas — a gate-per-milestone style and some desktop configuration taste. |

## The three profiles

A profile is a meta-package. Installing one is the whole configuration story.

| Profile | Meta-package | What it is for | State |
|---|---|---|---|
| **desktop** | `clayos-desktop` | An ordinary workstation: sway, waybar, foot, greetd, PipeWire, NetworkManager. | **planned (C2)** |
| **server** | `clayos-server` | A small home server: Immich (official compose, wrapped in systemd), restic backups with a tested restore, Netdata, nftables, unattended-upgrades, hardened SSH. | **planned (C3)** |
| **full** | *(desktop + server on one host)* | Both profiles at once, for a single machine that is both. | **planned (C1)** |

Both profiles depend on `clayos-base`, which carries only what every CLAYOS machine needs:
the repository client configuration, the apt pinning policy and the CLAYOS defaults.

## Status

**Milestone C0 (foundation) — in progress. Nothing in this repository installs onto a
machine yet.** The honest list of what exists:

| Exists and is verified | Planned, does not exist yet |
|---|---|
| This README, the decisions record and the roadmap | Any `clayos-*` package (C1) |
| A pinned, reproducible build container (`build-env/Dockerfile`) | Any configuration package (C1) |
| A gate, `scripts/verify-c0.sh`, that proves the toolchain works and that the gate protects the host's containers | The desktop profile (C2) |
| | The server profile (C3) |
| | The signed apt repository (C4) |
| | The installer ISO (C5) |

No feature is claimed here that the code in this repository does not back. When a profile is
marked "planned" above, it is not built, not tested and not installable.

### What "verified" means in this repository

Every milestone has one gate command, listed in [docs/ROADMAP.md](docs/ROADMAP.md). A claim
is only made in this README once its gate command has been run and passed on this host.

```sh
git clone https://github.com/Mg554/clayos.git
cd clayos
scripts/verify-c0.sh          # the C0 gate
```

The gate does two kinds of work: it proves the **build toolchain** (lintian, mmdebstrap,
live-build, dpkg-buildpackage) actually runs, and it proves it did so **without touching the
containers this host is serving**. See [docs/decisions/0001-blend-not-distro.md](docs/decisions/0001-blend-not-distro.md)
for why the project is shaped this way.

## Requirements for developers

- A Linux host with Docker and `bash`. Nothing else — **no CLAYOS tooling is installed on
  the host**, it all lives in the build container.
- Inside the container: Debian trixie with build-essential, debhelper, devscripts, lintian,
  mmdebstrap, live-build, aptly and shellcheck.
- About 2 GB of disk and 2 CPUs for the build, 4 GB of RAM ceiling per build container.

## Licence

**MIT**, Copyright (c) 2026 Mg554 — see [LICENSE](LICENSE).

Chosen by the user at C0. It is the permissive end of the options considered: anyone may
reuse the CLAYOS layer with attribution, and a closed-source fork of the layer is not
prevented. That is the accepted trade for being easy to contribute to. It does not change
the "blend" premise: CLAYOS ships no Debian source and patches nothing, so Debian's licence
never constrains this one.