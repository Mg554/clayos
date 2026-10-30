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

## The profiles

A profile is a meta-package: it installs no files of its own, it requires other packages.

| Profile | Meta-package | What it is for | State |
|---|---|---|---|
| **base** | `clayos-base` | What every CLAYOS machine needs: firmware and CPU microcode for any PC, unattended security updates, core tools. Every other profile depends on it. | **built, lint clean, install-tested** |
| **desktop** | `clayos-desktop` | An ordinary workstation: sway, waybar, foot, greetd, PipeWire, NetworkManager, Arabic and Latin fonts, GPU userspace for Intel, AMD and (opt-in) NVIDIA. | **built; configuration is C2** |
| **server** | `clayos-server` | A small home server: Docker with compose v2, restic, nftables, unattended-upgrades, cockpit/atop monitoring. Immich under systemd arrives in C3. | **built; configuration is C3** |
| **learn** | `clayos-learn` | The learning track: bilingual (Arabic/English), for learners of all ages. **It has the Learn hub in it** — a bilingual launcher by age group, with Arabic fonts, right-to-left layout and a per-user progress store (`clayos-learn-hub`). The rest arrives in L2..L6. See [docs/LEARNING-PLAN.md](docs/LEARNING-PLAN.md) and [docs/learn/progress-api.md](docs/learn/progress-api.md). | **the hub is built and gated (L1)** |
| **full** | *(desktop + server on one host)* | Both at once, for a single machine that is both. | **works: it is just both** |

**Two things every profile inherits.** CLAYOS runs on **any PC or laptop** — Intel or AMD,
Intel/AMD/NVIDIA graphics, desktop or laptop, UEFI or legacy BIOS — see
[decisions/0002-hardware-agnostic.md](docs/decisions/0002-hardware-agnostic.md). And **local
AI is obligatory**: always installed, always working offline, sized to the machine (L6).

## Status

**Milestones C0 (foundation) and C1 (meta-packages) are done and gated. Nothing here is
configured, released or installable from an official source yet.** The honest list:

| Exists and is verified | Planned, does not exist yet |
|---|---|
| This README, three decision records, the roadmap and the learning plan | Any **configuration** package — so a profile installs packages but configures nothing (C2, C3) |
| A pinned, reproducible build container (`build-env/Dockerfile`) | Desktop configuration (C2): greetd/PipeWire/Wi-Fi setup, the NVIDIA opt-in |
| `scripts/verify-c0.sh` — toolchain proven, host protected (12 checks) | The learning track's content (L1..L6), including the **local AI** backend |
| `scripts/verify-c1.sh` — the four meta-packages build, lint clean, install from the real archive and uninstall cleanly (29 checks) | Server configuration (C3): Immich under systemd, restic backup **and a proven restore** |
| Five real packages: `clayos-base`, `clayos-desktop`, `clayos-desktop-config`, `clayos-learn`, `clayos-learn-hub` | The signed apt repository (C4) — until then these are only installable from a local file |
| | The installer ISO (C5) and the CLAYOS Family ISO (L7) |

No feature is claimed here that the code in this repository does not back. A profile listed as
"built" builds, lints and installs; it does not yet *do* anything until its configuration
milestone lands, and nothing is served from a repository until C4.

### What "verified" means in this repository

Every milestone has one gate command, listed in [docs/ROADMAP.md](docs/ROADMAP.md). A claim
is only made in this README once its gate command has been run and passed on this host.
Every pushed commit, grouped by milestone and named by its major change, is in
[docs/HISTORY.md](docs/HISTORY.md); each milestone is a git tag (`c0` … `l4-phase-a`).

```sh
git clone https://github.com/Mg554/clayos.git
cd clayos
scripts/verify-c0.sh          # foundation: toolchain + host safety   (12 checks)
scripts/verify-c1.sh          # meta-packages: build, lint, install, uninstall (29 checks)
```

The gates do three kinds of work: they prove the **build toolchain** runs (lintian, mmdebstrap,
live-build, dpkg-buildpackage), that the **packages are real** (every dependency name resolves
in the trixie index, lintian finds nothing, each profile installs from the real archive and
uninstalls cleanly), and that all of it happened **without touching the containers this host is
serving**.

See [docs/decisions/0001-blend-not-distro.md](docs/decisions/0001-blend-not-distro.md) for why
the project is shaped this way, and
[docs/decisions/0002-hardware-agnostic.md](docs/decisions/0002-hardware-agnostic.md) for the
hardware it must run on.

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