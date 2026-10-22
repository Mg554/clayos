# Marble — Arabic Translation Gap

## What is Missing

The Marble package in Debian trixie (4:25.04.0-1) has **partial Arabic coverage**:

| Component | Translated | Fuzzy | Untranslated | Coverage |
|-----------|------------|-------|--------------|----------|
| `marble_qt.po` (core Qt UI) | 3047 | — | — | **100%** |
| `marble.po` (main app) | 226 | ? | ? | **Low** |
| `marble-maps.po` (maps UI) | 52 | ? | ? | **Very Low** |
| `marble-behaim.po` (Behaim globe) | 26 | ? | ? | **Very Low** |
| Plasma applets/runners | Present | — | — | Varies |

The core Qt UI (`marble_qt.po`) is fully translated (3047 messages), but the main application components (`marble.po`, `marble-maps.po`, `marble-behaim.po`) have very low coverage.

## Files in the Upstream Source

- `po/ar/marble.po` — main application
- `po/ar/marble-maps.po` — maps component
- `po/ar/marble-behaim.po` — Behaim globe component
- `poqm/ar/marble_qt.po` — core Qt UI (complete)
- `po/ar/plasma_applet_*.po` — Plasma applets

## How to Submit

1. Fork the KDE Marble repository: https://invent.kde.org/education/marble
2. Edit the .po files in `po/ar/` to improve translations
3. Submit a Merge Request

## CLAYOS Mitigation

CLAYOS ships a launcher wrapper (`/usr/lib/clayos-learn-apps/wrappers/marble-ar`) that sets `LANG=ar_AE.UTF-8`, `LC_ALL=ar_AE.UTF-8`, `QT_AUTO_SCREEN_SCALE_FACTOR=1`, and `QT_QPA_PLATFORMTHEME=qt6ct` for proper RTL layout. The core Qt UI (menus, dialogs, toolbar) will be in Arabic. The L1 catalogue entry provides Arabic title/blurb. The app is placed in "explorers" and "makers" groups.

## Upstream Contact

**DO NOT CONTACT UPSTREAM** — this documentation is for the user to decide whether to submit. The patches are ready in the source package; the user can extract the .po files, improve them, and submit via KDE's GitLab.