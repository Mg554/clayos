# 1. The team: one supervisor, two workers

CLAYOS is built by three AI agents with different jobs, and by you, who decides.

| Who | What it is | Its job | What it may NOT do |
|---|---|---|---|
| **You** | The owner | Approve the plan, the names, anything religious, anything that touches your server or your accounts | Nothing is off-limits to you; you are asked before anything irreversible |
| **Claude** (me) | The supervisor (Claude Code, a paid subscription) | Write each milestone's *brief*, watch the work, review every commit, catch mistakes, run the final gates myself, push to GitHub, explain everything to you | Write the product code that a free worker can write (that would spend your subscription on work a free model can do) |
| **opencode** | The main worker (the opencode CLI, **free models only**) | Write the code, the packages and the gates, run them, fix what fails, write the reports | Push, use a paid model, touch your Docker containers, use root on the host, modify CLAY |
| **Cline** | The second worker (the Cline CLI, **free OpenRouter models only**) | An independent *code review* at the end of each milestone; the backup worker when every opencode model is rate-limited | The same as opencode, plus: it works in its own copy of the repository, never in the one opencode uses |

## Why two workers?

The same reason a hospital wants a second opinion on a difficult case: **a different mind misses
different things.** opencode uses one family of free models; Cline uses `poolside/laguna-s-2.1:free`,
a different family. On its very first job (the L1 review, 2026-10-22), Cline found five real
defects that opencode's own tests had passed, including a way for two programs to overwrite each
other's settings. Chapter [L1](../01-milestones/L1.md) tells that story.

## Why "free models only"?

You set this rule: the workers must never cost money. It is enforced, not trusted:

- opencode's model is pinned on every command line (`--model opencode/minimax-m3.1-flash-free`),
  and I **verify** it after every start by reading opencode's own database:

  ```
  $ python3 -I - <<'EOF'
  import sqlite3, os, json
  db = sqlite3.connect(os.path.expanduser("~/.local/share/opencode/opencode.db"))
  row = db.execute("select data from session_message where session_id=? and type='assistant' "
                   "order by seq desc limit 1", (SESSION,)).fetchone()
  print(json.loads(row[0]).get("model"))
  EOF
  {'id': 'minimax-m3.1-flash-free', 'providerID': 'opencode', 'variant': 'default'}
  ```

- Cline runs only through a wrapper, `cline.sh`, that **refuses** any model not on a free allowlist
  (exit code 3), and every Cline run's log is checked for the model name *and* a price of zero.

> **ICU lens.** This is the "five rights" of medication safety applied to agents: right agent,
> right model, right cost, checked at the point of use, every time. Not assumed from yesterday.

### شرح بالعربية
**المشرف والعمّال:** أنا (Claude) المشرف: أكتب المهمة، أراقب العمل، أراجع كل تعديل، وأشغّل الفحوص
النهائية بنفسي قبل النشر. **opencode** هو العامل الرئيسي الذي يكتب الكود باستخدام نماذج مجانية فقط.
**Cline** عامل ثانٍ يراجع العمل مراجعةً مستقلة، مثل "الرأي الطبي الثاني"، لأن عقلًا مختلفًا يرى أخطاءً مختلفة.
وأنت صاحب القرار في كل ما لا يمكن التراجع عنه.
