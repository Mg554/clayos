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

## CLAYOS Handling

No launcher wrapper. Qt and GTK l10n follow the user's own language through the standard gettext chain (`LANGUAGE` / `LC_MESSAGES`), and the L3 measurement (scripts/clayos-l3-selftest.sh) proves that the app got it from its own `/proc/<pid>/environ`. Forcing `LC_ALL=ar_AE.UTF-8` onto every user would be wrong, and it was removed; what remains in CLAYOS is the L1 catalogue entry (Arabic title and blurb) and the app in the "little" and "explorers" groups, where the drawing itself carries most of the activity while 66% of the strings are still untranslated.

## Upstream Contact

**DO NOT CONTACT UPSTREAM** — this documentation is for the user to decide whether to submit. The patch is ready in the source package; the user can extract `src/po/ar.po`, improve it, and submit via GitHub PR.