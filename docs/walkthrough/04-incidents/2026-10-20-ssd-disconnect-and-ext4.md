# Incident: the SSD dropped off USB, and the move from ext2 to ext4

**When:** 2026-10-21 04:42 Palestine time (21:42 US Eastern on 10-20, as the server's clock then said).
**Impact:** two of my four final gate runs for C2 died mid-run; no data lost; C2's push was delayed.

## What happened
The project SSD (`/mnt/WD`) is a USB drive. It disconnected for a moment and came back under a new
name (`sde` → `sdf`). The old mount still pointed at the vanished device, so every file access returned:

```
ls: reading directory '/mnt/WD/clayos': Input/output error
```

The **SSD guard** script (it watches the kernel log for disconnects) stopped all project work at once.

## Why it was worse than it needed to be
The filesystem was **ext2**, which has **no journal**. After any unclean disconnect, ext2 must be
checked from end to end (`e2fsck`), and files being written at that moment can be corrupted.

## What we did
1. You unmounted the dead mount and ran a read-only check, `e2fsck -fn` (I was not allowed to: it
   needs root, and this session was itself running from the drive).
2. You remounted; I checked both git repositories with `git fsck`: clean.
3. After C2 was safely on GitHub, you converted the drive **in place** to ext4:
   `tune2fs -O has_journal,extent,dir_index,uninit_bg`, then `e2fsck -fyD`, then `ext4` in `/etc/fstab`.
4. I confirmed the journal is live: `/proc/fs/jbd2/sdf1-8` exists.

## Lesson
The disconnects come from USB, and a filesystem cannot stop them. A **journal** changes what a
disconnect costs: a few seconds of replay at the next mount instead of a full check and possible damage.
See [02-concepts/journaling-filesystems.md](../02-concepts/journaling-filesystems.md).

### شرح بالعربية
انفصل قرص المشروع لحظيًا. نظام الملفات **ext2** لا يملك "سجلًا" (journal)، فبعد أي انقطاع يجب فحص القرص كله،
وقد تتلف الملفات التي كانت تُكتَب. حوّلناه إلى **ext4** الذي يسجّل كل عملية قبل تنفيذها، كما يسجّل الممرض
الإجراء في ملف المريض قبل أو أثناء تنفيذه، فإذا انقطع شيء نعرف بالضبط أين توقفنا ونكمل بأمان.
