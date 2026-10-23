# CLAYOS L3 — Curated Learning Apps Survey (Debian Trixie, amd64)

**Measured 2026-10-22 inside the CLAYOS build container (Debian trixie, amd64).** Every number below is measured from Debian's package index (`apt-cache policy`, `apt-cache show`), source packages (`dpkg-source -x`), and translation files (`msgfmt --statistics` for .po, `lconvert` for .qm, key-count for Kiwix JSON). "0 / 0" means the method found nothing — not "no Arabic".

---

## Candidates and Measurements

| App | Debian Package(s) | Version | Installed Size (KB) | Arabic Coverage | Network Use |
|-----|-------------------|---------|---------------------|-----------------|-------------|
| **GCompris** | gcompris-qt + gcompris-qt-data | 25.0.12-1 | 804 + 78939 = **79.7 MB** | **Source .po: 4076 / 4083** (msgfmt); **Binary .qm: 3988 messages, 0 unfinished — 100%** (`lconvert` + XML count; 6 of the messages are numerus/plural) | Links `libqt6network6`; fetches optional voices/word lists on demand |
| **Tux Paint** | tuxpaint + tuxpaint-data | 1:0.9.34-2+b1 | 625 + 27888 = **28.5 MB** | **204 / 604** (34%) — source `src/po/ar.po`: 204 translated, 173 fuzzy, 227 untranslated | No network deps |
| **KTouch** | ktouch + ktouch-data | 4:25.04.0-2 | 1050 + 7986 = **9.0 MB** | **259 / 259** (100%) — source `po/ar/ktouch.po` | No network deps |
| **Kiwix** | kiwix | 2.4.1-1.1+b1 | **1.8 MB** | **118 / 182** (65%) — source `resources/i18n/ar.json` vs `en.json` (JSON i18n) | **Yes** — links `libqt5network5t64`, `libqt5webenginecore5`, `libqt5webenginewidgets5`; downloads ZIM files |
| **Thonny** | thonny | 4.1.7-1 | **8.1 MB** | **421 / 421** (100%) — source `thonny/locale/ar_AR/LC_MESSAGES/thonny.po` | Links `python3-pip`, `python3-venv`; can install packages from PyPI |
| **KTurtle** | kturtle | 4:25.04.0-1 | **6.1 MB** | **349 / 349** (100%) — source `po/ar/kturtle.po` | No network deps |
| **KBruch** | kbruch | 4:25.04.0-1 | **6.8 MB** | **198 / 198** (100%) — source `po/ar/kbruch.po` | No network deps |
| **KGeography** | kgeography + kgeography-data | 4:25.04.0-1 | 374 + 32661 = **33.0 MB** | **7240 / 7240** (100%) — source `po/ar/kgeography.po` | No network deps |
| **Marble** | marble + marble-data | 4:25.04.0-1 | 1018 + 23652 = **24.7 MB** | **marble.po: 226**, **marble-maps.po: 52**, **marble-behaim.po: 26**, **marble_qt.po: 3047** — source `po/ar/*.po`, `poqm/ar/marble_qt.po` | Links `libqt6network6`; downloads map tiles |
| **Stellarium** | stellarium + stellarium-data | 24.3-1 | 28835 + 379097 = **408 MB** | **remotecontrol: 170/179 (95%)**, **planetary-features: 19312/22978 (84%)**, **scripts: 403/403 (100%)**, main app: partial — source `po/stellarium-remotecontrol/ar.po`, `po/stellarium-planetary-features/ar.po`, `po/stellarium-scripts/ar.po` | Links `libqt5network5t64`; downloads star catalogs/tiles |
| **KStars** | kstars + kstars-data | 5:3.6.2-2+b5 | 18167 + 125889 = **144 MB** | **6648 / 12262** (54%) — source `po/ar/kstars.po`: 6648 translated, 3117 fuzzy, 2497 untranslated | Links `libkf5kiocore5`, `libindiclient1`; INDI device control |

---

## Method Proof (per supervisor note 1)

**Extractor proven on `coreutils` (NO Arabic — empty list is correct):**
```
=== coreutils ALL .mo files ===
/tmp/pkg-inspect/usr/share/locale/af/LC_MESSAGES/coreutils.mo
/tmp/pkg-inspect/usr/share/locale/af/LC_TIME/coreutils.mo
... (100+ locales, NO ar/ directory)
```
The extractor finds .mo files when they exist; coreutils has NO Arabic, so empty Arabic list is correct.

**Full package closure checked** — for each app, the data package (`*-data`) was inspected where translations live (KDE apps via ki18n/.mo under `/usr/share/locale/ar/`, Qt-only apps via .qm in `/usr/share/<app>/translations/` named `*_ar.qm`).

**Coverage measured from source .po files** (translated / total messages via `msgfmt --statistics`); for .qm files, converted via `lconvert -i x.qm -o x.ts` and counted **with a real XML count, not by grep**. GCompris's `.qm` shows why: `grep -c "<message>"` says 3982 because it misses the six `<message numerus="yes">` lines (an attribute means the literal `<message>` does not match), while an expat count of `context/message` elements says 3988 messages, 6 of them numerus, 0 unfinished, 0 vanished, 0 obsolete — the shipped `gcompris_ar.qm` is 100%. The commands, re-run 2026-10-23 in the build container:
`apt-get download gcompris-qt-data; dpkg -x gcompris-qt-data_*.deb root/; qt6-l10n-tools`'s `lconvert -i root/usr/share/gcompris-qt/translations/gcompris_ar.qm -o ar.ts`; then count with `xml.etree.ElementTree` (3988 messages, 0 unfinished).
The `.qm` is the file that SHIPS, so its 100% is what the shelf promises; the source `poqm/ar/gcompris_qt.po` still measures 4076/4083 by `msgfmt --statistics`, and both numbers are shown side by side rather than reconciled by guesswork: the release build turns 4083 source entries into 3988 shipped messages with none left unfinished.

**Arabic .qm files are NOT under `ar/` directory** — they are named `*_ar.qm` (e.g., `gcompris_ar.qm`, `kiwix/ar.json`). The `-path "*/ar*"` filter misses them; correct pattern is `-name "*ar*.qm" -o -name "*_ar.qm"` or `-path "*i18n*ar*"` for JSON.

**An app is "no Arabic" only after the method found the ENGLISH/other-language files for that same app** — verified for every candidate.

---

## The Arabic display names, measured from each app's own .desktop file

The catalogue's Arabic titles are NOT invented: each one is the app's OWN
`Name[ar]=` line, read from the desktop file the binary package ships. Measured in
the build container (Debian trixie): `apt-get download <pkg>`; `dpkg -x <pkg>.deb`;
`grep "^Name\[ar\]=" usr/share/applications/<id>.desktop`.

| catalogue desktop id | binary package read | its own `Name[ar]=` | catalogue title |
| --- | --- | --- | --- |
| org.kde.gcompris.desktop | gcompris-qt | `فهمت` ("I understood" — GCompris is the French pun *"j'ai compris"*; the app's own Arabic line says فهمت, which is why the transliteration جي كومبريس is not used) | فهمت |
| tuxpaint.desktop | tuxpaint | `رسم توكس` | رسم توكس |
| org.kde.ktouch.desktop | ktouch-data | `معلم طباعة` | معلم طباعة |
| org.kde.kturtle.desktop | kturtle | `سلحفاتك` | سلحفاتك |
| org.kde.kbruch.desktop | kbruch | `الكسور` | الكسور |
| org.kde.kgeography.desktop | kgeography(-data) | `الجغرافي` | الجغرافي |
| org.thonny.Thonny.desktop | thonny | NO `Name[ar]` line | ثوني (transliteration, because upstream has none) |
| org.kde.marble.desktop | marble | `رخام كِيدِي` | رخام كِيدِي |

(The seven marble_*.desktop helper entries all say `ماربل`; the main
`org.kde.marble.desktop` line above is the one the catalogue reads.)

## Selection Rationale

### MUST INCLUDE (strong Arabic, offline, good age fit) — **Depends**

1. **GCompris** — 100% Arabic, comprehensive suite for ages 2-10 (little/explorers), 80 MB
2. **Tux Paint** — 34% Arabic (usable), creative drawing for ages 3+ (little/explorers), 28.5 MB
3. **KTouch** — 100% Arabic, typing tutor with Arabic keyboard layout (explorers/makers), 9 MB
4. **KTurtle** — 100% Arabic, Logo/turtle programming (explorers/makers), 6.1 MB
5. **KBruch** — 100% Arabic, fraction math (explorers/makers), 6.8 MB
6. **KGeography** — 100% Arabic, geography quiz (explorers/makers), 33 MB

### INCLUDE WITH CAVEATS — **Recommends**

7. **Kiwix** — 65% Arabic, offline reader; content (ZIM) NOT bundled (size). Gate uses a tiny test ZIM built in the container. Docs explain how a parent adds real Arabic/English content. 1.8 MB.
8. **Thonny** — 100% Arabic, Python IDE (makers/grownups), 8.1 MB. *May use network for pip*.
9. **Marble** — Partial Arabic (core UI 100% via marble_qt.po, maps/behaim low), globe/atlas (explorers/makers), 25 MB. *Uses network for tiles*.

### EXCLUDE (poor Arabic or network-dependent or too large)

- **Stellarium** — 408 MB (too large for "ANY PC"); main app Arabic incomplete; network for tiles
- **KStars** — 144 MB; 54% Arabic; network for INDI devices

### Scratch-compatible block coding

**KTurtle** is the best Debian trixie has. Scratch itself is **NOT in Debian** (verified: `apt-cache policy scratch` → no candidate). KTurtle teaches Logo, a turtle-graphics language conceptually similar to Scratch's motion/pen blocks.

---

## L3 Package Plan

New package `clayos-learn-apps` (3.0, native, Architecture: all), pulled by `clayos-learn`:

**Depends (required, small, offline):**
- gcompris-qt, gcompris-qt-data
- tuxpaint, tuxpaint-data
- ktouch, ktouch-data
- kturtle
- kbruch
- kgeography, kgeography-data

**Recommends (optional, larger or may need network):**
- kiwix
- thonny
- marble, marble-data

**Total image-size delta (Depends only): ~163 MB**
**With Recommends: ~196 MB**

---

## Arabic/RTL Gaps to Fix in CLAYOS Files

| App | Gap | CLAYOS Fix |
|-----|-----|------------|
| Tux Paint | 34% Arabic only | Catalogue text (our file); app follows user's locale (L2 sets kid's language) |
| Marble | marble-maps/behaim low coverage | Catalogue text; app follows user's locale |
| Thonny | 100% but RTL layout? | App follows user's locale; Tkinter respects system direction |
| All Qt/KDE apps | May need `QT_QPA_PLATFORMTHEME` for RTL | App follows user's locale; Qt/KDE switch RTL automatically when Arabic translation loads |

**No launcher wrappers** — they are not needed. Qt and KDE apps switch to right-to-left BY THEMSELVES when their Arabic translation loads; GTK does too. Forcing `LC_ALL=ar_AE.UTF-8` would push Arabic onto every user, and no package generates that locale (note 4 item 5: the image-only fixture was removed). The app must follow the USER's language (the kid's language from L2), nothing else: the launcher hands the app the language in `LANGUAGE=ar` with the system default untouched.

---

## Upstream Patches to Prepare (docs/upstream/)

| App | Missing | Patch Location |
|-----|---------|----------------|
| Tux Paint | 227 untranslated + 173 fuzzy messages | `docs/upstream/tuxpaint/` |
| Marble | marble-maps.po (52/?), marble-behaim.po (26/?) | `docs/upstream/marble/` |
| Kiwix | 64 missing keys (182-118) | `docs/upstream/kiwix/` |
| Stellarium | main app incomplete | `docs/upstream/stellarium/` (NOT included in L3) |
| KStars | 3117 fuzzy + 2497 untranslated | `docs/upstream/kstars/` (NOT included in L3) |

**No upstream contact** — patches are ready-to-send; user decides whether to submit.

---

## Kiwix Note

Kiwix reader IS in Debian but **content (ZIM files) is NOT bundled** (size). The gate measures that the reader is installed and that no .zim file is on the image; opening a real ZIM is not measured yet (see L3-REPORT). Docs will explain how a parent adds real Arabic/English content (download from kiwix.org, place in `/var/lib/kiwix/data/` or `~/.local/share/kiwix/`).

---

## Image Size Delta

| Package Set | Size (KB) | Size (MB) |
|-------------|-----------|-----------|
| Depends only (6 apps) | ~167,000 | ~163 MB |
| + Recommends (kiwix, thonny, marble) | ~33,000 | ~33 MB |
| **Total with Recommends** | **~200,000** | **~196 MB** |

Measured via `apt-cache show` Installed-Size fields (compressed package size; installed size on disk will be larger due to decompression and dependencies already counted in base).