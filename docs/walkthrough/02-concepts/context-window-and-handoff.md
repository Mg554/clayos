# Concept: an AI's "context window", and why we hand off like a shift change

**Where it appeared:** 2026-10-22 ~12:10, L2. opencode stopped with:

```
Error: Your request resulted in more tokens than this model's maximum context length allows.
```

An AI model reads the *whole conversation so far* every time it answers. That conversation (every command,
every output, every file it read) is its **context**, measured in *tokens* (roughly ¾ of a word each). Each model
has a maximum. The L2 session had grown through hundreds of commands and long logs; the model it was moved to
(`glm-5.3-flash-free`, after the first one's provider went down) has a smaller maximum, so the session no longer fit.

Retrying cannot help: the history only gets longer. The fix is what a ward does at the end of a shift:
**a written handoff** (l2/HANDOFF-1.md (a private supervision file)) that says what the patient's state is, what
was done, what is pending, and the rules, and a **fresh session** that starts from it. The work itself is safe:
it lives in git commits and notes, not in the AI's memory.

### شرح بالعربية
النموذج الذكي "يقرأ" كل المحادثة السابقة في كل مرة يجيب فيها، ولهذه الذاكرة حدّ أقصى. حين امتلأت، كتبتُ **ملخّص تسليم**
مكتوبًا وبدأتُ جلسة جديدة منه، تمامًا مثل تسليم المناوبة في العناية المركزة: لا تُنقل كل تفاصيل الساعات الماضية،
بل الحالة الحالية، وما أُنجز، وما هو معلّق. والعمل نفسه محفوظ في git، لا في ذاكرة النموذج.
