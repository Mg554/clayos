# CLAYOS Learn: the learning track (from the user interview, 2026-10-17)

## Decisions (the user's answers)
- **Learners:** all ages, in groups:
  - Little Ones (5–8);
  - Explorers (9–13);
  - Makers (14+);
  - Grown-ups (adults and family).
- **Languages:** Arabic + English. Each learner picks. Full right-to-left (RTL) layout, and Arabic keyboard and fonts.
- **Subjects:** Linux from scratch, language games, typing and computer basics, math/logic/coding.
  These must be truly interactive, more than the classic "Tux" games.
- **Games:** ship the best existing apps (for example GCompris), improve them where they fall short, add other good
  learning packages, and build our own CLAYOS games where nothing good exists.
- **Linux from scratch:** BOTH a story adventure (kids) AND a lesson track (teens and adults). It must be more
  impressive and interactive than other educational distributions. Linux is explained in Arabic for Arabic speakers.
- **Islamic features:** Quran reader + memorisation (hifz), prayer times + Hijri calendar, kids' Islamic games,
  Arabic calligraphy and geometric art.
- **Prayer-time method:** chosen automatically by the city picked at setup; the user can change it.
- **AI:** interactive AI games and features, with a LOCAL provider and a REMOTE provider, both configurable.
  LOCAL AI IS OBLIGATORY. It is always installed and always works offline. It scales to whatever PC it runs on.
- **Hardware:** CLAYOS must run on ANY PC or laptop, not just the supervisor's host. The host's limits never cap a design.
- **Kid accounts:** normal accounts created by the parent/admin, who can freely choose which permissions
  and features to remove. GUI Family app first, then a TUI/CLI.
- **Progress:** stars, badges and levels per child, stored only on this computer. The parent sees a report.
- **Schedule:** its own track (L1–L7), shipped in clayos v0.1.
- **Edition:** a `clayos-learn` profile for any desktop install, plus a ready-made "CLAYOS Family" ISO.

## Milestones (after C2, the desktop profile)
| # | Milestone | Content | Gate (each check can fail) |
|---|---|---|---|
| L1 | Learn hub | `clayos-learn` meta-package. A bilingual "CLAYOS Learn" launcher grouped by age. Arabic fonts (Amiri, Noto Naskh/Kufi), keyboard and RTL. A local per-user progress store (SQLite) with a stable API. | In QEMU: the hub opens in Arabic and in English, the RTL layout is correct (screenshot check), and progress survives a reboot |
| L2 | Family app (GUI, then TUI) | Create a kid account and pick its group. Toggle: each app, internet / web filter, installing software, the terminal, screen time, AI (off / local only / remote allowed). One backend library, a GUI on it, then a `clayos-family` CLI/TUI on the same backend. | For each toggle, a test kid tries the forbidden action and is blocked; the allowed action still works; the parent's account is unaffected |
| L3 | Best existing apps, improved | A curated, age-grouped set: GCompris, Tux Paint, KTouch (Arabic + English layouts), Kiwix (offline Arabic/English Wikipedia for kids), Thonny (Python), block coding (Scratch-compatible), math/geography/astronomy apps. Arabic translation and RTL gaps fixed and sent upstream where possible. | Each app launches in both languages; Arabic text renders right-to-left; no app gets network access when its kid toggle says no |
| L4 | Linux Quest + Linux lessons | (a) A story adventure: each level is solved with a real command in a SANDBOXED terminal, with bilingual narration and Arabic explanations of every concept, from Little Ones up to Makers. (b) A lesson track for teens and adults, from the shell to "build your own Linux" (a tie-in with CLAY). An Arabic glossary of Linux terms. | Every level is solvable by its reference solution and NOT by wrong ones; sandbox-escape tests (the kid cannot touch real files or the network); both languages complete |
| L5 | Islamic suite | Quran reader: Uthmani text from Tanzil, verified by checksum and never modified, plus translations and recitation where the license allows, and a hifz helper per child. Prayer times: offline city database, method chosen by region, optional adhan notification. Hijri calendar (Umm al-Qura), with Ramadan and Eid reminders. Kids' games: Arabic letters / Noorani-style reading, duas and adhkar, prophet stories quiz, wudu and salah steps. Calligraphy tracing and Islamic geometric patterns. | Quran text checksum matches its source exactly. Prayer times match a reference table for test cities within 1 minute. **Every piece of religious content is reviewed and approved by the user (or a scholar the user names) before release.** |
| L6 | AI tutor + AI games | A provider layer with a LOCAL backend (Ollama; OBLIGATORY; auto-sized: a hardware probe of RAM, VRAM and GPU vendor (NVIDIA CUDA / AMD ROCm / Intel or Vulkan / CPU) picks a model tier from about 1B on low-end machines to 7–14B+ on strong ones, and the parent can override it; models can be preloaded on the Family ISO or downloaded once) and a REMOTE backend (an API key the parent sets), chosen per child in the Family app. A child-safe system prompt and an output filter. AI games: story co-writer, quiz master, "explain this command" in Arabic/English, conversation practice. The AI must not issue religious rulings; it refers the child to a parent. | A kid set to "local only" cannot reach the remote provider (network-level test); it works fully offline; the tier selector picks the documented tier for each simulated hardware profile; a set of unsafe prompts is refused; no data leaves the machine unless the parent allows it |
| L7 | CLAYOS Family ISO | A second live-build ISO (from C5) with clayos-learn preinstalled and a first-boot wizard (parent account, kids, language, city). | In QEMU: ISO, then install, then the wizard, then a kid logs in and sees only the allowed apps |

## Overall order
C0 → C1 → C2 → **L1 → L2 → L3 → L4 → L5 → L6** → C3 → C4 → C5 (+L7) → C7 release clayos v0.1
(C6, migrating the real server, stays optional and needs explicit approval.)

## Notes and risks
- **Religious accuracy is non-negotiable.** The Quran text comes only from a verified source, unmodified,
  with its checksum checked. Duas, stories and quizzes need a human review by the user before release.
  The AI must never generate rulings (fatwa) or Quran text.
- **Licenses:** the Tanzil text is CC BY 3.0 and must not be modified. Recitation audio and translations each have
  their own terms, so each source gets a license record before it ships.
- **Local AI scales to the machine.** Tiers are chosen from detected hardware. The supervisor's host (no GPU) can only
  test the small tier for real. The larger tiers are tested through the selection logic (simulated hardware
  profiles) and must be confirmed on real hardware before release.
- **Size:** this track is larger than C1–C5 together. Expect v0.1 to take noticeably longer.
