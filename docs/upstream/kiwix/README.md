# Kiwix — NO Arabic Translation

## Status

The Kiwix package in Debian trixie (2.4.1-1.1) has **zero Arabic translations**. Neither the source package nor the binary package contains any Arabic .po, .mo, or .qm files.

## Files in the Upstream Source

The Kiwix source package does not include an `ar` translation directory. The translation system uses Qt's .ts/.qm format, but no Arabic .ts file exists.

## How to Submit

1. Fork the Kiwix repository: https://github.com/kiwix/kiwix
2. Add an Arabic translation file (e.g., `kiwix_ar.ts`) using Qt Linguist
3. Submit a Pull Request

## CLAYOS Decision

**Kiwix is included as Recommends only** (not Depends) because:
- It has NO Arabic translation — the UI will be in English
- It REQUIRES network to download ZIM content files
- It is large (~1.8 MB + dependencies)

The gate measures that the reader is installed and that no .zim content is on the image. Opening a ZIM is not measured yet. The docs explain how a parent adds real Arabic/English ZIM content.

## Adding Real Content (for Parents)

1. Download ZIM files from https://download.kiwix.org/zim/
2. For Arabic Wikipedia: `wikipedia_ar_all_maxi.zim` or `wikipedia_ar_all_nopic.zim`
3. For English Wikipedia: `wikipedia_en_all_maxi.zim` or smaller variants
4. Place in `/var/lib/kiwix/data/` (system-wide) or `~/.local/share/kiwix/` (per-user)
5. Kiwix will auto-detect them on launch

## Upstream Contact

**DO NOT CONTACT UPSTREAM** — this documentation is for the user to decide whether to submit. The user can create an Arabic translation and submit via GitHub PR.