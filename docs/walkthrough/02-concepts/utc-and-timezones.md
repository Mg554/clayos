# Concept: UTC, local time, and changing a server's timezone

**Where it appeared:** 2026-10-22, when you switched this server from `US/Eastern` to `Asia/Hebron`.

Linux keeps **one** clock internally: **UTC** (Coordinated Universal Time). A *timezone* is only a rule for
*displaying* that clock and for deciding when "every day at 12:18" happens. That is why changing it is safe:
no stored time is rewritten.

```
$ timedatectl
               Local time: Thu 2026-10-22 09:44 EEST      ← what you see (Palestine summer time, UTC+3)
           Universal time: Thu 2026-10-22 06:44 UTC       ← what is stored
                Time zone: Asia/Hebron (EEST, +0300)
```

| What | Affected by the timezone? |
|---|---|
| File times, database rows, journal entries | No, stored in UTC; only *displayed* differently |
| `OnCalendar=` timers and daily cron jobs | **Yes**: "12:18" now means 12:18 Palestine time |
| `*/5 * * * *` (every 5 minutes) cron jobs | No |
| Programs already running | Keep the old zone until restarted (e.g. a container with `/etc/localtime` mounted) |

`/etc/localtime` is just a symbolic link to a rules file: `ls -l /etc/localtime` →
`/usr/share/zoneinfo/Asia/Hebron`. Daylight-saving dates for Palestine change by government decision, so keeping
the `tzdata` package updated (Debian does this) keeps the clock right.

## Try it (safe: changes nothing)
```
$ date                         # your local time
$ TZ=UTC date                  # the same moment in UTC
$ TZ=Asia/Tokyo date           # …or anywhere: TZ only affects this one command
```

### شرح بالعربية
يحتفظ لينكس بساعة واحدة فقط بتوقيت **UTC** العالمي، و"المنطقة الزمنية" مجرد طريقة **لعرض** هذا الوقت ولتحديد متى
تعمل المهام اليومية. لذلك تغيير المنطقة آمن: لا يُعدَّل أي وقت مخزَّن. مثل تسجيل الأدوية في المستشفى بتوقيت موحّد،
ثم عرضه لكل قسم بتوقيته المحلي: السجلّ واحد، وطريقة العرض هي التي تختلف.
