# The CLAYOS Learn progress API

**This file is the contract.** L2 (the Family app and the parent's
report), L3 (the curated apps), L4 (the Linux Quest and the lessons),
L5 (the Islamic suite) and L6 (the AI tutor) all build on the API
described here. It is stable: a change that breaks it is a change that
breaks every milestone after this one, and it has to be made here, in
this file, first.

The API is the Python module `clayos_learn.progress`, which ships in
`/usr/lib/python3/dist-packages`, and the command `clayos-progress`,
which is a thin face of the same module.

## Where the progress lives

| | |
|---|---|
| file | `$XDG_DATA_HOME/clayos-learn/progress.db`, default `~/.local/share/clayos-learn/progress.db` |
| mode | `0600`, in a directory of mode `0700` |
| owner | the user who created it, and nobody else |
| format | SQLite 3, from Python's standard library (`sqlite3`), nothing else |

The store is **per user, per machine**. It is never system-wide, never
shared between two accounts, and it never goes near the network. A
child's progress is the child's own, and it stays on the computer.

**Removing the package does not remove the progress.** `clayos-learn-hub`
can be purged and `~/.local/share/clayos-learn/progress.db` stays where
it is. That is deliberate: a package removal is a decision about the
software, not about the child, and a program that quietly deleted a
child's stars because a package was upgraded would be a program nobody
could trust with a child's data.

## The module

```python
from clayos_learn.progress import ProgressStore

with ProgressStore() as store:
    profile = store.profile()
    store.set_profile(language="ar", group="little")
    store.award("org.example.App.desktop", "star", 3)
    totals = store.totals("org.example.App.desktop")
```

### `ProgressStore(path=None, timeout=10.0, create=True)`

Opens the store. `path` defaults to `$XDG_DATA_HOME/clayos-learn/progress.db`.
With `create=False` a missing database is an error rather than an empty
store.

The store is safe to use from several processes at once: WAL journalling
and `BEGIN IMMEDIATE` mean two writers queue instead of overwriting each
other. This is tested, not hoped for.

### `profile() -> Profile`

The learner's profile: `language` (`"en"` or `"ar"`), `group` (one of
`little`, `explorers`, `makers`, `grownups`, or `None`) and
`display_name` (free text, or `None`).

### `set_profile(language=None, group=None, display_name=None) -> Profile`

Changes the profile. Only the fields that are given are changed. An
unknown language or an unknown group is refused with
`InvalidValueError`: the catalogue and the hub agree on a fixed list of
each, and a typo would silently create a second world.

### `award(app_id, kind, value=1) -> int`

Records an award and returns the new total for that app and kind.

* `kind` is one of `star`, `badge`, `level`. Anything else is refused
  with `UnknownKindError`.
* `value` is a positive whole number. Three stars is one award of
  three, not three awards.
* `app_id` is the **desktop file id** of the app, exactly as the
  catalogue names it (`org.kde.gCompris.desktop`).

### `totals(app_id=None) -> dict`

With no argument: `{app_id: {kind: total}}`.
With an app id: `{kind: total}`.

### `grand_totals() -> dict`

`{kind: total}` over every app.

### `report() -> dict`

The parent's report:

```python
{
  "database": "/home/child/.local/share/clayos-learn/progress.db",
  "profile": {"language": "ar", "group": "little", "display_name": "Sara"},
  "apps": [{"app_id": "org.example.App.desktop", "totals": {"star": 3}}],
  "totals": {"star": 3},
  "generated_at": 1760000000,
}
```

The report is **read-only in fact, not just in promise**: it is produced
on a second database connection, opened with SQLite's own `mode=ro`, so
it cannot write even if a future caller tried to.

### Errors

| error | when |
|---|---|
| `InvalidValueError` | a value the store will not accept (an unknown language, a group that does not exist, an award value of zero) |
| `UnknownKindError` | an award kind that is not `star`, `badge` or `level` |
| `CorruptStoreError` | the database file is not a readable database |
| `ReadOnlyStoreError` | the database cannot be written to |
| `ProgressStoreError` | anything else about the store |

All of them derive from `ProgressError`.

**A store that cannot be used is refused, never reset.** A corrupt
database, a read-only database and a database from a newer CLAYOS all
raise, with a message that says what is wrong and where the file is, and
the file is left **exactly as it was found**. No code path in this
module deletes, truncates or recreates an existing database.

## The schema

| version | what it is |
|---|---|
| 1 | `schema_version`, `profile` (id, language, group_id), `awards` (id, app_id, kind, value, awarded_at) |
| 2 | adds `profile.display_name` and the `awards_by_app` index |

The current version is **2**. A database at an older version is migrated
forward **in place** when it is opened, and nothing is lost: the
migration is a table alteration and an index, and the rows stay. A
database at a **newer** version is refused, because this code cannot
know what a newer CLAYOS wrote into it.

The version lives in the `schema_version` table, one row.

## The command

```
clayos-progress profile
clayos-progress set-profile --language ar --group little [--name NAME]
clayos-progress award APP star|badge|level [VALUE]
clayos-progress totals [--app APP]
clayos-progress report [--json]
```

The output is one `key=value` per line, so a script can read it without
parsing prose:

```
language=ar group=little name=-
app=org.example.App.desktop kind=star value=3 total=3
overall kind=star value=3
```

Exit status: `0` success, `1` the store could not be opened or used,
`2` the command line was not understood.

## What the tests promise

The unit tests ship with the package, in
`/usr/share/clayos-learn/tests/`, and they run in two places: at package
build time (`dh_auto_test`) and inside the guest, by the L1 gate. The
same tests, in both places.

| what is tested | what it proves |
|---|---|
| the profile is saved and read back | the store remembers |
| an unknown language, group or award kind is refused | values are validated |
| a version 1 database is migrated | the migration keeps its contents |
| two writers at the same time award 25 stars each | no update is lost |
| a corrupt database raises and is not reset | a broken file is not thrown away |
| a read-only database raises and is not reset | the same, for the other way of being unable to use it |
| the database is 0600 in a 0700 directory | the progress is private |

## See also

* [the learning plan](../LEARNING-PLAN.md) — the track this is the first
  step of
* [the ROADMAP](../ROADMAP.md) — the milestones and their gates
* `clayos-learn(1)` and `clayos-progress(1)` — the manual pages
