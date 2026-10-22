#!/usr/bin/python3
"""The unit tests of the CLAYOS Learn progress store.

They run in TWO places, and they are the same tests in both:

  * at package build time, by ``dh_auto_test``, so a broken store never
    reaches a user's machine; and
  * inside the guest, by the L1 gate, so what ships is what was tested.

What they are about is the promises the store makes: the schema
migrates forward without losing anything, two writers at the same moment
do not lose an update, and a database that cannot be used is REFUSED
with a clear message instead of being quietly reset.
"""

import os
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

from clayos_learn.progress import (
    AWARD_KINDS,
    GROUP_IDS,
    LANGUAGES,
    SCHEMA_V1,
    SCHEMA_VERSION,
    CorruptStoreError,
    InvalidValueError,
    ProgressError,
    ProgressStore,
    ReadOnlyStoreError,
    UnknownKindError,
)


class ProgressStoreTest(unittest.TestCase):
    """Every test gets its own directory and its own database."""

    def setUp(self):
        self._temporary = tempfile.TemporaryDirectory(prefix="clayos-learn-test.")
        self.addCleanup(self._temporary.cleanup)
        self.root = Path(self._temporary.name)
        self.path = self.root / "clayos-learn" / "progress.db"

    def store(self):
        store = ProgressStore(self.path)
        self.addCleanup(store.close)
        return store

    # -- the profile ------------------------------------------------------------

    def test_a_new_store_has_the_default_profile(self):
        profile = self.store().profile()
        self.assertEqual(profile.language, "en")
        self.assertIsNone(profile.group)
        self.assertIsNone(profile.display_name)

    def test_the_profile_is_saved_and_read_back(self):
        store = self.store()
        store.set_profile(language="ar", group="little", display_name="Sara")
        again = ProgressStore(self.path)
        self.addCleanup(again.close)
        profile = again.profile()
        self.assertEqual(profile.language, "ar")
        self.assertEqual(profile.group, "little")
        self.assertEqual(profile.display_name, "Sara")

    def test_setting_one_field_leaves_the_others_alone(self):
        store = self.store()
        store.set_profile(language="ar", group="makers")
        store.set_profile(group="grownups")
        profile = store.profile()
        self.assertEqual(profile.language, "ar")
        self.assertEqual(profile.group, "grownups")

    def test_an_unknown_language_is_refused(self):
        store = self.store()
        with self.assertRaises(InvalidValueError):
            store.set_profile(language="fr")
        self.assertEqual(store.profile().language, "en")

    def test_an_unknown_group_is_refused(self):
        store = self.store()
        with self.assertRaises(InvalidValueError):
            store.set_profile(group="teenagers")
        self.assertIsNone(store.profile().group)

    def test_the_four_groups_are_the_stable_ones(self):
        self.assertEqual(GROUP_IDS, ("little", "explorers", "makers", "grownups"))

    # -- awards -----------------------------------------------------------------

    def test_awards_accumulate_per_app_and_kind(self):
        store = self.store()
        store.award("one.desktop", "star", 3)
        store.award("one.desktop", "star", 2)
        store.award("one.desktop", "badge", 1)
        store.award("two.desktop", "star", 4)
        self.assertEqual(store.totals("one.desktop"), {"star": 5, "badge": 1})
        self.assertEqual(store.grand_totals(), {"star": 9, "badge": 1})
        self.assertEqual(
            store.totals(),
            {"one.desktop": {"star": 5, "badge": 1}, "two.desktop": {"star": 4}},
        )

    def test_an_unknown_award_kind_is_refused(self):
        store = self.store()
        with self.assertRaises(UnknownKindError):
            store.award("one.desktop", "trophy", 1)
        self.assertEqual(store.grand_totals(), {})

    def test_a_non_positive_award_value_is_refused(self):
        store = self.store()
        for value in (0, -1):
            with self.assertRaises(InvalidValueError):
                store.award("one.desktop", "star", value)
        self.assertEqual(store.grand_totals(), {})

    def test_an_award_without_an_app_is_refused(self):
        store = self.store()
        with self.assertRaises(InvalidValueError):
            store.award("", "star", 1)

    def test_the_kinds_are_star_badge_and_level(self):
        self.assertEqual(AWARD_KINDS, ("star", "badge", "level"))

    # -- the report -------------------------------------------------------------

    def test_the_report_is_read_only(self):
        store = self.store()
        store.award("one.desktop", "star", 2)
        before = self.path.read_bytes()
        report = store.report()
        self.assertEqual(report["totals"], {"star": 2})
        self.assertEqual(report["profile"]["language"], "en")
        self.assertEqual(self.path.read_bytes(), before)

    def test_the_report_of_an_empty_store_is_empty_and_not_an_error(self):
        report = ProgressStore(self.root / "nothing-here.db").report()
        self.assertEqual(report["totals"], {})
        self.assertEqual(report["apps"], [])

    # -- migrations -------------------------------------------------------------

    def test_a_version_1_database_is_migrated_and_keeps_its_contents(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        connection = sqlite3.connect(str(self.path))
        for statement in SCHEMA_V1:
            connection.execute(statement)
        connection.execute("INSERT INTO schema_version (version) VALUES (1)")
        connection.execute(
            "INSERT INTO profile (id, language, group_id) VALUES (1, 'ar', 'little')"
        )
        connection.execute(
            "INSERT INTO awards (app_id, kind, value, awarded_at) "
            "VALUES ('old.desktop', 'star', 5, 1000)"
        )
        connection.commit()
        connection.close()

        store = self.store()
        version = sqlite3.connect(str(self.path)).execute(
            "SELECT version FROM schema_version"
        ).fetchone()[0]
        self.assertEqual(version, SCHEMA_VERSION)
        profile = store.profile()
        self.assertEqual(profile.language, "ar")
        self.assertEqual(profile.group, "little")
        self.assertEqual(store.totals("old.desktop"), {"star": 5})
        # And the migrated store still works.
        store.award("old.desktop", "level", 1)
        self.assertEqual(store.totals("old.desktop"), {"star": 5, "level": 1})

    def test_a_database_from_the_future_is_refused_and_left_alone(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        connection = sqlite3.connect(str(self.path))
        for statement in SCHEMA_V1:
            connection.execute(statement)
        connection.execute(
            "INSERT INTO schema_version (version) VALUES (?)", (SCHEMA_VERSION + 5,)
        )
        connection.commit()
        connection.close()
        before = self.path.read_bytes()
        with self.assertRaises(ProgressError):
            ProgressStore(self.path)
        self.assertEqual(self.path.read_bytes(), before)

    # -- two writers ------------------------------------------------------------

    def test_two_writers_at_the_same_time_do_not_lose_an_update(self):
        self.store().close()
        program = (
            "import sys\n"
            "from clayos_learn.progress import ProgressStore\n"
            "store = ProgressStore(sys.argv[1])\n"
            "for _ in range(int(sys.argv[2])):\n"
            "    store.award('shared.desktop', 'star', 1)\n"
            "store.close()\n"
        )
        writers = [
            subprocess.Popen(
                [sys.executable, "-c", program, str(self.path), "25"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            for _ in range(2)
        ]
        for writer in writers:
            out, err = writer.communicate(timeout=120)
            self.assertEqual(
                writer.returncode,
                0,
                "a writer failed: %s" % err.decode("utf-8", "replace"),
            )
        store = self.store()
        self.assertEqual(store.grand_totals().get("star"), 50)

    def test_two_writers_setting_the_profile_do_not_lose_an_update(self):
        """Two processes setting DIFFERENT fields of the profile.

        The profile is ONE row with three columns, and ``set_profile``
        writes all three: the ones it was given, and the ones it was not
        given, read back from the row. So a process that reads the row
        outside the write transaction can write back a STALE copy of a
        column another process has just changed, and that change is lost.

        This is the same shape as the hub's language switch racing
        ``clayos-progress set-profile --group``: two processes, one
        writing ``language``, the other writing ``group``.

        THE INTERLEAVING IS ARRANGED, NOT HOPED FOR. The parent takes
        SQLite's write lock and writes ``group`` in a transaction it does
        NOT commit yet; the child is then told to go and set
        ``language``:

          * with the read INSIDE the transaction (the fix), the child's
            ``BEGIN IMMEDIATE`` waits for the parent's commit, and the
            child then reads ``group`` under the lock and writes BOTH
            fields. Nothing is lost.
          * with the read OUTSIDE the transaction (the defect), the
            child reads the row first -- and in WAL mode a reader sees
            the last COMMITTED state, so it sees the OLD group, because
            the parent's change is not committed yet. The child's write
            then waits for the lock and writes the stale group back.
            The parent's change is GONE.

        So the test fails for exactly the right reason and it fails
        EVERY time, not only when the scheduler is unlucky.
        """
        self.store().close()
        program = (
            "import os, sys, time\n"
            "from clayos_learn.progress import ProgressStore\n"
            "store = ProgressStore(sys.argv[1])\n"
            "open(sys.argv[2], 'w').write('ready')\n"
            "while not os.path.exists(sys.argv[3]):\n"
            "    time.sleep(0.01)\n"
            "store.set_profile(language='ar')\n"
            "store.close()\n"
        )
        ready = self.root / "child-ready"
        go = self.root / "child-go"
        child = subprocess.Popen(
            [sys.executable, "-c", program, str(self.path), str(ready), str(go)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self.addCleanup(child.kill)
        # Wait for the child to have the store OPEN, so that the parent's
        # own bookkeeping below cannot be what the child is waiting on.
        for _ in range(600):
            if ready.exists():
                break
            time.sleep(0.01)
        self.assertTrue(ready.exists(), "the child never opened the store")

        # The parent holds the write lock and writes the group, uncommitted.
        blocker = sqlite3.connect(str(self.path), timeout=30, isolation_level=None)
        self.addCleanup(blocker.close)
        blocker.execute("BEGIN IMMEDIATE")
        blocker.execute("UPDATE profile SET group_id = 'little' WHERE id = 1")
        # Now let the child in. It will read the row (and see the OLD
        # group, because the parent's write is not committed) and then
        # wait for the write lock.
        go.write_text("go")
        time.sleep(1.0)
        blocker.execute("COMMIT")

        out, err = child.communicate(timeout=120)
        self.assertEqual(
            child.returncode,
            0,
            "the child failed: %s" % err.decode("utf-8", "replace"),
        )
        profile = self.store().profile()
        self.assertEqual(
            profile.language,
            "ar",
            "the language the child set was lost",
        )
        self.assertEqual(
            profile.group,
            "little",
            "the group the parent set was lost",
        )

    def test_set_profile_returns_what_it_wrote(self):
        """The profile that comes back is the one that was stored.

        Not the one that was read before the write: with the read and
        the write in one transaction, the row that is read back IS the
        row that was written, and the returned profile says so.
        """
        store = self.store()
        returned = store.set_profile(language="ar", group="little")
        self.assertEqual(returned.language, "ar")
        self.assertEqual(returned.group, "little")
        self.assertIsNone(returned.display_name)
        again = store.set_profile(display_name="Sara")
        self.assertEqual(again.language, "ar")
        self.assertEqual(again.group, "little")
        self.assertEqual(again.display_name, "Sara")

    # -- a database that cannot be used -----------------------------------------

    def test_a_corrupt_database_gives_a_clear_error_and_is_not_reset(self):
        store = self.store()
        store.award("one.desktop", "star", 3)
        store.close()
        # A write-ahead log left behind by an open connection would MASK
        # the damage, which is exactly what a write-ahead log is for. It
        # is removed here so that what is measured is a damaged database
        # and not a healthy one with a scratch file next to it.
        for suffix in ("-wal", "-shm"):
            leftover = Path(str(self.path) + suffix)
            if leftover.exists():
                leftover.unlink()
        with open(self.path, "wb") as handle:
            handle.write(b"this is not a database, it is a sentence\n" * 8)
        before = self.path.read_bytes()
        with self.assertRaises(CorruptStoreError) as caught:
            ProgressStore(self.path)
        message = str(caught.exception)
        self.assertIn("not a readable database", message)
        self.assertIn(str(self.path), message)
        # NOT RESET: the file is exactly what it was.
        self.assertEqual(self.path.read_bytes(), before)

    def test_a_read_only_database_gives_a_clear_error_and_is_not_reset(self):
        if os.geteuid() == 0:
            self.skipTest("root can write a read-only file; this test needs a normal user")
        self.store().award("one.desktop", "star", 3)
        self.store().close()
        before = self.path.read_bytes()
        os.chmod(str(self.path), stat.S_IRUSR)
        os.chmod(str(self.path.parent), stat.S_IRUSR | stat.S_IXUSR)
        self.addCleanup(os.chmod, str(self.path.parent), stat.S_IRWXU)
        self.addCleanup(os.chmod, str(self.path), stat.S_IRUSR | stat.S_IWUSR)
        with self.assertRaises(ReadOnlyStoreError) as caught:
            ProgressStore(self.path)
        message = str(caught.exception)
        self.assertIn("read-only", message)
        self.assertIn(str(self.path), message)
        self.assertEqual(self.path.read_bytes(), before)

    # -- privacy ----------------------------------------------------------------

    def test_the_database_is_private_to_its_user(self):
        store = self.store()
        store.award("one.desktop", "star", 1)
        store.close()
        mode = os.stat(str(self.path)).st_mode
        self.assertEqual(stat.S_IMODE(mode), 0o600, "the database is 0600")
        directory_mode = os.stat(str(self.path.parent)).st_mode
        self.assertEqual(
            stat.S_IMODE(directory_mode), 0o700, "the directory is 0700"
        )

    def test_the_store_refuses_to_create_a_database_when_told_not_to(self):
        with self.assertRaises(ProgressError):
            ProgressStore(self.path, create=False)


if __name__ == "__main__":
    unittest.main()
