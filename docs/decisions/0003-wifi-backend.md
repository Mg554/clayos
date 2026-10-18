# 0003 — one Wi-Fi backend: wpa_supplicant, not iwd

Status: **accepted (C1, 2026-10-17)**

Follows [0002](0002-hardware-agnostic.md) ("any PC or laptop"). Caught in review: the first
`clayos-desktop` listed **both** `iwd` and `wpasupplicant` as Recommends.

## Context

NetworkManager needs a backend to speak to Wi-Fi hardware. Debian ships two:

- **wpa_supplicant** — the original, what NetworkManager uses by default, what every
  distribution's installer and every tutorial assumes.
- **iwd** (Intel Wireless Daemon) — newer, lighter, and NetworkManager's recommended
  direction, but **not** the default. Using it requires dropping a file into
  `/etc/NetworkManager/conf.d/` to switch the backend over.

Installing both is the failure mode: NetworkManager picks the default backend, so iwd sits
installed, running nothing, holding no configuration, and being one package upgrade away
from turning into the second opinion. On some hardware, with both present, which one owns
the card becomes a question about start-up order.

## Decision

**CLAYOS uses wpa_supplicant, and only wpa_supplicant.**

- `wpasupplicant` is a Recommends of `clayos-desktop`; `iwd` is not listed at all.
- No NetworkManager backend-override file is shipped. CLAYOS does not configure NetworkManager
  in C1 — it is a meta-package — and when it does (C2), the configuration it writes will
  select wpa_supplicant explicitly rather than by leaving the default unset.
- Nothing is installed to disable iwd, because nothing installs it.

## Why wpa_supplicant and not iwd

1. **It is the default.** Zero configuration is the correct behaviour for a distribution
   whose whole premise is "debian, plus a thin layer". Choosing the non-default backend is
   precisely the kind of opinion a blend does not have a reason to hold.
2. **It is what everything else assumes.** Installer images, documentation, forum answers and
   other people's scripts all mean wpa_supplicant when they say Wi-Fi.
3. **Older hardware is in scope.** iwd does not support every 802.11 mode or every chipset
   older machines still ship with. ADR 0002 commits CLAYOS to old machines.
4. **Switching later is possible; discovering a second daemon is not.** iwd remains available
   in trixie if a future decision has a measured reason to prefer it.

## Consequences

- A user who wants iwd has to install it and add the NetworkManager override themselves.
  That is the right cost: it is a change of backend, and it should be a deliberate one with
  a reason, not a default.
- C2 must test Wi-Fi against **this** backend using `mac80211_hwsim` and `hostapd`, so that
  what is verified is the configuration CLAYOS actually ships. Testing iwd because it was
  the one on the machine would verify nothing about CLAYOS.
- Any future move to iwd needs a new decision record with the measurement that justifies it,
  and a C2 re-test.