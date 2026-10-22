# Journaling filesystems (ext2 vs ext4)

Writing one file touches several places on the disk: the data itself, the file's record (its *inode*),
the folder that lists it, and the map of free space. If the power or the USB cable goes in the middle,
some of those places are updated and some are not. The filesystem is now **inconsistent**.

- **ext2 (no journal):** after a crash, nobody knows which writes were half done, so `e2fsck` must check
  **the whole disk**, which takes minutes to hours, and half-written files may be damaged.
- **ext4 (journal):** before changing the real places, it first writes a short note into a reserved
  area, the *journal*: "I am about to change these blocks". After a crash, it **replays** or discards
  those notes in seconds, and the structure is consistent again.

By default (`data=ordered`) ext4 journals the *structure* (metadata), and writes file data before the
metadata that points to it. A crash can still lose the last few seconds of writing, but it does not
corrupt the filesystem.

**What a journal does NOT do:** it does not stop the disconnects (on this server they come from USB),
and it is not a backup. It makes a disconnect *cheap*, not impossible.

## Try it yourself
```sh
findmnt -no FSTYPE,OPTIONS /mnt/WD        # which filesystem, and with which options
ls /proc/fs/jbd2/                         # one folder per mounted journal (jbd2 = the journal layer)
sudo dumpe2fs -h /dev/sdf1 2>/dev/null | grep -iE 'features|journal'   # read-only: the features list
```
Question: why does `has_journal` appear in the features list on ext4 but not on ext2?

### شرح بالعربية
نظام الملفات ذو **السجلّ (journal)** يشبه ما يفعله الممرض عند إعطاء دواء: **يكتب في الملف أولاً ما سيفعله، ثم
ينفّذ**. فإذا انقطع العمل فجأة (تسليم مناوبة طارئ)، يعرف من يأتي بعده بالضبط ما الذي اكتمل وما الذي لم يكتمل، دون
أن يعيد فحص المريض كله من البداية. أما ext2 فلا يكتب شيئاً مسبقاً، فبعد أي انقطاع يجب فحص القرص كله.
ملاحظة مهمة: السجلّ لا يمنع انقطاع الكابل، ولا يغني عن النسخ الاحتياطي؛ هو فقط يجعل الانقطاع أقل ضرراً.
