# A check that passes for the wrong reason

A green check says "the thing I measured was true". It does **not** say *why* it was true.

**The L2 example.** The helper must refuse to manage any account that is not a kid. The check:
"ask the helper to manage `nosuchuser`; it must refuse". Then the mutation removed the helper's
"is this a kid?" question entirely, and the check stayed green. The broken helper *tried*, and
`setfacl` failed because `nosuchuser` does not exist on the machine. The refusal came from the
machine, not from the helper's judgement. The check could not tell the two apart.

**The fix:** test on something that exists. The check now asks the helper to manage `clayos`, the
parent, which is a real account. Only the helper's own judgement can refuse that one.

**How we catch these:** the *mutation*. Break the exact thing the check claims to guard, and the
check must turn red. If it stays green, the check is measuring something else.
See [00-how-we-work/03-gates-and-mutations.md](../00-how-we-work/03-gates-and-mutations.md).

## شرح بالعربية
فحصٌ ناجح لسببٍ خاطئ يشبه **جهاز إنذار الضغط الذي لا يرنّ**: هل المريض مستقر فعلاً، أم أن الحسّاس مفصول؟
الشاشة الهادئة لا تخبرك أيّهما. لذلك نختبر الإنذار نفسه: نُحدث الخلل عمداً (الطفرة / mutation) ونتأكّد أن
الإنذار يرنّ. وفي مثالنا كان "الرفض" يأتي من النظام (المستخدم غير موجود أصلاً)، لا من حُكم البرنامج المساعد،
فاختبرناه على حسابٍ **موجود فعلاً** (حساب الوالد) حتى لا يرفضه إلا حُكم البرنامج.

## Try it yourself
```sh
setfacl -m u:nosuchuser:r somefile   # fails: "Invalid argument" - the MACHINE refuses
setfacl -m u:$USER:r somefile        # works: a real user, so only a rule of yours could refuse it
```
Question: in your own scripts, which "error" checks would still pass if the code they guard were deleted?
