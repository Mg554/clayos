# 3. Gates and mutations: the alarm must be able to sound

This is the single most important idea in the project.

## A check that cannot fail is worse than no check

A check that always says PASS looks exactly like a check that passed. It gives false confidence,
the most dangerous kind. So every check in every gate is **proven able to fail**.

## How: a mutation

A *mutation* is a small, deliberate break of the product, made only inside a test machine, that the
check is supposed to catch. The mutation script builds the system **with the break**, boots it, and
confirms that **exactly the expected check fails**, and fails **for the right reason**.

> **ICU lens.** You test the alarm by simulating the condition: disconnect the lead, see the
> "LEADS OFF" alarm. If you only ever see a quiet monitor, you do not know whether the patient is
> fine or the monitor is broken.

## A real example (L1, 2026-10-21)

The L1 gate has a check: *"removing the hub leaves no file behind."* The mutation `leaky-package`
makes the package's removal script put one of its files back.

**Run 1:** the mutation did not make the check fail. Why? The removal had already deleted the
folder, so writing the file failed silently. *The mutation did not happen.* Fix: create the folder first.

**Run 2:** still no failure, and this time the **check** was broken. Its helper read the file list
from the wrong place, so the list of leftovers was *always empty*, and the check had been green since
the day it was written. It had never looked at anything.

**Run 3:** the fixed check now failed, but it listed `/.`, `/etc`, `/usr`… as "leftovers".
Those folders exist on every system. The check could no longer pass at all, and the mutation's
"success" proved nothing. I caught this in the report and stopped it before it was recorded as proof:

```
CHECK FAIL removing the hub leaves no file behind :: after dpkg -r (rc=0) these files are
still there: /. /etc /etc/fonts /etc/fonts/conf.d /etc/fonts/conf.d/99-clayos-learn-fonts.conf /usr …
```

**Run 4:** directories skipped, configuration files kept until purge (that is Debian policy), and:

```
CHECK FAIL removing the hub leaves no file behind :: after dpkg -r (rc=0) these files are still
there: /usr/share/clayos-learn/catalog.d/README.md
```

Exactly the one leaked file. And on the normal, unmutated system the check passes. **Both sides
proven.** That is what "a check that can fail, for the right reason" means.

## The rules that follow from this

1. Every check has a **named** mutation, and its result is quoted in the milestone report.
2. A mutation must fail the check **for the right reason** (read the detail line, not just FAIL).
3. **Never weaken a gate** to make it pass. If a check is wrong, fix it, and prove it again both ways.
4. A lint fix is a code change: run the gate after it (C2 learned this the hard way, see
   [C2](../01-milestones/C2.md)).

### شرح بالعربية
**الفحص الذي لا يمكن أن يفشل أخطر من عدم وجود فحص**، لأنه يعطي طمأنينة كاذبة. لذلك "نُمرِض" النظام عمدًا
داخل جهاز تجريبي (وهذا ما نسميه *طفرة* mutation) ونتأكد أن الإنذار يرنّ فعلًا، وللسبب الصحيح.
مثل اختبار جهاز المراقبة في العناية المركزة: تفصل السلك عمدًا لترى إنذار "LEADS OFF"؛ فالشاشة الهادئة
وحدها لا تخبرك هل المريض بخير أم الجهاز معطّل.
