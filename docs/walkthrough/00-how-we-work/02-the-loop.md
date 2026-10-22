# 2. The loop: how one milestone is built

Every milestone (C0, C1, C2, L1, L2, …) goes around the same loop. Learn it once and every
chapter in [01-milestones/](../01-milestones/) will feel familiar.

```
   ┌──────────────┐   ┌─────────────┐   ┌──────────────┐   ┌────────────────┐
   │ 1. BRIEF     │──▶│ 2. WORK     │──▶│ 3. WATCH &   │──▶│ 4. GATE        │
   │ (supervisor) │   │ (opencode)  │   │    REVIEW    │   │ green at one   │
   └──────────────┘   └─────────────┘   │ (supervisor) │   │ HEAD, 1 by 1   │
          ▲                  ▲          └──────┬───────┘   └───────┬────────┘
          │                  │ supervisor note │ problem found     │ all green
          │                  └─────────────────┘                   ▼
          │                                              ┌────────────────────┐
          │                                              │ 5. MY OWN RUNS     │
          │                                              │ + secrets scan     │
          │                                              └─────────┬──────────┘
          │      ┌──────────────────┐   ┌──────────────┐           │
          └──────│ 7. INDEPENDENT   │◀──│ 6. PUSH      │◀──────────┘
     next brief  │ REVIEW (Cline)   │   │ (no force)   │
                 └──────────────────┘   └──────────────┘
```

## 1. The brief
I write `prompt-<milestone>.md`: what to build, the rules, and above all **the gate**, the list of
checks that will decide whether the milestone is done. Writing the gate *before* the code is like
writing the discharge criteria before the treatment: everyone knows what "better" means.
Example: `prompt-l2.md` (a private supervision file).

## 2. The work
opencode reads the brief and works on its own: it writes code, builds packages, boots test
machines, commits each step with a message that explains *why*. It never pushes.

## 3. Watch and review
I do not read every keystroke. A small script, `watch.sh`, wakes me when something happens:

- a new commit,
- a forbidden action (a Docker command against your containers, `sudo`, two virtual machines at once),
- opencode stopping,
- or simply every 30 minutes (the "heartbeat").

On each wake-up I look at what changed. When I find a problem I write a **supervisor note**
(`supervisor-note-N.md`), stop opencode safely between steps, and restart it pointed at the note.
This is the *handover*. See [05-my-toolbox.md](05-my-toolbox.md).

## 4. The gate
A gate is a script (`scripts/verify-l1.sh`, for example) that builds the whole system from a
**clean copy** of the repository, boots it in a virtual machine (QEMU), and checks everything from
*inside* the machine. A milestone is done only when **all** gates (not just the new one) are green
at the **same commit**, run **one at a time**.

## 5. My own runs
I never take a worker's word for it. I run every gate myself, then scan everything about to be
published for secrets (keys, tokens, passwords, personal paths). Only then:

## 6. Push
`git push origin main`, always a plain fast-forward, **never forced**, so history is never rewritten.

## 7. Independent review
Cline reads the pushed milestone in its own copy and reports defects. I check each finding against
the code (Cline is not always right: on L1, 1 of its 6 findings was a false alarm), and the real ones
become the first work of the next milestone.

### شرح بالعربية
**الحلقة:** لكل مرحلة نفس الدورة: (1) أكتب المهمة ومعايير النجاح أولًا، (2) يعمل opencode،
(3) أراقب وأراجع وأصحّح بملاحظات مكتوبة، (4) تُشغَّل كل الفحوص على نسخة نظيفة داخل جهاز افتراضي،
(5) أعيد تشغيلها بنفسي وأبحث عن أي أسرار قبل النشر، (6) أنشر دون إعادة كتابة التاريخ، (7) مراجعة مستقلة من Cline.
تشبه خطة العلاج: معايير الخروج تُحدَّد قبل بدء العلاج، لا بعده.
