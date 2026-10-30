# CLAYOS history — every pushed commit, by milestone

This page names every commit pushed to `main` since the first one, grouped by the milestone it
belongs to, with the major change it made in plain words. The commits themselves are **not
rewritten** (their IDs are cited by the gate logs, the reports and the walkthrough book), so this
page is the readable index. Each milestone also has an annotated git tag on the commit that was
pushed when its gates were green: `git show c2`, `git log c1..c2`.

How to read a row: **kind** is one of `change` (the product), `fix` (a defect found and repaired),
`test` (a failing proof written BEFORE the fix: the tester's commit), `gate` (the checks that judge a
milestone), `docs` and `chore`.

| Tag | Pushed | Commits | What the milestone delivered | Gates green at the push |
|---|---|---|---|---|
| `c0` | 2026-10-17 | 14 | The project's ground rules: what CLAYOS is (a Debian blend, not a distribution), the licence, the roadmap, the build container, the first gate | C0 13/13 |
| `c1` | 2026-10-18 | 36 | The four base packages (`clayos-base`, `-desktop`, `-server`, `-learn`) build the Debian way, install and uninstall cleanly | C0 13/0 · C1 31/31 |
| `c2` | 2026-10-20 | 98 | The sway desktop profile, Arabic and English, built rootless and booted in QEMU; no root on the host | C0 13/0 · C1 33/0 · C2 58/0 |
| `l1` | 2026-10-21 | 14 | CLAYOS Learn hub: age groups, bilingual (RTL Arabic), local progress store | C0..C2 green · L1 64/0 |
| `l2` | 2026-10-22 | 38 | The Family app: per-child app blocking (kernel ACLs), internet off/filtered/on (nftables), screen time | C0..L1 green · L2 61/0, 22/22 mutations bite |
| `l3` | 2026-10-28 | 90 | The best existing learning apps (GCompris, Tux Paint, KTouch, KTurtle, KBruch, KGeography, Thonny, Marble, Kiwix), age-grouped, in Arabic for a child | C0 13/0 · C1 44/0 · C2 59/0 · L1 70/0 · L2 71/0 · L3 91/0 + 2 human-signed |
| `l4-phase-a` | 2026-10-30 | 30 | The L3 reviews' fixes: the hub launches apps in the child's language (also through assistive technology), Thonny's real program is blockable, one shared "no host root" rule that reads commands like the shell, Thonny's first run and the Arabic locale line exactly right | C0 13/0 · C1 44/0 · C2 61/0 · L1 72/0 · L2 71/0 · L3 97/0 + 2 human-signed |

## The milestones in more detail

**C0 — the ground rules.** README, ADR 0001 (a Debian *blend*: Debian's packages plus CLAYOS's own
meta and configuration packages, updates straight from Debian), MIT licence, the roadmap with a gate
per milestone, a pinned build container, and `verify-c0.sh`.

**C1 — the base packages.** Four packages built with `dpkg-buildpackage` as an ordinary user, linted,
installed and purged in a clean container; a "nothing left behind" rule computed as a seeded dependency
closure. The bootloader and Xorg were kept out of the base on purpose.

**C2 — the desktop.** The sway profile with Arabic and English, images built without root on the host
(`mkfs.ext4 -d` in the build container) and booted with QEMU; the "no host privilege" check was born
here, after a worker reached for `sudo` twice.

**L1 — the Learn hub.** A GTK 4 hub listing apps by age group (الصغار، المستكشفون، الصانعون، الكبار),
right-to-left Arabic, a local SQLite progress store.

**L2 — the Family app.** Per-child blocking of apps with kernel ACLs, internet off / filtered / on with
nftables, screen-time limits; every check proven by a deliberate break that must turn it red.

**L3 — real learning apps.** Measured before chosen; Arabic proven per app from the app's own
translation catalogue; the system locale `ar_JO.UTF-8` generated so Arabic really reaches a child's apps;
Thonny's Arabic first run; the hub hides apps that are not installed.

**L4 Phase A — the L3 reviews' fixes.** Four missions, each tested first by one free model, coded by
another and judged by a third: the hub finally launches the apps it lists (it never did), blocking
Thonny locks its real program, the "no host root" check reads each line as the shell would, and
Thonny's settings path and the Arabic locale line are exactly right.

### C0 commits (14)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `8693dc0` | 2026-10-17 | chore | Ignore build outputs so no binary can enter history |
| 2 | `cb2ad7e` | 2026-10-17 | docs | README states what CLAYOS is and is not, and what exists |
| 3 | `b1a4e51` | 2026-10-17 | docs | ADR 0001 — blend not distribution, with out-of-scope named |
| 4 | `a7ef618` | 2026-10-17 | docs | ROADMAP — C0..C7 with a gate command each, TBD where none exists |
| 5 | `30b121f` | 2026-10-17 | docs | LICENSE is a placeholder granting nothing; question sent to supervisor |
| 6 | `2206a44` | 2026-10-17 | docs | LICENSE — MIT, Copyright (c) 2026 Mg554 (supervisor decision C0-1) |
| 7 | `e92d14e` | 2026-10-17 | docs | README licence section now matches the real licence |
| 8 | `f190d82` | 2026-10-17 | change | Build: build-env/Dockerfile — Debian trixie pinned by DIGEST, not by tag |
| 9 | `c341990` | 2026-10-17 | change | Build: in-build-env.sh — run one command in a disposable, limited, clayos-* container |
| 10 | `0fdca79` | 2026-10-17 | change | Build: c0-toolchain-smoke.sh — make each tool produce output, not just a version |
| 11 | `0987a0a` | 2026-10-17 | fix | Make c0-toolchain-smoke.sh clean at shellcheck severity style |
| 12 | `2f23325` | 2026-10-17 | gate | Build: verify-c0.sh — the C0 gate, six independently failable checks |
| 13 | `d7340f7` | 2026-10-17 | fix | Silence SC2317 on the trap cleanup, with the reason recorded |
| 14 | `85127b1` | 2026-10-17 | fix | The gate's own summary counted the wrong thing and said so plainly |

### C1 commits (36)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `f4b7a3f` | 2026-10-17 | docs | Add the learning track (LEARNING-PLAN.md), copied verbatim |
| 2 | `3ada0d4` | 2026-10-17 | docs | ROADMAP gains the learning track in the approved order |
| 3 | `a7461dc` | 2026-10-17 | docs | ADR 0002 — hardware-agnostic, with the firmware/microcode/GPU consequences |
| 4 | `a1a1ce7` | 2026-10-17 | fix | .gitignore would have un-tracked the written reason for every lintian override |
| 5 | `2ccaf04` | 2026-10-17 | change | Build: clayos-base — the base profile every CLAYOS machine needs |
| 6 | `fb4f6eb` | 2026-10-17 | fix | Debhelper-build-stamp was committed; the gitignore pattern could not match it |
| 7 | `7efd2fd` | 2026-10-17 | change | Build: clayos-desktop — a complete Wayland workstation, all three GPU vendors |
| 8 | `3e2bab7` | 2026-10-17 | change | Build: clayos-server — containers, restic, a firewall, and monitoring that Debian ships |
| 9 | `5a2f7c8` | 2026-10-17 | change | Build: clayos-learn — a placeholder that fixes the profile name now |
| 10 | `32efdaf` | 2026-10-17 | fix | One Wi-Fi backend (wpa_supplicant), recorded in ADR 0003 |
| 11 | `6ded8b0` | 2026-10-17 | fix | Five gate bugs found by running verify-c1.sh, one of them serious |
| 12 | `8c28ca2` | 2026-10-17 | fix | Remove firmware-broadcom, which does not exist in trixie — the gate caught it |
| 13 | `e8dbf29` | 2026-10-17 | fix | Resolve the install chain from the packages' own Depends, not a hard-coded pair |
| 14 | `bd506e4` | 2026-10-17 | docs | README now lists four profiles and says what "built" does and does not mean |
| 15 | `0a94b5a` | 2026-10-17 | fix | Use $PROG in c1-install-check.sh, which the C0 gate's shellcheck caught |
| 16 | `edad322` | 2026-10-17 | fix | 11 shellcheck findings in the C1 scripts, all caught by the C0 gate |
| 17 | `9674ae2` | 2026-10-17 | fix | C0's success message was a claim about the whole project that stopped being true |
| 18 | `1893b3e` | 2026-10-18 | fix | CRITICAL fix: the C1 gate reported FAILURE and exited 0 — a pipeline would accept it |
| 19 | `a95ee65` | 2026-10-18 | fix | Verify-c0.sh had the signal-trap bug the supervisor found in verify-c1.sh |
| 20 | `9bc2cd9` | 2026-10-18 | fix | C1.2 passed a package that cannot be installed — found by its own mutation proof |
| 21 | `d3f8ec4` | 2026-10-18 | fix | C1.5 asked dpkg for a file list, and dpkg never sees what a script wrote |
| 22 | `33e818b` | 2026-10-18 | fix | Remove containers by NAME, and make an interrupted C1 gate clean up after itself |
| 23 | `d7f3c81` | 2026-10-18 | change | C1.5: four measured defects in the install/remove check, one of them mine |
| 24 | `dc2d765` | 2026-10-18 | change | C1.5: the runtime-file exclusion is four paths, not six |
| 25 | `9288b24` | 2026-10-18 | change | C0.6/C1.6: the container-removal-by-name check could never fail |
| 26 | `505055f` | 2026-10-18 | change | C1.5: the filesystem check hid the file it exists to catch |
| 27 | `b60928f` | 2026-10-18 | change | C1.5: correct the stated cause of the broken awk filter |
| 28 | `fbf7668` | 2026-10-18 | change | C1.5: name the unowned files in the failing line itself |
| 29 | `3d9aa1e` | 2026-10-18 | change | C1.4: say WHY the install failed, not just that it did |
| 30 | `c4f5cbc` | 2026-10-18 | change | C1.5: three more Debian runtime files, measured, in the exclusion list |
| 31 | `0f20beb` | 2026-10-18 | change | C1.5: an unterminated dump was swallowing the residue check's own verdict |
| 32 | `1c8ae12` | 2026-10-18 | change | C1.5/C1 packages: bootloader and Xorg out of base, bcache-tools out of server |
| 33 | `78458b7` | 2026-10-18 | change | C1.5: the residue rule is a seeded closure, per supervisor note 10 |
| 34 | `f89e97b` | 2026-10-18 | change | C1.5: seeds keyed on arch-stripped names, the same mismatch one step earlier |
| 35 | `469d2e3` | 2026-10-18 | change | C1.5: unit-test the closure on graphs apt will not let us build |
| 36 | `7b8db83` | 2026-10-18 | gate | Run the closure unit test from the gate, and fail on a test that ran nothing |

### C2 commits (98)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `5b0cf30` | 2026-10-18 | docs | The record — C0 13/13, C1 31/31 accepted at 7b8db83, C2 in progress |
| 2 | `eeb913e` | 2026-10-18 | gate | Image builder for the gate — a partitioned raw disk with GRUB for BIOS |
| 3 | `519c3c8` | 2026-10-18 | change | Split the image build by what each half can actually do |
| 4 | `d5738df` | 2026-10-18 | change | Stage the rootfs container-local, then copy it out |
| 5 | `eb1327e` | 2026-10-18 | change | Name apt in the mmdebstrap include list instead of assuming --variant=essential provides it |
| 6 | `51eaae3` | 2026-10-18 | change | Copy the .debs into the staged tree and install them from there |
| 7 | `b912078` | 2026-10-18 | change | Copy the staged tree out with tar, not rsync |
| 8 | `b93652c` | 2026-10-18 | change | Create the staging target, not just its parent |
| 9 | `0d14c78` | 2026-10-18 | change | Grub-install lives in grub2-common in trixie, not grub-common |
| 10 | `6b336a3` | 2026-10-18 | change | Build the image rootless; delete the privileged script that did it with sudo |
| 11 | `5e12a80` | 2026-10-18 | change | E2fsprogs in the toolchain image, for mkfs.ext4 -d |
| 12 | `b940001` | 2026-10-18 | change | Hand the staged tree back on a trap, not only at the end |
| 13 | `3c8df7f` | 2026-10-18 | change | E2fsprogs in the install list, not only in the comment |
| 14 | `bbd804f` | 2026-10-18 | change | Hand the IMAGE back too, not only the staging tree |
| 15 | `6c8604e` | 2026-10-18 | change | The handover chowns $image, not ${3:-} |
| 16 | `2bfd549` | 2026-10-18 | change | Clayos-desktop-config — the desktop, configured by drop-ins and one divert |
| 17 | `fe8abf7` | 2026-10-18 | gate | The guest self-test and the gate that boots it |
| 18 | `58c60e5` | 2026-10-18 | change | The C2.0 rule is command position, not the word |
| 19 | `0c0a020` | 2026-10-18 | change | Install clayos-desktop-config with the profile |
| 20 | `934c8d3` | 2026-10-18 | change | Mako-notifier, and the two binaries the keybindings call |
| 21 | `4929cbe` | 2026-10-18 | change | Divert in postinst and ship a template, not the file |
| 22 | `8be333a` | 2026-10-18 | fix | Fix greetd diversion (preinst/postinst/postrm), waybar config via -c/-s, Arabic fontconfig |
| 23 | `7b6a379` | 2026-10-18 | change | Drop override_dh_install, all files now regular and in .install file |
| 24 | `746a124` | 2026-10-18 | change | Ensure etc/greetd/config.toml exists as conffile (not template) |
| 25 | `4bf13df` | 2026-10-18 | change | Automatic handover trap in in-build-env.sh for --root runs |
| 26 | `4490909` | 2026-10-18 | change | Disable swaybar (one bar), add Arabic fontconfig, fix greetd diversion postrm |
| 27 | `890b08b` | 2026-10-18 | change | In-build-env.sh: hand the bind mount back from INSIDE the container |
| 28 | `732a249` | 2026-10-18 | change | Build-env: install config-package-dev in the toolchain image |
| 29 | `7794f2d` | 2026-10-18 | change | Clayos-desktop-config: displace greetd's config with config-package-dev |
| 30 | `c189f17` | 2026-10-18 | change | Put the self-test unit in the image, and boot to the default target |
| 31 | `0c16de1` | 2026-10-18 | change | Clayos-desktop-config: the prerm placeholder, and the check that proves it |
| 32 | `1dfd1e6` | 2026-10-18 | change | Clayos-c2-divert-check: print the greetd directory and the diversions at every step |
| 33 | `917e808` | 2026-10-18 | change | Clayos-c2-divert-check: the reinstall path was the HOST path, not the chroot's |
| 34 | `c20591e` | 2026-10-18 | gate | Selftest: report the guest's own journal when a check fails, and stop measuring a race |
| 35 | `8e2d3de` | 2026-10-18 | gate | Selftest: read sway's socket instead of su, and measure the bars |
| 36 | `116c068` | 2026-10-19 | gate | Verify-c2: a comment inside a backslash-continued command ended it |
| 37 | `14c66c9` | 2026-10-19 | change | C2.9: compare NORMALISED network snapshots, and prove the comparison still bites |
| 38 | `464aff1` | 2026-10-19 | change | Greetd: the greeter's account is _greetd, and the build now asserts it exists |
| 39 | `dedfcbd` | 2026-10-19 | change | CLAYOS: greetd's PAM stack needs the login package, and the build checks both |
| 40 | `e3cecd0` | 2026-10-19 | change | CLAYOS: a login through the greeter, and the two lines that were missing |
| 41 | `67b9b42` | 2026-10-19 | change | CLAYOS: the portal as a user unit, and no `su` in a diagnostic |
| 42 | `94d9520` | 2026-10-19 | change | CLAYOS: stop shadowing the portal's own systemd unit |
| 43 | `8653baf` | 2026-10-19 | change | CLAYOS: start the portal from sway, with the user bus |
| 44 | `68dfb7f` | 2026-10-19 | change | CLAYOS: the portal check reads systemd, not pgrep |
| 45 | `dca1564` | 2026-10-19 | change | Jq-based JSON parsing, audio device, hard timeout, and three new checks |
| 46 | `33169bd` | 2026-10-19 | change | The remaining named checks - screenshots, Wi-Fi, uninstall, password leak |
| 47 | `1274d56` | 2026-10-19 | change | The Wi-Fi test needs iproute2 and iputils-ping in the image |
| 48 | `a68ede9` | 2026-10-19 | change | Assert wpa_supplicant, and move the PHY into the namespace |
| 49 | `44e1dd5` | 2026-10-19 | change | The Wi-Fi checks have to be able to fail (supervisor note C2-15 items 1 and 2) |
| 50 | `a9bad10` | 2026-10-19 | change | The uninstall checks measure the right thing and are named apart |
| 51 | `4b6d052` | 2026-10-19 | change | The two boots come before the screenshots are read, and each has its own check |
| 52 | `324e4b3` | 2026-10-19 | change | A fresh image per boot, an executable PNG checker, and no duplicate names |
| 53 | `ecbac14` | 2026-10-19 | gate | The mutation-proof tool, and what it is for |
| 54 | `8359b47` | 2026-10-19 | gate | The host-side checks are proved against mutations, and the gate runs that proof |
| 55 | `4bba52e` | 2026-10-19 | change | CLAYOS: the swaynag bar, the locale and the Arabic line, each with a check |
| 56 | `2b469ca` | 2026-10-19 | change | CLAYOS: solid_color, the journal read with -o cat, and the locale by charmap |
| 57 | `f28aacb` | 2026-10-19 | change | CLAYOS: the swaynag bar, the locale and the Arabic line, each with its check |
| 58 | `55a2581` | 2026-10-19 | change | CLAYOS: waybar's three config bugs, and a check for the layout indicator |
| 59 | `4401325` | 2026-10-19 | change | The layout check reads JSONC, and the Wi-Fi waits for the SSID |
| 60 | `5ff2316` | 2026-10-19 | change | CLAYOS: a bar that is DRAWN, the Arabic where it is shaped, and the driver proved |
| 61 | `4299e24` | 2026-10-19 | gate | The gate measures the bar, the driver and the notification |
| 62 | `61fe40c` | 2026-10-19 | change | The layout check switches the layout, because the screenshot needs it |
| 63 | `9abc68b` | 2026-10-19 | change | Take the screenshot by its block, not by the name the host expects |
| 64 | `bd0ec10` | 2026-10-19 | change | Revert "C2: take the screenshot by its block, not by the name the host expects" |
| 65 | `65a065e` | 2026-10-19 | change | One graphics device per boot, and waybar's own words in the report |
| 66 | `023f151` | 2026-10-19 | change | Three measurements the supervisor asked for, before any more fixing |
| 67 | `38271ea` | 2026-10-19 | change | The session bus reaches waybar, and the tray module is gone |
| 68 | `daf2cea` | 2026-10-20 | change | The driver parser, the netns by PID, and the waybar config's comma |
| 69 | `1465303` | 2026-10-20 | change | The namespace has to EXIST before a PHY can be moved into it |
| 70 | `e0acdd9` | 2026-10-20 | change | Report EVERY error line in the session's journal, not only the ones that mention waybar |
| 71 | `85f7da2` | 2026-10-20 | change | The portal D-Bus activates has to be the Wayland one |
| 72 | `b20b8df` | 2026-10-20 | change | The portal alternative is set only when it exists |
| 73 | `cabd1cd` | 2026-10-20 | change | Measure the portal - the bus name, and its own words |
| 74 | `9e7f584` | 2026-10-20 | change | Mask the generic portal, which is the X11 one and hangs in a Wayland session |
| 75 | `aea6c01` | 2026-10-20 | change | Revert "C2: mask the generic portal, which is the X11 one and hangs in a Wayland session" |
| 76 | `4802f2a` | 2026-10-20 | change | Revert "C2: the portal alternative is set only when it exists" |
| 77 | `f20288e` | 2026-10-20 | change | Revert "C2: the portal D-Bus activates has to be the Wayland one" |
| 78 | `42e186d` | 2026-10-20 | change | The portal's frontend needs XDG_CURRENT_DESKTOP, and the fix is in the PACKAGE |
| 79 | `a86e4f2` | 2026-10-20 | change | The bar is measured as its own colour, across a full row at the top |
| 80 | `9c2d5e6` | 2026-10-20 | change | The PNG decoder was wrong, and the bar check was loosened to fit it |
| 81 | `b96c087` | 2026-10-20 | change | The second bar was an ORPHANED debug waybar, and the band check now sees it |
| 82 | `164f45e` | 2026-10-20 | change | The layout indicator was drawn in the bar's own colour, and the check never looked |
| 83 | `6c67a72` | 2026-10-20 | gate | The mutation's boot had two graphics devices, and the greeter landed on tty7 |
| 84 | `ab779ce` | 2026-10-20 | gate | The leaky-package mutation replaced the postinst, and that removed the displacement |
| 85 | `8599d9c` | 2026-10-20 | gate | Three mutations that did not bite, and one boot that was cut short |
| 86 | `7120fc6` | 2026-10-20 | change | The guest turns itself off when the self-test is done |
| 87 | `cc7c634` | 2026-10-20 | gate | A mutation that really stops the AP, because wpa=9 does not |
| 88 | `f361f00` | 2026-10-20 | gate | The AP mutation's pattern did not match the indented assignment, so it changed nothing |
| 89 | `cb2bc6b` | 2026-10-20 | gate | The gate has to build and know the C2 configuration package |
| 90 | `a2248ee` | 2026-10-20 | gate | The C2 configuration package's build dependency is installed in the container, because this gate's image does not have it |
| 91 | `9421174` | 2026-10-20 | change | Apt-get update before the build dependency, because the image carries no package lists |
| 92 | `ea9b9c3` | 2026-10-20 | gate | Revert "C1: the C2 configuration package's build dependency is installed in the container, because this gate's image does not have it" |
| 93 | `26a68cd` | 2026-10-20 | gate | C1 and C2: the gates build their OWN build image, from the clone's Dockerfile |
| 94 | `4c45ecd` | 2026-10-20 | gate | The build image is tagged by the hash of the clone's build-env/Dockerfile, like the other two gates |
| 95 | `6fc90dc` | 2026-10-20 | gate | The C2 scripts were breaking the C0 gate's shellcheck |
| 96 | `4abcbe5` | 2026-10-20 | change | Three silenced warnings hid dead code, and one of them lied |
| 97 | `aaac0a4` | 2026-10-20 | fix | Two of the shellcheck fixes changed behaviour, and the gate caught it |
| 98 | `1a97c5d` | 2026-10-20 | change | The third break of the lint cleanup - a case pattern that is MEANT to be a glob |

### L1 commits (14)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `54f152f` | 2026-10-21 | change | The record — C2 is done (58/58 at 1a97c5d) and L1 has started |
| 2 | `21f91b3` | 2026-10-21 | change | The CLAYOS Learn hub — a package, not a promise |
| 3 | `4ea5ce1` | 2026-10-21 | gate | The gate — the hub is measured, not assumed |
| 4 | `c09b3d3` | 2026-10-21 | gate | The hub did not open, and the gate said so — five real bugs |
| 5 | `285c3e7` | 2026-10-21 | change | The header is the titlebar, and the picture is found by its colour |
| 6 | `524cc1c` | 2026-10-21 | change | The ink check's argument order, and ONE header |
| 7 | `1781ae0` | 2026-10-21 | gate | The mutation harness — one mutation per boot, two boots each |
| 8 | `ef05b1b` | 2026-10-21 | gate | The mutation harness does not copy the staged tree |
| 9 | `2a8db65` | 2026-10-21 | gate | The mutation harness builds its image in the container |
| 10 | `5d6701c` | 2026-10-21 | gate | The restart check now measures the restart, and four mutations bite |
| 11 | `6c9e380` | 2026-10-21 | gate | The leaky-package mutation creates the directory it writes into |
| 12 | `75673d3` | 2026-10-21 | change | The purge check was not looking at anything |
| 13 | `eafeb06` | 2026-10-21 | change | A directory is not a leftover, and a conffile is kept until the purge |
| 14 | `e12e5e8` | 2026-10-21 | gate | The record — the hub is done, and the gate says so |

### L2 commits (38)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `8fb60e2` | 2026-10-22 | change | The profile is read and written in ONE transaction |
| 2 | `e134982` | 2026-10-22 | change | A deeply nested catalogue file is a malformed file, not a crash |
| 3 | `0edf9b5` | 2026-10-22 | change | A desktop id is a plain basename, or it is not an id |
| 4 | `e908209` | 2026-10-22 | gate | The check after the reboot is reported, and the gate requires it |
| 5 | `582cb6e` | 2026-10-22 | change | The hub's layout dump is private, like the progress store it describes |
| 6 | `a2543e7` | 2026-10-22 | change | The record — the Family app has started |
| 7 | `a583f17` | 2026-10-22 | gate | The hub's header is readable, and the gate MEASURES it |
| 8 | `6cff118` | 2026-10-22 | change | The Family app — one backend, a window on it, and a command line |
| 9 | `5732c39` | 2026-10-22 | gate | The mutation harness — the instrument that shows the checks bite |
| 10 | `cf78e2c` | 2026-10-22 | change | The enforcement measures what it says it measures |
| 11 | `02bbc7a` | 2026-10-22 | change | The model and the API, written down |
| 12 | `2d90f4a` | 2026-10-22 | change | The screen time counts what it says it counts |
| 13 | `f4c062c` | 2026-10-22 | gate | Two more named mutations, for the checks the counting and the purge added |
| 14 | `19eb2b4` | 2026-10-22 | change | The GUI measures itself, and the session is opened through PAM |
| 15 | `44502c7` | 2026-10-22 | change | The window is measured, and the measurement is checked |
| 16 | `b038d15` | 2026-10-22 | change | The chroot has no pseudo-terminal, and apt is told so |
| 17 | `2bb6ce9` | 2026-10-22 | gate | The build image has the PAM headers, so the gate helpers can be COMPILED |
| 18 | `bf694a8` | 2026-10-22 | change | The window opens, and the session is diagnosed |
| 19 | `23f7025` | 2026-10-22 | change | The window opens IN the session, and the session is one logind calls active |
| 20 | `e5c72b5` | 2026-10-22 | gate | The mutation harness goes back to 28 GB: it deletes its base image and clone |
| 21 | `7a45c68` | 2026-10-22 | change | The child-cannot-use-the-helper check measures the DIRECT path too |
| 22 | `2a092c1` | 2026-10-22 | change | The counter counts a session logind can actually name, and the seat is measured the way logind names it |
| 23 | `2a9e084` | 2026-10-22 | gate | The mutation harness answers for every check that has a mutation now |
| 24 | `7842c68` | 2026-10-22 | change | The counter asks logind for the properties logind has, and the harness stops hanging |
| 25 | `129664a` | 2026-10-22 | change | A stamp whose zone Python cannot read is read with the zone cut off |
| 26 | `ade4bdb` | 2026-10-22 | change | The counter reads logind's timestamps as NUMBERS, and counts with the monotonic clock |
| 27 | `b338602` | 2026-10-22 | change | The counter's diag asks the counter the questions it can answer now |
| 28 | `7ba8d71` | 2026-10-22 | change | The helper's refusal is measured on an account that EXISTS |
| 29 | `e30966a` | 2026-10-22 | gate | The firewall's set is written with commas, and the gate measures it |
| 30 | `77cb448` | 2026-10-22 | gate | The gate counts every check the guest reports, and says so |
| 31 | `6d85a9d` | 2026-10-22 | gate | The two checks the gate was not counting are in the gate's list now |
| 32 | `adc9dcf` | 2026-10-22 | fix | The fixture account is made the way the helper makes one, and says what happened |
| 33 | `a64d4fd` | 2026-10-22 | change | The missing comma breaks the check that has TWO members in the set |
| 34 | `d966f8f` | 2026-10-22 | docs | L2 is done at 6d85a9d -- 61 checks, all 22 mutations bite |
| 35 | `ee45599` | 2026-10-22 | change | The greeter's restore is an if, not an A && B \|\| C |
| 36 | `31b0be6` | 2026-10-22 | change | Clayos-family is built and installed with the rest |
| 37 | `bdbec4f` | 2026-10-22 | gate | The Arabic count the gate compares is the LEARN catalogue's, not the last line |
| 38 | `8b136e0` | 2026-10-22 | docs | The L2 line points at the green five-gate sequence (bdbec4f) |

### L3 commits (90)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `9f34e33` | 2026-10-23 | docs | The public walkthrough book, cleaned (20 files, through the L2 push) |
| 2 | `fa71737` | 2026-10-23 | docs | L3 in progress (curated age-grouped learning apps, gate planned verify-l3.sh) |
| 3 | `7021eb3` | 2026-10-23 | change | L3 Step 0: measured candidate survey for 11 apps (versions, sizes, Arabic coverage, network needs) |
| 4 | `6e20def` | 2026-10-23 | change | Clayos-learn-apps package with 8 catalogue entries; clayos-learn pulls it in |
| 5 | `c9d2efc` | 2026-10-23 | gate | Verify-l3.sh gate script; Arabic/RTL launcher wrappers for 8 apps; upstream patch docs for Tux Paint and Marble |
| 6 | `4c5049a` | 2026-10-23 | change | Add Kiwix (Recommends) with Arabic wrapper, test ZIM script, and upstream docs |
| 7 | `e9faeb5` | 2026-10-23 | fix | Fix shellcheck SC2002 in verify-l3.sh (useless cat) |
| 8 | `9209f66` | 2026-10-23 | change | Add clayos-learn-apps to OUR_PACKAGES so C1.2 closure check passes |
| 9 | `2c23779` | 2026-10-23 | gate | Move survey to docs/learn/apps-survey.md (corrected measurements: Kiwix 118/182, GCompris .qm details, coreutils proof, network = links not uses) |
| 10 | `f402c48` | 2026-10-23 | fix | Fix packaging (maintainer, homepage, Standards-Version); fix Arabic titles from .desktop files; delete unused wrappers |
| 11 | `1e00633` | 2026-10-23 | gate | Rewrite verify-l3.sh gate following L1/L2 pattern (guest selftest, proper locale, kid user, AT-SPI by PID, network via test host, ACL check, app count) |
| 12 | `0fdfb74` | 2026-10-23 | change | Add debian/copyright to clayos-learn-apps (fixes lintian E: no-copyright-file) |
| 13 | `5b9d5d1` | 2026-10-23 | fix | Fix changelog line length (lintian W: debian-changelog-line-too-long) |
| 14 | `7104da7` | 2026-10-23 | fix | Fix changelog trailer line format (lintian W: debian-changelog-line-too-long) |
| 15 | `b367848` | 2026-10-23 | fix | Fix changelog day of week (lintian W: debian-changelog-has-wrong-day-of-week) |
| 16 | `4ecd5d1` | 2026-10-23 | gate | L3 note-2 item D: make the seven wrong-reason gate checks measure the real thing |
| 17 | `1474ec2` | 2026-10-23 | change | L3 note-2 item B: no wrappers exist, so the upstream docs must not claim them |
| 18 | `b3913cc` | 2026-10-23 | change | L3 note-2 item C: record where every Arabic display name comes from |
| 19 | `8ca4f63` | 2026-10-23 | change | L3 note-2 item A: recount the shipped GCompris .qm, the commands shown |
| 20 | `76cc670` | 2026-10-23 | change | NOT4-1: filtered child's DNS goes to the resolver the parent chose, measured live |
| 21 | `e2a6900` | 2026-10-23 | change | NOT4-2: the enforcement dies with the family app, on a remove and on a purge |
| 22 | `aed6a6b` | 2026-10-23 | change | NOT4-3: the helper only runs for root, and only then believes PKEXEC_UID |
| 23 | `4ead107` | 2026-10-23 | change | NOT4-4: the family helper refuses an app id that is not a plain file name |
| 24 | `b28c861` | 2026-10-23 | change | NOT4-5: Arabic rides on LANGUAGE=ar, not on a test-image-only locale |
| 25 | `921bc2c` | 2026-10-23 | change | NOT5: the family cleanup lives in the sources and the helper, not the staging tree |
| 26 | `16fa847` | 2026-10-23 | change | NOT5-2: the staging tree is untracked for real this time |
| 27 | `12909be` | 2026-10-23 | gate | L2 selftest: the in-force purge check assigns what it counts, shellcheck clean |
| 28 | `36811fd` | 2026-10-23 | fix | NOT5 fix-up: the prerm's transient import writes no bytecode |
| 29 | `c5ad6a4` | 2026-10-23 | gate | L1 gate: build the package clayos-learn Depends on |
| 30 | `de40bc2` | 2026-10-23 | change | L1 image: the size follows the tree it carries |
| 31 | `10e352f` | 2026-10-23 | change | ONE image-size rule, in the shared builder (supervisor note 6) |
| 32 | `aa5faea` | 2026-10-23 | change | Make-rootfs: the size helper is found through the clone, not a $here |
| 33 | `6be6321` | 2026-10-23 | gate | L2 gate: build the package clayos-learn Depends on |
| 34 | `757db64` | 2026-10-23 | change | NOT7-1: the second-resolver drop says the family, not the word |
| 35 | `92595fe` | 2026-10-23 | change | NOT7-2: nft judges the ruleset at build time, over the whole matrix |
| 36 | `eb3acf8` | 2026-10-23 | change | NOT7-3: release-all takes the entries the policies name; the harness builds the closure |
| 37 | `63cc814` | 2026-10-23 | gate | The seven new L2 mutation arms sat in the wrong case |
| 38 | `213c67f` | 2026-10-23 | change | NET_ADMIN is opt-in; the nft test fails, never skips |
| 39 | `f57b330` | 2026-10-23 | change | The family machine re-applies its policies at boot |
| 40 | `98fe4f7` | 2026-10-23 | change | The 853-drop check reads the verdicts a real drop gives |
| 41 | `add1476` | 2026-10-23 | change | The udp drop verdict can come from the send itself |
| 42 | `c229e36` | 2026-10-23 | change | The boot re-apply is its own named check; label says where it ran |
| 43 | `6b0fd23` | 2026-10-23 | gate | The L3 gate boots, and counts what it must |
| 44 | `ebc8221` | 2026-10-23 | gate | The builder writes the default locale the gate reads |
| 45 | `cca1e48` | 2026-10-23 | gate | The L3 gate says the true cause, and the password port is wired |
| 46 | `5ce0c1e` | 2026-10-23 | gate | L3 selftest: checks are written in the shape the shared parser reads |
| 47 | `89a44a1` | 2026-10-23 | gate | L3 selftest: the login user's password is set, so greetd can log in |
| 48 | `6636e3d` | 2026-10-23 | gate | L3 gate: the password file is QEMU's input only, so it is not erased |
| 49 | `cdb86ad` | 2026-10-24 | gate | C2 selftest: the guest's /etc/default/locale must name a UTF-8 locale |
| 50 | `29ae9aa` | 2026-10-24 | gate | L3 gate: the locale check reads the builder's own read-back line |
| 51 | `875c671` | 2026-10-24 | gate | L3 selftest: five harness faults that r4 measured, so the apps are really launched |
| 52 | `8cb4f70` | 2026-10-24 | change | The Kiwix stub goes; measure the reader is installed and no content is bundled |
| 53 | `ece151e` | 2026-10-24 | gate | L3 mutation proof: a mutation is proven only when every named check fails |
| 54 | `51bd17f` | 2026-10-24 | gate | L3 mutation proof: the .zim a mutation creates is removed by name afterwards |
| 55 | `7cd92b1` | 2026-10-24 | gate | Gates and mutation tools: the guest password is QEMU's input only, and never a fixed string |
| 56 | `125646b` | 2026-10-24 | gate | L3 selftest: r5's faults - the language never reached the app, and two checks read a shape that does not exist |
| 57 | `d22fdbb` | 2026-10-24 | gate | L3 selftest: grim gets its own region format, and AT-SPI its desktop index |
| 58 | `7e9ab01` | 2026-10-24 | gate | L3 selftest: the screenshot is the app's own window, and the Arabic probe says what it saw |
| 59 | `cb4bfa8` | 2026-10-24 | gate | L3 selftest: the AT-SPI probe walks children by index and says how much it walked |
| 60 | `c02aca8` | 2026-10-25 | gate | L3 selftest: the Arabic proof must be the app&#39;s OWN .mo, not framework words |
| 61 | `f9c1efa` | 2026-10-25 | gate | L3 selftest: the kbruch DIAG measures the LOADING, not the guess |
| 62 | `db931a3` | 2026-10-25 | gate | L3 selftest: tuxpaint&#39;s own 30-second lock is waited out, not bypassed |
| 63 | `3ce1d64` | 2026-10-25 | gate | L3 selftest: the a11y probe retries for 14s and says how long it took |
| 64 | `4449a79` | 2026-10-25 | gate | L3 selftest: an already-purged disk measures the persistence, honestly |
| 65 | `6fee935` | 2026-10-25 | gate | L3 selftest: the earlier purge is MEASURED by a marker, not assumed |
| 66 | `f2d16dd` | 2026-10-25 | gate | L3 selftest: the carrier DIAG launches kbruch again (r10 started nothing) |
| 67 | `55e9040` | 2026-10-25 | gate | L3 selftest: the splash is not the app; the uncheckable is SAID, not passed |
| 68 | `c0414ee` | 2026-10-25 | gate | L3 selftest: a msgstr other apps' .mo files also have is not proof |
| 69 | `8a6ae4d` | 2026-10-25 | gate | L3 selftest: the .mo loader's death measured to its root cause |
| 70 | `c49be42` | 2026-10-25 | change | Clayos-base ships the product's one generated Arabic locale (note 14 item 1) |
| 71 | `8e4b956` | 2026-10-25 | gate | L3 selftest: r12's flat shots were the LOCK SCREEN - swayidle stopped, swaylock verdict before every shot (note 15) |
| 72 | `485a55f` | 2026-10-25 | gate | Verify-c1: the package builds need --root --net-admin (72595fe/92595fe's nft assertion) |
| 73 | `2a30d6d` | 2026-10-25 | change | Clayos-base: the purge-time keep is a recorded contract, not a comment (note 14 item 1) |
| 74 | `c894898` | 2026-10-25 | change | Clayos-family: the nft ruleset test skips loudly when unprivileged, is mandatory under CLAYOS_REQUIRE_NFT_TEST=1, respects nocheck (note 16) |
| 75 | `38f973e` | 2026-10-25 | gate | Gate wiring for note 16: revert 485a55f, keep C1 unprivileged; verify-l2/l3 set CLAYOS_REQUIRE_NFT_TEST=1 |
| 76 | `52e2942` | 2026-10-25 | gate | L3 gate: measures the note-14 carrier and the declared locale (steps 2-4); extra-locale-line mutation added |
| 77 | `e1f4ddb` | 2026-10-25 | gate | Verify-l3: the expected-check lists follow the check's note-14 rename |
| 78 | `350a607` | 2026-10-25 | gate | L3 selftest: KTouch's Arabic proof falls back to its window title (note 17 item 1) |
| 79 | `062b549` | 2026-10-26 | gate | L3 gate: a HUMAN verdict for the two signed-off screenshot checks (note 17 item 2) |
| 80 | `bef3e84` | 2026-10-27 | change | Clayos-learn-apps 3.1: Thonny speaks Arabic at an Arabic child's first run (note 17 item 3) |
| 81 | `65e1831` | 2026-10-27 | change | Clayos-learn-apps 3.2: thonny back to Recommends, TryExec guard (note 18) |
| 82 | `41acb8c` | 2026-10-27 | change | Clayos-learn-apps 3.3: TryExec belongs only to [Desktop Entry] (note 19 item 1) |
| 83 | `54a2186` | 2026-10-27 | change | The hub's catalogue hides an entry whose TryExec program is missing (note 19 item 2) |
| 84 | `ae33906` | 2026-10-27 | gate | L3 proofs: the bench rootfs is chrooted through a quoted path (verify-l1 L1.0) |
| 85 | `2aad370` | 2026-10-27 | change | C2.0/L1.0: the chroot clause reads the target, not the spelling (note 20) |
| 86 | `6051457` | 2026-10-27 | change | C2.0/L1.0: a chroot matches as a WORD, not as a first command (note 21) |
| 87 | `642604f` | 2026-10-27 | change | C2.0/L1.0: the word rule no longer excludes "/" -- /usr/sbin/chroot caught (note 22) |
| 88 | `2d1fa8e` | 2026-10-28 | change | C0.4: shellcheck is clean again, each finding fixed at its cause (note 23) |
| 89 | `0d19db0` | 2026-10-28 | gate | C1.3 and L2: a changelog date, and a guest check the L2 gate did not count |
| 90 | `7395699` | 2026-10-28 | docs | Walkthrough book: the L3 chapter and timeline (Oct 23-28) |

### L4-PHASE-A commits (30)

| # | commit | date | kind | change |
|---|---|---|---|---|
| 1 | `bbef525` | 2026-10-30 | docs | L3 done (91/0 + 2 human-signed at 0d19db0), L4 in progress |
| 2 | `c37e61e` | 2026-10-30 | test | A2 — a blocked Thonny must lock /usr/bin/thonny, not only its wrapper |
| 3 | `b521a86` | 2026-10-30 | change | A blocked app loses the program TryExec names too -- Thonny's real binary, not only its wrapper |
| 4 | `5468725` | 2026-10-30 | test | A3 -- one shared host-privilege rule both gates call; 21 probes, clean tree, delete-only allowances |
| 5 | `9b23c22` | 2026-10-30 | change | C2.0 and L1.0 call ONE host-privilege rule that reads commands, not spellings |
| 6 | `bd4baa5` | 2026-10-30 | test | A3 rework -- the judge's A3.4a-f as probes, the mention policy pinned |
| 7 | `10c067c` | 2026-10-30 | change | A3 rework: the rule reads whole shell words; data skips per command; exact allowances |
| 8 | `4f8dd3c` | 2026-10-30 | test | A3 rework 2 -- a `--` between trap/eval/-c and its code does not make the code data (the re-judge) |
| 9 | `48154d7` | 2026-10-30 | change | A3 rework 2: a `--` is skipped when looking for the runner; the L2 allowance prints the spelling its regex allows |
| 10 | `75dbd29` | 2026-10-30 | test | A4 -- the four LOW items of the L3 reviews, each failing on today's code |
| 11 | `b32eeb1` | 2026-10-30 | test | A4 follow-up -- an ACTIVE "ar_JO.UTF-8 UTF-8 # note" line is not an enabled locale |
| 12 | `8005936` | 2026-10-30 | change | Thonny-first-run seeds the file Thonny itself reads, and never writes through a symlink |
| 13 | `baa6a0e` | 2026-10-30 | change | Clayos-base's postinst enables ar_JO as exactly two fields -- a trailing note no longer hides it |
| 14 | `e35c4c2` | 2026-10-30 | gate | Verify-l3 runs the pre-boot proofs and the A4 host proofs as named, counted checks |
| 15 | `333e1b7` | 2026-10-30 | test | A4 rework -- Thonny's path to the letter, no final newline, the gate's proofs can fail |
| 16 | `eda28f9` | 2026-10-30 | test | A4 rework -- postinst-append-dropped removes only the append line; the postinst must still parse |
| 17 | `43b3ead` | 2026-10-30 | gate | A4 rework: ~name in THONNY_USER_DIR, a locale.gen without a final newline, the gate's proof runner |
| 18 | `d95268d` | 2026-10-30 | test | A4 rework -- the tester's scripts are shellcheck-clean (C0.4); no behaviour change |
| 19 | `d0de7da` | 2026-10-30 | gate | A4 rework: the gate's proof runner is shellcheck-clean (C0.4) |
| 20 | `47cf829` | 2026-10-30 | test | A4 rework 2 -- the enabled declaration ends with a newline (P10/P11); the gate's proof block fails by name with its runner gone (G2) |
| 21 | `0689603` | 2026-10-30 | gate | A4 rework 2: the declaration always ends with a newline; verify-l3 fails the three proof checks when its runner does not load |
| 22 | `7311814` | 2026-10-30 | test | Add tests, probe lines, named mutations, guest checks and gate required-list entries for hub app launch and Arabic carrier |
| 23 | `298d3ac` | 2026-10-30 | change | The hub launches the app a catalogue row names, in the learner's language |
| 24 | `469b689` | 2026-10-30 | test | A1 follow-up -- the real launcher hands the desktop file to Gio with the child's environment |
| 25 | `be234f9` | 2026-10-30 | change | A1 follow-up: the real launcher hands the desktop file to Gio, not a split Exec line |
| 26 | `553e3d1` | 2026-10-30 | change | A launch Gio reports as failed is a LaunchError (the calm message), not silence; launch.py ends with a newline (the judge's two holes) |
| 27 | `33e0eb6` | 2026-10-30 | test | A1 follow-up -- every hub environment in test_launch_gio carries HOME |
| 28 | `31af717` | 2026-10-30 | gate | The seed proof runs with repo = bench (as verify-l3 calls it); a proof that stops early reports its last line |
| 29 | `593b530` | 2026-10-30 | test | A1 follow-up -- the AT-SPI probe uses the Action interface Atspi really has |
| 30 | `30e9eae` | 2026-10-30 | change | A1 follow-up: a hub row is a button, so AT-SPI has an action to activate it |
