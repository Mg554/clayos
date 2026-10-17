# CLAYOS roadmap

Milestones C0 → C7, in order, each with the gate that decides whether it is done. The
milestone list is the project; C0 is the current one.

A milestone is done when its gate command runs **on the build host** and exits 0. A gate is
never weakened to make a milestone pass — if a gate is wrong, the gate is fixed or replaced
in its own commit, and the replacement must be at least as strict.

`TBD` means the gate command does not exist yet. It is written here so the shape of the
milestone is agreed before it is built, and it is **not** a claim that anything has been
verified.

| # | Milestone | Gate command | Status |
|---|---|---|---|
| C0 | Foundation | `scripts/verify-c0.sh` | **the gate exists; see C0 below** |
| C1 | meta-packages `clayos-base`, `clayos-desktop`, `clayos-server` | `TBD` — planned `scripts/verify-c1.sh` | not started |
| C2 | desktop profile (sway, waybar, foot, greetd, PipeWire, NetworkManager; Wi-Fi tested in QEMU with `mac80211_hwsim` + `hostapd`) | `TBD` — planned `scripts/verify-c2.sh` | not started |
| C3 | server profile (Immich compose under systemd, restic backup **and a restore test**, Netdata, nftables, unattended-upgrades, SSH hardening) | `TBD` — planned `scripts/verify-c3.sh` | not started |
| C4 | signed apt repository for `clayos-*` | `TBD` — planned `scripts/verify-c4.sh` | not started |
| C5 | preseeded live-build ISO with profile choice | `TBD` — planned `scripts/verify-c5.sh` | not started |
| C6 | migrating the real server — **OPTIONAL, only with the user's explicit approval** | `TBD` — planned `scripts/verify-c6.sh` | not started, not approved |
| C7 | release `clayos v0.1` | `TBD` — planned `scripts/verify-c7.sh` | not started |

## Why this order

C1 before C2 and C3, because a profile is a meta-package and there is nothing to install
until the packages exist. C2 and C3 in either order, because they share `clayos-base` and
nothing else. C4 before C5, because an ISO that installs packages from a repository the
project does not yet have would be an ISO that cannot install. C5 before C6, because the
migration must be rehearsable from the ISO before it touches the live server. C6 is optional
and must never be inferred from progress: it needs a human saying yes.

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