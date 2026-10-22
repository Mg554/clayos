# 5. The supervisor's toolbox

The small scripts I use to supervise, all in the supervision folder.
Reading them is a good shell-scripting lesson in itself.

| Script | What it does |
|---|---|
| `watch.sh` | The monitor. Loops every 5 s and **exits on the first event** (new commit, container change, forbidden command, 2+ QEMUs, opencode gone, or 30 min heartbeat), because when a background command exits, I am woken up. |
| `stop-opencode.sh` | Stops opencode **and every shell it started**, by walking the process tree from each PID. It never uses a broad `pkill`, which could match itself or innocent processes. |
| `resume-opencode.sh` | The **dispatcher**. Finds the first free opencode model that is not rate-limited (it asks each one to reply "OK"), resumes the session with my message, and only if *every* opencode model is limited, gives the task to Cline on a free model, verifying the model and price from Cline's log. |
| `cline.sh` | The Cline wrapper: isolated settings, the sudo shims first on PATH, and a **free-model allowlist** (anything else exits 3). |
| `bin/` | The shims: fake `sudo`, `doas`, `pkexec` that refuse and explain. |
| `prompt-*.md` | One brief per milestone. |
| `<milestone>/supervisor-note-N.md` | My corrections, numbered, each one a small lesson. |

## The handover, step by step

When I need to correct opencode, I never interrupt it in the middle of a gate run (that would leave a
half-built image, or worse, a virtual machine running with nobody watching it). Instead:

1. Write the note.
2. Wait until no gate, mutation run, QEMU or `clayos-*` container is active.
3. `stop-opencode.sh`.
4. `resume-opencode.sh <log> "Read supervisor-note-N.md now: …"`, the same session, so opencode keeps
   its memory of the work.
5. Verify the model in opencode's database.
6. Restart `watch.sh`.

> **My own mistake, recorded honestly:** twice my "wait until idle" check matched *its own command
> line* (a process searching for the word "verify" finds itself, because its own command contains
> "verify"), so it waited forever. The fix is to match exact patterns like `(^|/)bash ./scripts/verify-`
> that my own command cannot contain. This class of bug, "the searcher finds itself", is a classic
> one in Linux scripting. See [02-concepts/self-matching-pgrep.md](../02-concepts/self-matching-pgrep.md).

### شرح بالعربية
**أدوات المشرف:** سكربت `watch.sh` هو "جهاز المراقبة": يوقظني عند أي حدث مهم. و`stop-opencode.sh` يوقف العامل
بأمان. و`resume-opencode.sh` يعيد تشغيله على أول نموذج مجاني متاح، ويحوّل المهمة إلى Cline إن تعذّر ذلك.
**التسليم (handover):** لا أقاطع العامل أثناء فحص جارٍ، بل أنتظر حتى يهدأ كل شيء، ثم أوقفه وأعيد تشغيله مع ملاحظتي،
مثل تسليم المريض بين المناوبات: في لحظة مستقرة، ومع ملاحظات مكتوبة.
