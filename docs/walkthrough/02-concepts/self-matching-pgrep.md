# Concept: the searcher that finds itself (`pgrep -f`)

**Where it appeared:** my handover scripts (C1, C2, L2), and opencode's broad `pkill -f`.

`pgrep -f PATTERN` lists processes whose **full command line** matches PATTERN.
The trap: the command you are running is a process too, and *its* command line contains PATTERN.

## Try it (safe, any Linux shell)

```
$ sleep 300 &
$ bash -c 'pgrep -af sleep'
12345 sleep 300
12350 bash -c pgrep -af sleep        ← the searcher found itself
```

`pgrep` itself skips its own process, but not the **shell** that started it. So a loop like
`while pgrep -f verify; do sleep 5; done`, run from a script whose command line mentions "verify",
waits forever.

## Fixes

1. Match something your own command line cannot contain, e.g. `pgrep -f '(^|/)bash \./scripts/verify-'`
   (the backslash-dot in the pattern is not literally `./scripts/verify-` in your own command line).
2. Better: **don't search, remember.** Save the PID when you start a process (`echo $! > run.pid`) and
   check that exact PID later (`kill -0 "$(cat run.pid)"`). This is the *pidfile* rule the gates use.

## Why broad `pkill -f qemu` is dangerous
It kills **every** process whose command line contains "qemu": your own virtual machines, a
monitoring script that merely mentions qemu, even the shell that ran `pkill`. Stopping by exact PID
is the surgical way.

### شرح بالعربية
الأمر `pgrep -f` يبحث عن العمليات بنص سطر الأوامر الكامل، لكن **الصدفة (shell) التي تشغّل البحث تحتوي النص نفسه**،
فتجد نفسها! والحل: احفظ رقم العملية (PID) عند تشغيلها وتحقّق منه لاحقًا بدل البحث بالاسم، مثل وضع
سوار تعريف على المريض بدل مناداته باسمٍ قد يتشابه مع غيره.

## A second pgrep trap: the 15-character name (my own slip, 2026-10-22 23:38)
My wait loop asked `pgrep -x qemu-system-x86_64` "is a QEMU running?". It **never** matched, even
while one was. The kernel keeps a process's short name in only 15 characters (`qemu-system-x86`),
and `-x` compares against that short name. pgrep even printed a warning, which I only saw in the log
afterwards. The fix: `pgrep -f '^qemu-system'` matches the full command line instead.
*Lesson: a guard you never saw fire may not be a guard.* (That is the same idea as
[passing for the wrong reason](passing-for-the-wrong-reason.md).)

### شرح بالعربية
النواة تحفظ اسم العملية القصير بـ15 حرفاً فقط، فالاسم الطويل لا يطابق أبداً مع `-x`. استخدم `-f` للبحث في سطر الأمر كاملاً.
```sh
cat /proc/self/comm            # the short name the kernel keeps
pgrep -x qemu-system-x86_64    # warns and matches nothing
pgrep -af '^qemu-system'       # matches on the full command line
```

## And once more, with pkill (my slip, 2026-10-23 01:05)
I wanted to stop a small helper script of mine, `l3-session.sh`, and typed `pkill -f 'tmp/l3-session.sh'`
in the same command line as other work. `-f` searches every process's *full command line*, and my own
shell's command line contained that same text, so **pkill killed the shell that ran it** (exit 144).
No harm was done beyond my own command, but it broke a rule I had written for the workers: *stop
processes by exact PID or pidfile, never `pkill -f`*. Rules apply to the supervisor too.
