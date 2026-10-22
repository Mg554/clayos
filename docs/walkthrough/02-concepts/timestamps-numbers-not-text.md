# Concept: read a time as a NUMBER, not as text

**Where it appeared:** 2026-10-22 ~14:55, L2, the screen-time counter, triggered by *your* timezone change.

The counter asked the login manager (logind) when a child's session started, and got **display text**:

```
$ loginctl show-session 3 -p Timestamp --value
Thu 2026-10-22 10:38:59 EEST
```

Python had to turn that text back into a moment in time. It recognises the zone names "UTC", "GMT" and the
machine's *own* zone, but not others. The package build runs in a UTC container, so it could not read "EEST". The first fix
cut the zone name off and assumed "local time". That is correct on normal days, but on the night the clocks go back,
00:00–01:00 happens **twice**, and "00:30" without a zone is ambiguous. A child's screen time could be off by an hour.

The robust way is to ask for the **number** the system stores internally: microseconds since 1 January 1970, UTC.
It has no zone and no ambiguity:

```
$ busctl get-property org.freedesktop.login1 /org/freedesktop/login1/session/_33 \
      org.freedesktop.login1.Session Timestamp
t 1792585139123456
```

> **ICU lens.** It is the same reason drug doses are charted as numbers with units, never as "half a vial":
> text meant for humans is easy to misread later; a number in a defined unit is not.

## Try it (safe)
```
$ date +%s                # now, as a number (seconds since 1970)
$ date -d @1792585139     # that number, shown in your zone
$ TZ=UTC date -d @1792585139   # the same number, shown in UTC — same moment, different text
```

### شرح بالعربية
النصّ المكتوب للبشر (مثل "Thu 10:38 EEST") يصعب على البرامج قراءته بدقّة، خصوصًا ليلة تغيير الساعة حين تتكرّر الساعة
نفسها مرتين. الحلّ أن نطلب **الرقم** الذي يخزّنه النظام (عدد الميكروثواني منذ 1970) فلا منطقة زمنية ولا التباس،
مثل كتابة جرعة الدواء رقمًا بوحدة واضحة بدل "نصف أمبولة".
