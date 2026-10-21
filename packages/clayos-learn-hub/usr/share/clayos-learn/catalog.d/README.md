# The CLAYOS Learn catalogue

THE CATALOGUE IS DATA, NOT CODE. This directory holds one JSON file per
learning app, and the hub reads them. Nothing in this directory is a
program, and nothing here is compiled.

L1 ships the format, the schema check and the empty state. L3 fills the
catalogue in with the curated apps.

## The format

One file per app, named `<something>.json`. The name is not meaningful;
the file is sorted by name and every file is read.

```json
{
  "desktop_id": "org.kde.gCompris.desktop",
  "groups": ["little", "explorers"],
  "subject": "math-logic",
  "title": {"en": "GCompris", "ar": "جيكومريس"},
  "blurb": {
    "en": "Maths, logic and reading games for young learners",
    "ar": "ألعاب الرياضيات والمنطق والقراءة للمتعلّمين الصغار"
  }
}
```

| field | what it is |
|---|---|
| `desktop_id` | the desktop file this app is installed as, with its `.desktop` suffix |
| `groups` | the age groups the app belongs to; at least one |
| `subject` | what the app is about: `math-logic`, `typing`, `linux`, `language`, `islamic`, `ai`, `reading`, `drawing` … |
| `title` | the name of the app, in English and in Arabic |
| `blurb` | one sentence about the app, in English and in Arabic |

## The rules

1. **The four age groups are fixed**, and their ids never change:
   `little` (5–8), `explorers` (9–13), `makers` (14+) and `grownups`
   (adults). The names are translated; the ids are not.
2. **Both languages are required.** A file with an English title and no
   Arabic title is refused, because a half-written entry is worse than
   no entry.
3. **An entry whose desktop file is not installed is HIDDEN.** The hub
   never shows an app it cannot start, and it never edits another
   package's desktop file to make an entry true.
4. **A malformed file is reported and skipped.** One bad file must not
   stop the hub from opening. The file is named in the hub's own report,
   so the mistake is findable.

## Checking a catalogue

The schema check reads every file in this directory and reports what is
wrong with it:

```
clayos-learn --check-catalogue
```

It exits 0 when every file is good, and 1 with a message per bad file
otherwise. The unit tests that cover these rules are in
`/usr/share/clayos-learn/tests/`.
