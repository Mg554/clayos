#!/usr/bin/python3
"""The unit tests of the hub's LAYOUT DUMP.

The dump is what the L1 gate reads to check the hub's own measurements:
its direction, the allocation of every widget that matters, the text of
every group label, what the catalogue contained. It carries the LEARNER's
profile -- their language, their age group and their display name -- and
the progress store it describes is 0600 in a 0700 directory. So the dump
is 0600 as well, and this test says so.

The test does NOT need GTK: the writing is done by a small function that
takes the payload and the path, and the hub calls it. That is the shape
of the fix: the mode is set AT CREATION, and the function that creates
the file is the one that owns the mode.
"""

import json
import os
import stat
import tempfile
import unittest
from pathlib import Path

from clayos_learn.dump import write_dump_file


class LayoutDumpTest(unittest.TestCase):
    """Every test gets its own directory."""

    def setUp(self):
        self._temporary = tempfile.TemporaryDirectory(prefix="clayos-learn-dump.")
        self.addCleanup(self._temporary.cleanup)
        self.root = Path(self._temporary.name)
        self.target = self.root / "dump" / "clayos-learn-hub.en.json"
        self.target.parent.mkdir(parents=True, exist_ok=True)

    def test_the_dump_is_created_with_mode_0600(self):
        write_dump_file(self.target, {"direction": "ltr"})
        mode = os.stat(str(self.target)).st_mode
        self.assertEqual(
            stat.S_IMODE(mode), 0o600, "the dump is 0600, like the progress store"
        )

    def test_the_dump_is_not_readable_by_another_account(self):
        """Not by GROUP or by OTHER. The mode says so, not just the owner."""
        write_dump_file(self.target, {"direction": "ltr"})
        mode = stat.S_IMODE(os.stat(str(self.target)).st_mode)
        self.assertEqual(mode & (stat.S_IRGRP | stat.S_IWGRP), 0, "no group access")
        self.assertEqual(mode & (stat.S_IROTH | stat.S_IWOTH), 0, "no other access")

    def test_the_dump_is_written_whole(self):
        """Written and RENAMED, so a reader never reads half a dump."""
        write_dump_file(self.target, {"direction": "rtl", "generation": 3})
        data = json.loads(self.target.read_text(encoding="utf-8"))
        self.assertEqual(data["direction"], "rtl")
        self.assertEqual(data["generation"], 3)

    def test_no_temporary_file_is_left_behind(self):
        write_dump_file(self.target, {"direction": "ltr"})
        leftovers = [p.name for p in self.target.parent.iterdir() if p.name.endswith(".tmp")]
        self.assertEqual(leftovers, [], "the temporary file was renamed away")

    def test_a_second_dump_replaces_the_first_and_is_still_0600(self):
        write_dump_file(self.target, {"direction": "ltr"})
        write_dump_file(self.target, {"direction": "rtl"})
        data = json.loads(self.target.read_text(encoding="utf-8"))
        self.assertEqual(data["direction"], "rtl")
        mode = stat.S_IMODE(os.stat(str(self.target)).st_mode)
        self.assertEqual(mode, 0o600, "the second dump is 0600 as well")

    def test_the_dump_is_not_a_symlink_to_somebody_elses_file(self):
        """The temporary file is created with O_EXCL, so it cannot be one.

        /tmp is world-writable, so a name in it can be made a symlink by
        any account on the machine. O_CREAT|O_EXCL refuses to open an
        existing name, so the dump cannot be written THROUGH a link that
        somebody else planted.
        """
        planted = self.target.parent / (self.target.name + ".tmp")
        planted.symlink_to(self.root / "victim")
        (self.root / "victim").write_text("not the dump\n", encoding="utf-8")
        write_dump_file(self.target, {"direction": "ltr"})
        self.assertEqual(
            (self.root / "victim").read_text(encoding="utf-8"),
            "not the dump\n",
            "the dump was written through the planted symlink",
        )
        self.assertEqual(json.loads(self.target.read_text(encoding="utf-8"))["direction"], "ltr")


if __name__ == "__main__":
    unittest.main()
