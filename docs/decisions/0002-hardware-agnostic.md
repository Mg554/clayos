# 0002 — CLAYOS is hardware-agnostic

Status: **accepted (C1, 2026-10-17)**

Supersedes nothing. Extends [0001](0001-blend-not-distro.md), which decided *what* CLAYOS is
built on; this decides what it must run on.

## Context

The machine CLAYOS is developed on is an Intel Core i7-3610QM (Sandy Bridge, 4 cores, no
discrete GPU) running a 24/7 home server. It is a good build host and a poor representative
of what users have.

Two things could go wrong here, and both are decisions rather than bugs:

- **Designing to the host.** Choosing a package set, a kernel configuration, a GPU stack or a
  local-AI model tier that happens to work on an i7-3610QM, and calling it "the target". The
  result is a system that runs on the machine it was built on.
- **Hiding the limit.** The opposite failure: quietly building for the build host and never
  recording that the other 99% of hardware is untested.

The user was explicit: CLAYOS must run on any PC or laptop, and the host's limits are a TEST
limit, not a product limit.

## Decision

**CLAYOS targets any PC or laptop that Debian supports.** Concretely:

- **CPU:** Intel and AMD, current and several generations old.
- **Graphics:** Intel (integrated and discrete), AMD (integrated and discrete), NVIDIA
  (proprietary driver, opt-in), plus virtual/VM adapters.
- **Form factor:** desktops and laptops.
- **Firmware interface:** UEFI and legacy BIOS, where Debian supports them.
- **Storage:** SATA, NVMe, and USB.

Nothing in this list is optional for the base profile. Where a machine is genuinely
unsupported, that is recorded as a known limitation with the reason, never as a silent gap.

### What this means concretely

#### 1. Firmware: Debian's non-free firmware component is part of the base

Modern hardware needs firmware blobs that Debian cannot redistribute freely: Intel/AMD/Realtek
Wi-Fi, NVIDIA, and a long tail of disk and NIC controllers. Debian keeps those in
`non-free-firmware`, a component of the main archive, and Debian's own installer asks the user
whether to enable it.

CLAYOS enables `contrib`, `non-free` and `non-free-firmware` **by default**, without asking.
Reasoning: "it works on any PC" is the product claim, and a machine that silently has no
firmware is a machine that violates the claim in the most confusing way possible — Wi-Fi
simply does not work, with no error. A first-boot question about firmware is a worse outcome
than a slightly larger package set.

`clayos-base` therefore **Depends** on `firmware-linux-free`, `firmware-linux-nonfree`,
`firmware-misc-nonfree`, not Recommends. Measured in C1: an unsatisfiable Recommends does not
break `apt-get install` (apt skips it, exit 0), so putting these in Recommends would produce a
machine that installs cleanly and then has no Wi-Fi. A Depends that cannot be satisfied is
better than a silent downgrade.

The per-vendor Wi-Fi firmware families (`firmware-iwlwifi`, `firmware-realtek`,
`firmware-atheros`, `firmware-brcm80211`, `firmware-broadcom`, `firmware-mediatek`) are
**Recommends**: they are large, and a machine without a given vendor's NIC should not pay for
it.

**Open item, flagged not hidden:** `clayos-base` cannot install on a stock main-only Debian,
because its Depends live in `non-free-firmware`. The component has to be enabled somehow, and
the mechanism — a configuration package shipping `/etc/apt/sources.list.d/` and the pinning
policy — is **not built yet**. C1 is meta-packages only. Until that package exists, the
installable form of a CLAYOS system is the ISO (C5), which enables the components as part of
building the image. Closing this before C2 is C4's first job, and it is the reason C1's gate
enables those components itself in its test container rather than pretending a stock Debian
would do it.

#### 2. CPU microcode is in the base

`amd64-microcode` and `intel-microcode`, both **Depends** of `clayos-base`. These carry
errata and speculative-execution mitigations for CPUs released after the last Debian release.
Skipping them is how "it works on any PC" turns into "it works on any PC except the ones with
recent security-relevant errata" — the failure lands on exactly the newest machines.

#### 3. The GPU stack is all-vendor, with NVIDIA proprietary as opt-in

CLAYOS ships the open stack, which covers Intel, AMD and the virtual adapters:

- `mesa-vulkan-drivers` — Vulkan for Intel/AMD, the API every current compositor and game uses.
- `intel-media-va-driver` — hardware video acceleration on Intel.
- `va-driver-all` — VA-API drivers for AMD and others.
- `xserver-xorg-video-all` / `xserver-xorg-input-all` — as Recommends of `clayos-base`, so an X
  session works on any adapter, including the modesetting driver on very new hardware that
  predates a dedicated X driver.

NVIDIA's proprietary driver is **not** a Depends. It cannot be in a meta-package: it is not
redistributable with CLAYOS, it must come from Debian's `non-free` archive or NVIDIA's own
repository, and installing it silently on a laptop with hybrid graphics is a support incident
waiting to happen. It is an opt-in step in C2, documented, reversible, and never automatic.

#### 4. Both firmware interfaces are supported — by the installer, not by a base meta-package

**Revised in C1 (supervisor decision, note 9). This reverses what this ADR originally said.**

This ADR originally put `grub-efi-amd64-bin`, `grub-pc-bin` and `efibootmgr` in the
Recommends of `clayos-base`, on the reasoning that a BIOS-only machine must not be a machine
CLAYOS breaks. The C1 gate measured what that actually costs, and the reasoning was wrong:

- A base meta-package that Recommends **both** `grub-efi-amd64-bin` and `grub-pc-bin` — and
  through them the `-signed` and `shim` chain — imposes a bootloader choice on every machine,
  including a container, and including a machine that is already booted by systemd-boot. A
  container with GRUB installed is not "any PC" support; it is a bootloader nobody asked for.
- It was also the single unjustified root in the uninstall residue (`grub-efi-amd64-signed`),
  which the C1 gate caught. The packages were wrong, not the check.

**The decision now:** choosing GRUB for UEFI versus legacy BIOS is the *installer's* job.
`debian-installer`, and the C5 live-build ISO, install the right `grub-efi-amd64` or
`grub-pc` for the machine they are installing. `clayos-base` no longer mentions a bootloader.

**What this transfers, and to where:** firmware-interface support — UEFI, legacy BIOS, and
Secure Boot via `shim-signed` — is now an explicit **C5 installer requirement with its own C5
gate check**, run in QEMU against OVMF (UEFI, including Secure Boot) and SeaBIOS (legacy
BIOS). It is no longer covered, in any way, by a C1 Recommends line. A support claim that
has no gate behind it is not a claim; see §5 below.

#### 5. The build host is never the target

Every gate that would otherwise pass only because of this machine has to say which part of the
claim it did not test. Concretely:

- **Local AI (L6) tier selection** is tested against *simulated* hardware profiles —
  low-end integrated, mid-range discrete, high-end discrete — not against the build host's own
  capabilities. The build host can only exercise the small tier for real; the larger tiers are
  verified through the selection logic, and real-hardware confirmation is owed before release.
- **No gate may state or imply a hardware claim it did not measure.** A SKIP carries the
  measurement that proves it is a host limit. It is never a PASS.
- **No default, preset or model tier is chosen because it suits the build host.** If a default
  has to exist for first boot, it is chosen from what the *most likely user machine* needs, and
  it is overridable.

## Consequences

**Good**

- The package set is chosen by coverage, so a user's machine is not excluded by a decision made
  on someone else's hardware.
- Firmware and microcode problems show up as an install failure with a clear message, not as
  mysterious hardware that does not work later.

**Bad, and accepted**

- The base profile is materially larger than a minimal Debian install. That is the price of
  "works on any PC", paid deliberately.
- Enabling `non-free-firmware` by default means CLAYOS installs packages with licences that
  forbid redistribution. CLAYOS does not redistribute them — apt fetches them from Debian's
  archive, exactly as Debian's installer does — but a CLAYOS ISO is a redistribution of an
  installer, and its build must handle those licences as its own distribution task. Recorded
  here so it is not discovered at C5.
- The local-AI tier logic must be testable without the hardware it targets. That constrains
  how it is written: the probe has to be a pure function of detected facts, so its decisions
  can be replayed against simulated hardware.

## Out of scope

- **Support for hardware Debian itself does not support.** If Debian's installer cannot drive
  it, CLAYOS does not invent a way; it records the gap.
- **Shipping a kernel or drivers of our own** (ADR 0001). Hardware support is entirely a
  question of which Debian packages the meta-packages require.
- **A proprietary driver bundler.** NVIDIA is opt-in and fetched, never embedded.
- **32-bit, ARM or other architectures.** amd64 only (ADR 0001).