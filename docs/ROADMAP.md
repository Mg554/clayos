# CLAYOS roadmap

Milestones C0 → C7 plus the learning track L1 → L7, in the order the user approved:
C0 → C1 → C2 → L1..L6 → C3 → C4 → C5 (+L7) → C7. Each milestone has the gate that decides
whether it is done.

A milestone is done when its gate command runs **on the build host** and exits 0. A gate is
never weakened to make a milestone pass — if a gate is wrong, the gate is fixed or replaced
in its own commit, and the replacement must be at least as strict.

`TBD` means the gate command does not exist yet. It is written here so the shape of the
milestone is agreed before it is built, and it is **not** a claim that anything has been
verified.

## Two standing requirements

These came from the user and apply to every milestone from now on. Neither is negotiable by a
build agent, and neither may be designed around for convenience.

1. **CLAYOS runs on ANY PC or laptop.** Intel or AMD CPUs; Intel, AMD or NVIDIA graphics;
   desktops and laptops; UEFI and legacy BIOS where Debian supports it. The build host is an
   i7-3610QM with no GPU — **its limits are a TEST limit, not a product limit.** See
   [decisions/0002-hardware-agnostic.md](decisions/0002-hardware-agnostic.md).
2. **Local AI is obligatory** (L6): always installed, works offline, auto-sized to the
   hardware. Never plan around "remote only". See [LEARNING-PLAN.md](LEARNING-PLAN.md).

## The milestones, in approved order

| # | Milestone | Gate command | Status |
|---|---|---|---|
| C0 | Foundation | `scripts/verify-c0.sh` | **done — 13/13, accepted by the supervisor 2026-10-17** |
| C1 | meta-packages `clayos-base`, `clayos-desktop`, `clayos-server`, `clayos-learn` | `scripts/verify-c1.sh` | **done — 31/31 at `7b8db83`, accepted by the supervisor 2026-10-18** |
| C2 | desktop profile (sway, waybar, foot, greetd, PipeWire, NetworkManager; Wi-Fi tested in QEMU with `mac80211_hwsim` + `hostapd`) | `scripts/verify-c2.sh` | **done — 58/58 at `1a97c5d`, accepted by the supervisor 2026-10-21** |
| L1 | Learn hub: bilingual launcher by age group, Arabic fonts, RTL, per-user progress store | `scripts/verify-l1.sh` | **done — 64/64 at `eafeb06`, accepted by the supervisor 2026-10-21** |
| L2 | Family app (GUI+CLI, TUI still open): kid accounts, per-child toggles | `scripts/verify-l2.sh` | **done** — all five gates green at HEAD `bdbec4f` (L2: 61 checks, 61/0), 22/22 mutations bite; supervisor runs pending |
| L3 | Best existing apps, age-grouped, Arabic/RTL gaps fixed | `scripts/verify-l3.sh` | **done — 91/0 + 2 human-signed at `0d19db0`, accepted by the supervisor 2026-10-28** (pushed at `7395699`) |
| L4 | Linux Quest (story) + Linux lessons (course) | `TBD` — planned `scripts/verify-l4.sh` | **in progress** (2026-10-29; first the L3 review fixes, missions A1–A4) |
| L5 | Islamic suite: Quran, prayer times, Hijri, kids' games | `TBD` — planned `scripts/verify-l5.sh` | not started |
| L6 | AI tutor + AI games, **local backend obligatory** | `TBD` — planned `scripts/verify-l6.sh` | not started |
| C3 | server profile (Immich compose under systemd, restic backup **and a restore test**, monitoring, nftables, unattended-upgrades, SSH hardening) | `TBD` — planned `scripts/verify-c3.sh` | not started |
| C4 | signed apt repository for `clayos-*` | `TBD` — planned `scripts/verify-c4.sh` | not started |
| C5 | preseeded live-build ISO with profile choice | `TBD` — planned `scripts/verify-c5.sh`, which must also boot the result in QEMU under **OVMF (UEFI, incl. Secure Boot via shim-signed)** and **SeaBIOS (legacy BIOS)** | not started |
| L7 | CLAYOS Family ISO (second ISO, `clayos-learn` preinstalled, first-boot wizard) | `TBD` — planned `scripts/verify-l7.sh` | not started, inside C5 |
| C6 | migrating the real server — **OPTIONAL, only with the user's explicit approval** | `TBD` — planned `scripts/verify-c6.sh` | not started, not approved |
| C7 | release `clayos v0.1` | `TBD` — planned `scripts/verify-c7.sh` | not started |

## Why this order

C1 before C2 and C3, because a profile is a meta-package and there is nothing to install
until the packages exist. **L1..L6 immediately after C2**, because the learning track needs a
working desktop profile to launch from and a `clayos-learn` meta-package to fill in — putting
it later would mean either building the track against nothing or reworking C2 when it lands.
C3 after L6, because the server profile is the next independent product surface and the
learning track is a larger consumer of attention than one more profile. C4 before C5, because
an ISO that installs packages from a repository the project does not yet have would be an ISO
that cannot install. C5 before C6, because the migration must be rehearsable from the ISO
before it touches the live server. L7 rides inside C5 as the second ISO rather than a separate
build. C6 is optional and must never be inferred from progress: it needs a human saying yes.

The cost of this order is stated rather than hidden: the learning track is larger than C1..C5
together, so `clayos v0.1` takes noticeably longer than the C-milestones alone would suggest.
That is the user's trade and it was made knowingly.

## C0 — Foundation, in detail

What it delivers: this README, `docs/decisions/0001-blend-not-distro.md`, this roadmap, a
pinned reproducible build environment, and `scripts/verify-c0.sh`.

```sh
scripts/verify-c0.sh
```

The gate performs six checks, each of which can fail on its own:

| # | Check | What fails it |
|---|---|---|
| C0.1 | working tree is clean and committed | an uncommitted or untracked file — the gate tests a clean clone, so an uncommitted change is invisible to it |
| C0.2 | image build from a **clean clone in a temp dir** | the clone does not contain what the Dockerfile needs; `build-env/Dockerfile` fails to build |
| C0.3 | toolchain smoke inside that image | lintian, mmdebstrap, `lb`, or `dpkg-buildpackage` fails to run, or prints no version, or does not produce its output |
| C0.4 | `shellcheck` on `scripts/*.sh` | any shell warning or error, at severity `style` and above |
| C0.5 | every relative link in every `*.md` resolves | a link to a file that does not exist — including one that exists only on this machine and not in the clone |
| C0.6 | docker safety | the set of non-`clayos-` containers, images, volumes or networks on the host is different after the gate than before it |

C0.6 is the check that matters most on this host: it is the user's 24/7 home server, running
Immich and Nextcloud, and the build must be provably harmless to it.

## C1 — Meta-packages, in detail

What it delivers: `packages/clayos-base`, `packages/clayos-desktop`, `packages/clayos-server`
and `packages/clayos-learn`, each a meta-package that only Depends and Recommends and ships
nothing but `/usr/share/doc`.

```sh
scripts/verify-c1.sh
```

| # | Check | What fails it |
|---|---|---|
| C1.1 | working tree clean; all four packages build with `dpkg-buildpackage` from a clean clone | a package that does not build, or a change that was never committed |
| C1.2 | every package name in every `Depends`/`Recommends` exists in the trixie index | a name that does not resolve — a guess is a failure, not a warning |
| C1.3 | lintian: zero errors and zero warnings | any tag, unless a `debian/*.lintian-overrides` file states why it is suppressed |
| C1.4 | each profile installs into a fresh `debian:trixie` container with every dependency resolved from the real archive | an unresolvable dependency, a dependency policy that has to be worked around, or a size that grows without being noticed |
| C1.5 | `apt-get autoremove --purge` restores the container's dpkg state exactly | a meta-package that took a package with it, or left one behind |
| C1.6 | docker safety, unchanged from C0 | the user's own containers being touched |

## L2 — The Family app, in detail

What it delivers: the package `clayos-family`, pulled in by `clayos-learn`. A kid is a
NORMAL Linux account the parent creates in the app, with an age group and a language. The
parent's choices live in `/etc/clayos/family/kids.d/<user>.json`, and EVERY change goes
through ONE root helper, reached through `pkexec` and a polkit action. The GUI and the CLI
are two faces of ONE backend, so the command line can do everything the window can.

The point of the milestone is that a toggle is ENFORCED BY THE SYSTEM, not by hiding an
icon. So each toggle has a mechanism that does not need the hub, the GUI or the CLI to be
running.

| toggle | values | what enforces it |
|---|---|---|
| each app | allowed / blocked | a POSIX ACL on the app's executable for that user, and the hub hides it |
| the internet | on / filtered / off | an `nftables` table, by the user's uid |
| installing software | no / yes | a polkit rule that denies PackageKit to that user |
| the terminal | no / yes | an ACL on every installed terminal emulator, and no shell on the text consoles |
| screen time | minutes per day, or unlimited | a root systemd timer that counts the session and ends it at the limit |
| the AI | off / local only / remote allowed | stored and exposed by the API now; the NETWORK enforcement arrives in L6, and the UI says so |

```sh
scripts/verify-l2.sh
```

The gate boots the image and measures the enforcement from INSIDE it: a parent and two kids,
one strict and one permissive, and for EVERY toggle the forbidden action as the strict kid
is blocked, the same action as the permissive kid works, and the parent is unaffected. It
then proves each check can fail: 22 mutations, one boot pair each, every one of them breaks
its named check (`scripts/l2-mutation-proof.sh`). Full record in `docs/family/` and the
L2 report.

The model and the API are written down in [docs/family/family-api.md](family/family-api.md), and that
file is the contract: L3..L6 call the modules it names and nothing else.

## Ground rules for every milestone

- Free model only.
- One commit per deliverable, with a measured commit message.
- Never weaken a gate.
- No push and no tags from the build agent; the supervisor pushes.
- Nothing is installed on the host. Everything happens in `scripts/in-build-env.sh`.
- Only containers and images named `clayos-*`, always `--rm`, `--memory 4g --cpus 2`, never
  `-p`. `docker system|image|volume|network prune` are forbidden outright.
- If a milestone's hardware test cannot run on the build host, the gate reports it as a
  **SKIP with the measurement that proves it is a host limit** — never as a PASS.
- **Never design to the build host.** It is an i7-3610QM with no GPU. Where a feature cannot
  be exercised on it, the gate tests the decision logic against simulated hardware profiles
  and says which real-hardware confirmation is still owed — see ADR 0002.