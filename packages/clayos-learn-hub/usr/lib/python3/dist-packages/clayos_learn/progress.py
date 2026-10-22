"""The CLAYOS Learn progress store.

One SQLite database per user, per machine:

    $XDG_DATA_HOME/clayos-learn/progress.db      (default ~/.local/share/...)

The directory is 0700 and the database file is 0600, both owned by the
user who owns them. The store is never system-wide, never shared between
users, and never touches the network. A child's progress is the child's
own, and it stays on the machine.

The API is STABLE: L2 (the Family app and the parent's report), L3 (the
curated apps), L4..L6 (the games, the lessons and the AI tutor) all call
this module and nothing else. The contract is written down in
``docs/learn/progress-api.md``; this docstring says the same thing in
short.

WHAT THIS MODULE GUARANTEES

  * a schema version table and forward migrations, so a database written
    by an older CLAYOS is upgraded in place and its contents survive;
  * WAL journalling and explicit transactions, so a second writer at the
    same moment does not lose an update;
  * values are validated before they are stored, and an unknown award
    kind is refused rather than quietly recorded;
  * a corrupt or read-only database raises a clear error and is NEVER
    silently reset. The file is left exactly as it was found. A child's
    progress is not something a program is allowed to throw away to make
    its own life easier.
"""

from __future__ import annotations

import os
import sqlite3
import time
import urllib.parse
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterator, List, Optional, Tuple

__all__ = [
    "AWARD_KINDS",
    "GROUP_IDS",
    "LANGUAGES",
    "SCHEMA_VERSION",
    "CorruptStoreError",
    "InvalidValueError",
    "ProgressError",
    "ProgressStore",
    "Profile",
    "ReadOnlyStoreError",
    "UnknownKindError",
    "default_database_path",
]


#: The current schema version. A database with a lower version is migrated
#: forward when it is opened; a database with a HIGHER version is refused,
#: because this code cannot know what a newer CLAYOS wrote into it.
SCHEMA_VERSION = 2

#: What can be awarded. Anything else is refused.
AWARD_KINDS = ("star", "badge", "level")

#: The languages the hub speaks.
LANGUAGES = ("en", "ar")

#: The four age groups. These ids are STABLE: the catalogue, the progress
#: store and every later milestone refer to a group by its id and never by
#: its name, because the names are translated and the ids are not.
GROUP_IDS = ("little", "explorers", "makers", "grownups")


# The version 1 schema, kept here so the migration test can build a REAL
# version 1 database and migrate it. A migration test that fakes the old
# schema is a test of the test.
SCHEMA_V1 = (
    "CREATE TABLE schema_version (version INTEGER NOT NULL);",
    "CREATE TABLE profile ("
    " id INTEGER PRIMARY KEY CHECK (id = 1),"
    " language TEXT NOT NULL DEFAULT 'en',"
    " group_id TEXT);",
    "CREATE TABLE awards ("
    " id INTEGER PRIMARY KEY AUTOINCREMENT,"
    " app_id TEXT NOT NULL,"
    " kind TEXT NOT NULL,"
    " value INTEGER NOT NULL,"
    " awarded_at INTEGER NOT NULL);",
)

#: The forward migrations, keyed by the version they produce. Every one of
#: them is written so that a database at version N becomes a database at
#: version N+1 without losing a row.
MIGRATIONS = {
    2: (
        "ALTER TABLE profile ADD COLUMN display_name TEXT;",
        "CREATE INDEX IF NOT EXISTS awards_by_app ON awards (app_id, kind);",
    ),
}


class ProgressError(Exception):
    """Base class for everything this module refuses to do quietly."""


class InvalidValueError(ProgressError, ValueError):
    """A value handed to the store is not one the store accepts."""


class UnknownKindError(InvalidValueError):
    """An award kind that is not one of :data:`AWARD_KINDS`."""


class ProgressStoreError(ProgressError):
    """The store could not be opened or used."""


class CorruptStoreError(ProgressStoreError):
    """The database file is not a database this code can read."""


class ReadOnlyStoreError(ProgressStoreError):
    """The database cannot be written to."""


@dataclass(frozen=True)
class Profile:
    """Who the learner is, and what they chose.

    ``language`` is one of :data:`LANGUAGES`; ``group`` is one of
    :data:`GROUP_IDS` or ``None`` when the learner has not chosen one
    yet; ``display_name`` is free text and may be ``None``.
    """

    language: str = "en"
    group: Optional[str] = None
    display_name: Optional[str] = None

    def as_dict(self) -> Dict[str, Optional[str]]:
        """The profile as plain data, for reports and for JSON."""
        return {
            "language": self.language,
            "group": self.group,
            "display_name": self.display_name,
        }


def default_database_path() -> Path:
    """Where the progress database lives for the current user.

    ``$XDG_DATA_HOME/clayos-learn/progress.db`` when ``XDG_DATA_HOME`` is
    set, and ``~/.local/share/clayos-learn/progress.db`` otherwise. The
    path is computed, never cached, so a test can point it somewhere else
    with the environment.
    """
    base = os.environ.get("XDG_DATA_HOME") or ""
    if not base:
        base = str(Path.home() / ".local" / "share")
    return Path(base) / "clayos-learn" / "progress.db"


def _is_our_kind(kind: str) -> bool:
    return isinstance(kind, str) and kind in AWARD_KINDS


class ProgressStore:
    """The per-user progress store.

    Open it, use it, close it::

        with ProgressStore() as store:
            store.set_profile(language="ar", group="little")
            store.award("org.example.App.desktop", "star", 3)
            print(store.grand_totals())

    The store is safe to use from several processes at once: WAL
    journalling plus ``BEGIN IMMEDIATE`` means two writers serialise
    instead of overwriting each other.
    """

    def __init__(
        self,
        path: Optional[os.PathLike] = None,
        timeout: float = 10.0,
        create: bool = True,
    ) -> None:
        """Open (or create) the store.

        :param path: the database file. The default is
            :func:`default_database_path`.
        :param timeout: how long to wait for another writer, in seconds.
        :param create: when false, an existing database is required; a
            missing file is an error rather than an empty store.
        """
        self.path = Path(path) if path is not None else default_database_path()
        self.timeout = float(timeout)
        self._conn: Optional[sqlite3.Connection] = None
        self._open(create)

    # -- opening and closing ----------------------------------------------------

    def _open(self, create: bool) -> None:
        if not self.path.exists():
            if not create:
                raise ProgressStoreError(
                    "no progress database at %s and this store was opened "
                    "with create=False" % self.path
                )
            self._prepare_directory()
            self._create_file()
        elif not os.access(str(self.path), os.R_OK):
            raise ProgressStoreError(
                "the progress database at %s cannot be read by uid %s"
                % (self.path, os.getuid())
            )
        elif not os.access(str(self.path), os.W_OK):
            # Refused HERE, with a message that says what is wrong, rather
            # than at the first write, where the caller is a long way from
            # the cause. A read-only store is not an empty store: nothing
            # is reset, nothing is deleted, and the file is left alone.
            raise ReadOnlyStoreError(
                "the progress database at %s is read-only for uid %s; its "
                "contents are untouched" % (self.path, os.getuid())
            )

        try:
            conn = sqlite3.connect(
                str(self.path), timeout=self.timeout, isolation_level=None
            )
        except sqlite3.Error as exc:
            raise self._wrap_open_error(exc)

        conn.row_factory = sqlite3.Row
        try:
            conn.execute("PRAGMA busy_timeout = %d" % int(self.timeout * 1000))
            # The schema version is read BEFORE anything is written, so a
            # database from a newer CLAYOS is refused without this code
            # having touched a single byte of it.
            version = self._read_version(conn)
            if version is not None and version > SCHEMA_VERSION:
                raise ProgressStoreError(
                    "the progress database at %s is at schema version %d, and "
                    "this CLAYOS understands version %d; it has been left "
                    "untouched" % (self.path, version, SCHEMA_VERSION)
                )
            # WAL: readers do not block the writer, and a writer that is
            # interrupted leaves the database readable.
            conn.execute("PRAGMA journal_mode = WAL")
            conn.execute("PRAGMA synchronous = NORMAL")
            conn.execute("PRAGMA foreign_keys = ON")
            self._ensure_schema(conn, version)
        except sqlite3.Error as exc:
            conn.close()
            raise self._wrap_open_error(exc)
        except ProgressError:
            conn.close()
            raise
        self._conn = conn
        self._tighten_permissions()

    def _wrap_open_error(self, exc: sqlite3.Error) -> ProgressError:
        message = str(exc)
        lowered = message.lower()
        if isinstance(exc, sqlite3.OperationalError):
            if "readonly" in lowered or "read-only" in lowered:
                return ReadOnlyStoreError(
                    "the progress database at %s cannot be written to (%s); "
                    "its contents are untouched" % (self.path, message)
                )
            if "unable to open database file" in lowered:
                return ProgressStoreError(
                    "the progress database at %s could not be opened (%s)"
                    % (self.path, message)
                )
            return ProgressStoreError(
                "the progress database at %s could not be opened (%s)"
                % (self.path, message)
            )
        if "not a database" in lowered or "malformed" in lowered:
            return CorruptStoreError(
                "the progress database at %s is not a readable database "
                "(%s); it has been left exactly as it was found and no "
                "progress has been reset" % (self.path, message)
            )
        return ProgressStoreError(
            "the progress database at %s could not be opened (%s)"
            % (self.path, message)
        )

    def _prepare_directory(self) -> None:
        directory = self.path.parent
        try:
            directory.mkdir(mode=0o700, parents=True, exist_ok=True)
            # mkdir's mode is masked by the umask, so it is set again here
            # to be certain: this directory holds a child's progress.
            os.chmod(str(directory), 0o700)
        except OSError as exc:
            raise ProgressStoreError(
                "the progress directory %s could not be created (%s)"
                % (directory, exc)
            )

    def _create_file(self) -> None:
        try:
            fd = os.open(str(self.path), os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o600)
        except FileExistsError:
            # Another writer created it between our check and here. That
            # is what two writers at the same moment look like, and it is
            # not an error.
            return
        except OSError as exc:
            raise ProgressStoreError(
                "the progress database %s could not be created (%s)"
                % (self.path, exc)
            )
        try:
            os.fchmod(fd, 0o600)
        finally:
            os.close(fd)

    def _tighten_permissions(self) -> None:
        """The database and its WAL files belong to their owner alone.

        SQLite creates the ``-wal`` and ``-shm`` files with the database's
        own mode, but only if the database's mode is already right. The
        file is created 0600 above; this makes sure an inherited mode
        does not survive, and that the journal files match it.
        """
        for suffix in ("", "-wal", "-shm"):
            candidate = Path(str(self.path) + suffix)
            if not candidate.exists():
                continue
            try:
                os.chmod(str(candidate), 0o600)
            except OSError:
                # Not ours to change (or the filesystem says no). The
                # store still works; the gate reports the mode it found.
                pass

    def _ensure_schema(
        self, conn: sqlite3.Connection, version: Optional[int]
    ) -> None:
        if version is None:
            self._create_schema(conn)
            return
        while version < SCHEMA_VERSION:
            steps = MIGRATIONS.get(version + 1)
            if not steps:
                raise ProgressStoreError(
                    "no migration from schema version %d to %d; the "
                    "progress database at %s has been left untouched"
                    % (version, version + 1, self.path)
                )
            with self._transaction(conn):
                for statement in steps:
                    conn.execute(statement)
                conn.execute(
                    "UPDATE schema_version SET version = ?", (version + 1,)
                )
            version += 1

    @staticmethod
    def _read_version(conn: sqlite3.Connection) -> Optional[int]:
        try:
            row = conn.execute(
                "SELECT version FROM schema_version LIMIT 1"
            ).fetchone()
        except sqlite3.OperationalError:
            # No such table: a database that is not ours yet.
            return None
        if row is None:
            return None
        return int(row[0])

    @staticmethod
    def _create_schema(conn: sqlite3.Connection) -> None:
        with ProgressStore._transaction(conn):
            for statement in SCHEMA_V1:
                conn.execute(statement)
            conn.execute(
                "INSERT INTO schema_version (version) VALUES (?)", (1,)
            )
            for statement in MIGRATIONS[2]:
                conn.execute(statement)
            conn.execute("UPDATE schema_version SET version = ?", (2,))
            conn.execute(
                "INSERT INTO profile (id, language, group_id, display_name) "
                "VALUES (1, 'en', NULL, NULL)"
            )

    @staticmethod
    @contextmanager
    def _transaction(conn: sqlite3.Connection) -> Iterator[sqlite3.Connection]:
        """One write transaction, committed or rolled back as a whole.

        ``BEGIN IMMEDIATE`` takes the write lock at the START of the
        transaction, so two writers queue instead of one of them failing
        at COMMIT time with "database is locked".
        """
        conn.execute("BEGIN IMMEDIATE")
        try:
            yield conn
        except BaseException:
            try:
                conn.execute("ROLLBACK")
            except sqlite3.Error:
                pass
            raise
        else:
            conn.execute("COMMIT")

    # -- reading and writing ----------------------------------------------------

    def _connection(self) -> sqlite3.Connection:
        if self._conn is None:
            raise ProgressStoreError("this progress store is closed")
        return self._conn

    def profile(self) -> Profile:
        """The learner's profile: language, group and display name."""
        return self._profile_from_row(
            self._connection().execute(
                "SELECT language, group_id, display_name FROM profile WHERE id = 1"
            ).fetchone()
        )

    @staticmethod
    def _profile_from_row(row) -> Profile:
        """The profile that one row of the profile table holds."""
        if row is None:
            return Profile()
        return Profile(
            language=row["language"] or "en",
            group=row["group_id"],
            display_name=row["display_name"],
        )

    def set_profile(
        self,
        language: Optional[str] = None,
        group: Optional[str] = None,
        display_name: Optional[str] = None,
    ) -> Profile:
        """Change the profile and return the new one.

        Only the fields that are given are changed. The language and the
        group are validated: an unknown language or an unknown group is
        refused, because the catalogue and the hub agree on a fixed list
        of each and a typo in one of them would silently create a second
        world.

        THE READ AND THE WRITE ARE ONE TRANSACTION.

        They used to be two: the current profile was read OUTSIDE the
        transaction, the three columns were then written back inside it.
        Two processes therefore interleaved like this:

            A: read (language=en, group=NULL)      <- outside the lock
            B: BEGIN IMMEDIATE; write group=little; COMMIT
            A: BEGIN IMMEDIATE; write language=ar, group=NULL; COMMIT

        and B's change was gone. The window between A's read and A's
        write is small, but it is a window, and the hub's language switch
        and ``clayos-progress set-profile --group`` are exactly two
        processes that write this row.

        So the row is read INSIDE the same ``BEGIN IMMEDIATE`` that
        writes it: the write lock is taken first, the row is read under
        it, and the columns that were not given are written back with the
        values that were just read. The profile that is returned is the
        one that was written, not the one that was read before the write.
        """
        if language is not None and language not in LANGUAGES:
            raise InvalidValueError(
                "unknown language %r; the hub speaks %s"
                % (language, " and ".join(LANGUAGES))
            )
        if group is not None and group not in GROUP_IDS:
            raise InvalidValueError(
                "unknown age group %r; the groups are %s"
                % (group, ", ".join(GROUP_IDS))
            )
        with self._transaction(self._connection()) as conn:
            current = self._profile_from_row(
                conn.execute(
                    "SELECT language, group_id, display_name FROM profile WHERE id = 1"
                ).fetchone()
            )
            new_language = current.language if language is None else language
            new_group = current.group if group is None else group
            new_name = current.display_name if display_name is None else display_name
            conn.execute(
                "UPDATE profile SET language = ?, group_id = ?, "
                "display_name = ? WHERE id = 1",
                (new_language, new_group, new_name),
            )
        return Profile(
            language=new_language, group=new_group, display_name=new_name
        )

    def award(self, app_id: str, kind: str, value: int = 1) -> int:
        """Record an award and return the new total for that app and kind.

        ``kind`` is one of :data:`AWARD_KINDS`; anything else is refused
        with :class:`UnknownKindError`. ``value`` is a positive whole
        number: three stars is one award of three, not three awards.
        """
        if not isinstance(app_id, str) or not app_id.strip():
            raise InvalidValueError("an award needs an app id")
        if not _is_our_kind(kind):
            raise UnknownKindError(
                "unknown award kind %r; the kinds are %s"
                % (kind, ", ".join(AWARD_KINDS))
            )
        if isinstance(value, bool) or not isinstance(value, int):
            raise InvalidValueError(
                "an award value must be a whole number, not %r" % (value,)
            )
        if value <= 0:
            raise InvalidValueError(
                "an award value must be greater than zero, not %r" % (value,)
            )
        with self._transaction(self._connection()) as conn:
            conn.execute(
                "INSERT INTO awards (app_id, kind, value, awarded_at) "
                "VALUES (?, ?, ?, ?)",
                (app_id, kind, value, int(time.time())),
            )
            row = conn.execute(
                "SELECT COALESCE(SUM(value), 0) FROM awards "
                "WHERE app_id = ? AND kind = ?",
                (app_id, kind),
            ).fetchone()
        return int(row[0])

    def totals(self, app_id: Optional[str] = None) -> Dict[str, int]:
        """The totals for one app, or for every app.

        With no argument the result is ``{app_id: {kind: total}}``. With
        an app id it is ``{kind: total}``.
        """
        if app_id is None:
            rows = self._connection().execute(
                "SELECT app_id, kind, COALESCE(SUM(value), 0) AS total "
                "FROM awards GROUP BY app_id, kind"
            ).fetchall()
            result: Dict[str, Dict[str, int]] = {}
            for row in rows:
                result.setdefault(row["app_id"], {})[row["kind"]] = int(row["total"])
            return result
        rows = self._connection().execute(
            "SELECT kind, COALESCE(SUM(value), 0) AS total FROM awards "
            "WHERE app_id = ? GROUP BY kind",
            (app_id,),
        ).fetchall()
        return {row["kind"]: int(row["total"]) for row in rows}

    def grand_totals(self) -> Dict[str, int]:
        """The totals over every app: ``{kind: total}``."""
        rows = self._connection().execute(
            "SELECT kind, COALESCE(SUM(value), 0) AS total FROM awards "
            "GROUP BY kind"
        ).fetchall()
        return {row["kind"]: int(row["total"]) for row in rows}

    def app_totals(self) -> Dict[str, Dict[str, int]]:
        """The totals per app: ``{app_id: {kind: total}}``."""
        return self.totals()

    def report(self) -> Dict[str, object]:
        """A read-only report for the parent.

        The report is produced on a SECOND connection, opened read-only by
        the database itself (``mode=ro``), so it is not merely a promise
        that the report does not write: it cannot write. L2 shows this to
        the parent; L1 only has to produce it.
        """
        if not self.path.exists():
            return {
                "database": str(self.path),
                "profile": Profile().as_dict(),
                "apps": [],
                "totals": {},
                "generated_at": int(time.time()),
            }
        uri = "file:%s?mode=ro" % urllib.parse.quote(str(self.path))
        try:
            conn = sqlite3.connect(uri, uri=True, timeout=self.timeout)
        except sqlite3.Error as exc:
            raise self._wrap_open_error(exc)
        conn.row_factory = sqlite3.Row
        try:
            try:
                profile_row = conn.execute(
                    "SELECT language, group_id, display_name FROM profile "
                    "WHERE id = 1"
                ).fetchone()
            except sqlite3.OperationalError:
                profile_row = None
            profile = Profile(
                language=(profile_row["language"] if profile_row else "en") or "en",
                group=profile_row["group_id"] if profile_row else None,
                display_name=profile_row["display_name"] if profile_row else None,
            )
            rows = conn.execute(
                "SELECT app_id, kind, COALESCE(SUM(value), 0) AS total "
                "FROM awards GROUP BY app_id, kind ORDER BY app_id, kind"
            ).fetchall()
        except sqlite3.Error as exc:
            raise self._wrap_open_error(exc)
        finally:
            conn.close()

        apps: Dict[str, Dict[str, int]] = {}
        totals: Dict[str, int] = {}
        for row in rows:
            apps.setdefault(row["app_id"], {})[row["kind"]] = int(row["total"])
            totals[row["kind"]] = totals.get(row["kind"], 0) + int(row["total"])
        return {
            "database": str(self.path),
            "profile": profile.as_dict(),
            "apps": [
                {"app_id": app_id, "totals": kinds}
                for app_id, kinds in sorted(apps.items())
            ],
            "totals": totals,
            "generated_at": int(time.time()),
        }

    # -- housekeeping ------------------------------------------------------------

    def close(self) -> None:
        """Close the database. Closing twice is not an error."""
        if self._conn is not None:
            try:
                self._conn.close()
            finally:
                self._conn = None

    def __enter__(self) -> "ProgressStore":
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def __repr__(self) -> str:
        return "ProgressStore(path=%r)" % str(self.path)
