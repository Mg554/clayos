# Tux Paint — Arabic Translation Gap

## What is Missing

The Tux Paint package in Debian trixie (1:0.9.34-2) includes an Arabic translation (`src/po/ar.po`) but it is **incomplete**:

- **Translated**: 204 messages
- **Fuzzy**: 173 messages (need review)
- **Untranslated**: 227 messages
- **Total**: 604 messages
- **Coverage**: ~34% (204/604)

## Files in the Upstream Source

- `src/po/ar.po` — the Arabic translation file (GNU gettext .po format)
- `src/po/` — all other language .po files

## How to Submit

1. Fork the Tux Paint repository: https://github.com/tuxpaint/tuxpaint
2. Edit `src/po/ar.po` to translate the 227 untranslated messages and review the 173 fuzzy ones
3. Submit a Pull Request with your improvements

## CLAYOS Mitigation

CLAYOS ships a launcher wrapper (`/usr/lib/clayos-learn-apps/wrappers/tuxpaint-ar`) that sets `LANG=ar_AE.UTF-8` and `LC_ALL=ar_AE.UTF-8` so the partial Arabic translation is used. The L1 catalogue entry provides Arabic title/blurb. The app is placed in "little" and "explorers" groups where visual/stamp-based interaction reduces text dependency.

## Upstream Contact

**DO NOT CONTACT UPSTREAM** — this documentation is for the user to decide whether to submit. The patch is ready in the source package; the user can extract `src/po/ar.po`, improve it, and submit via GitHub PR.