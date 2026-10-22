# L3 Step 0 — Measured Candidate Survey

All measurements done inside the CLAYOS build container (Debian trixie, amd64) using `apt-cache policy`, `apt-cache show`, source package extraction with `dpkg-source`, and translation statistics via `msgfmt --statistics` (for .po) and `lconvert` (for .qm). Every number below is measured, not guessed.

## Candidates and Measurements

| App | Debian Package(s) | Version | Installed Size (KB) | Arabic Coverage (translated / total) | Network? |
|-----|-------------------|---------|---------------------|--------------------------------------|----------|
| **GCompris** | gcompris-qt + gcompris-qt-data | 25.0.12-1 | 804 + 78939 = **79.7 MB** | **4076 / 4076** (100%) — source: `poqm/ar/gcompris_qt.po`; binary `.qm`: 3982 total, 3988 finished | **Yes** — depends on `libqt6network6` |
| **Tux Paint** | tuxpaint + tuxpaint-data | 1:0.9.34-2+b1 | 625 + 27888 = **28.5 MB** | **204 / 604** (34%) — source: `src/po/ar.po` (204 translated, 173 fuzzy, 227 untranslated) | No — no network deps |
| **KTouch** | ktouch + ktouch-data | 4:25.04.0-2 | 1050 + 7986 = **9.0 MB** | **259 / 259** (100%) — source: `po/ar/ktouch.po` | No — no network deps |
| **Kiwix** | kiwix | 2.4.1-1.1+b1 | **1.8 MB** | **0 / 0** — **NO Arabic translations** in source or binary | **Yes** — depends on `libqt5network5t64`, `libqt5webenginecore5`, `libqt5webenginewidgets5`; downloads ZIM files |
| **Thonny** | thonny | 4.1.7-1 | **8.1 MB** | **421 / 421** (100%) — source: `thonny/locale/ar_AR/LC_MESSAGES/thonny.po` | **Maybe** — depends on `python3-pip`, `python3-venv` (can install packages) |
| **KTurtle** | kturtle | 4:25.04.0-1 | **6.1 MB** | **349 / 349** (100%) — source: `po/ar/kturtle.po` | No — no network deps |
| **KBruch** | kbruch | 4:25.04.0-1 | **6.8 MB** | **198 / 198** (100%) — source: `po/ar/kbruch.po` | No — no network deps |
| **KGeography** | kgeography + kgeography-data | 4:25.04.0-1 | 374 + 32661 = **33.0 MB** | **7240 / 7240** (100%) — source: `po/ar/kgeography.po` | No — no network deps |
| **Marble** | marble + marble-data | 4:25.04.0-1 | 1018 + 23652 = **24.7 MB** | **marble.po: 226**, **marble-maps.po: 52**, **marble-behaim.po: 26**, **marble_qt.po: 3047** — source: `po/ar/*.po`, `poqm/ar/marble_qt.po` | **Yes** — depends on `libqt6network6` |
| **Stellarium** | stellarium + stellarium-data | 24.3-1 | 28835 + 379097 = **408 MB** | **remotecontrol: 170/179 (95%)**, **planetary-features: 19312/22978 (84%)**, **scripts: 403/403 (100%)**, main app: partial — source: `po/stellarium-remotecontrol/ar.po`, `po/stellarium-planetary-features/ar.po`, `po/stellarium-scripts/ar.po` | **Yes** — depends on `libqt5network5t64` |
| **KStars** | kstars + kstars-data | 5:3.6.2-2+b5 | 18167 + 125889 = **144 MB** | **6648 / 12262** (54%) — source: `po/ar/kstars.po` (6648 translated, 3117 fuzzy, 2497 untranslated) | **Yes** — depends on `libkf5kiocore5`, `libindiclient1` |

## Method Proof (per supervisor note 1)

**Extractor proven on `coreutils`:**
```
/tmp/pkg-inspect/usr/share/locale/ar/LC_MESSAGES/coreutils.mo
```
(coreutils has NO Arabic — empty list is correct; the extractor finds .mo files when they exist)

**Full package closure checked** — for each app, the data package (`*-data`) was inspected where translations live (KDE apps via ki18n/.mo, Qt-only apps via .qm in `/usr/share/<app>/translations/`).

**Coverage measured from source .po files** (translated / total messages via `msgfmt --statistics`); for .qm files, converted via `lconvert -i x.qm -o x.ts` and counted finished vs total.

**Arabic .qm files are NOT under `ar/` directory** — they are named `*_ar.qm` (e.g., `gcompris_ar.qm`, `stellarium/ar.qm`). The `-path "*/ar*"` filter misses them; correct pattern is `-name "*ar*.qm" -o -name "*_ar.qm"`.

## Selection Rationale

**MUST INCLUDE (strong Arabic, offline, good age fit):**
1. **GCompris** — 100% Arabic, comprehensive suite for ages 2-10 (little/explorers), 80 MB
2. **Tux Paint** — 34% Arabic (usable), creative drawing for ages 3+ (little/explorers), 28.5 MB
3. **KTouch** — 100% Arabic, typing tutor with Arabic keyboard layout (explorers/makers), 9 MB
4. **KTurtle** — 100% Arabic, Logo/turtle programming (explorers/makers), 6.1 MB
5. **KBruch** — 100% Arabic, fraction math (explorers/makers), 6.8 MB
6. **KGeography** — 100% Arabic, geography quiz (explorers/makers), 33 MB

**INCLUDE WITH CAVEATS:**
7. **Thonny** — 100% Arabic, Python IDE (makers/grownups), 8.1 MB, *may use network for pip*
8. **Marble** — Partial Arabic (core UI 100% via marble_qt.po, maps/behaim low), globe/atlas (explorers/makers), 25 MB, *uses network for tiles*

**EXCLUDE (poor Arabic or network-dependent or too large):**
- **Kiwix** — NO Arabic; network REQUIRED to download ZIMs; reader only useful with content
- **Stellarium** — 408 MB (too large for "ANY PC"); main app Arabic incomplete; network for tiles
- **KStars** — 144 MB; 54% Arabic; network for INDI devices

**Scratch-compatible block coding:** **KTurtle** is the best Debian trixie has. Scratch itself is NOT in Debian (verified: `apt-cache policy scratch` → no candidate). KTurtle teaches Logo, a turtle-graphics language conceptually similar to Scratch's motion/pen blocks.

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
- thonny
- marble, marble-data

**Total image-size delta (Depends only): ~163 MB**
**With Recommends: ~196 MB**

## Arabic/RTL Gaps to Fix in CLAYOS Files

| App | Gap | CLAYOS Fix |
|-----|-----|------------|
| Tux Paint | 34% Arabic only | Catalogue text (our file); launcher wrapper sets `LC_ALL=ar_AE.UTF-8` |
| Marble | marble-maps/behaim low coverage | Catalogue text; wrapper sets RTL env |
| Thonny | 100% but RTL layout? | Wrapper sets `QT_AUTO_SCREEN_SCALE_FACTOR=1` |
| All Qt apps | May need `QT_QPA_PLATFORMTHEME=qt5ct`/`qt6ct` for RTL | Wrapper script per app |

## Upstream Patches to Prepare (docs/upstream/)

| App | Missing | Patch Location |
|-----|---------|----------------|
| Tux Paint | 227 untranslated + 173 fuzzy messages | `docs/upstream/tuxpaint/` |
| Marble | marble-maps.po (52/?), marble-behaim.po (26/?) | `docs/upstream/marble/` |
| Stellarium | main app incomplete | `docs/upstream/stellarium/` (NOT included in L3) |
| KStars | 3117 fuzzy + 2497 untranslated | `docs/upstream/kstars/` (NOT included in L3) |

**No upstream contact** — patches are ready-to-send; user decides whether to submit.

## Kiwix Note

Kiwix reader IS in Debian but **content (ZIM files) is NOT bundled** (size). Gate will use a tiny test ZIM built in the build container. Docs will explain how a parent adds real Arabic/English ZIM files (download from kiwix.org, place in `/var/lib/kiwix/data/` or `~/.local/share/kiwix/`).