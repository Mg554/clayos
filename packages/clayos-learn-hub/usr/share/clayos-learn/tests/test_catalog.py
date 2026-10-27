#!/usr/bin/python3
"""The unit tests of the CLAYOS Learn catalogue.

Three rules are tested here, and each of them is a rule about what the
LEARNER sees:

  * an entry whose desktop file is not installed is HIDDEN, not shown as
    a broken thing;
  * a malformed file is REPORTED and SKIPPED, and one bad file does not
    stop the hub from opening;
  * the four age groups are fixed, and an entry that names a group that
    does not exist is refused.
"""

import json
import sys
import tempfile
import unittest
from pathlib import Path

from clayos_learn.catalog import (
    GROUP_IDS,
    check_catalogue,
    load_catalogue,
    validate_entry,
)


def a_depth_json_cannot_parse() -> int:
    """How deep a JSON document has to be before json.loads gives up.

    The depth at which the C scanner runs out of stack is NOT the same on
    every Python: the scanner recurses in C, and how far it gets before
    Py_EnterRecursiveCall refuses depends on the version. Measured on the
    two versions this project builds and runs on:

        Python 3.11 (the build host)   2000 levels   -> RecursionError
        Python 3.13 (the guest)       2000 levels   -> parses fine
        Python 3.13 (the guest)       9999 levels   -> RecursionError

    So the depth is FOUND rather than written down: a fixed number would
    be a test that stops testing anything the day the interpreter's
    limit moves, and it would be a test that fails for the wrong reason
    on one of the two interpreters.

    THE MARGIN. The limit is counted from the CURRENT stack depth, so the
    depth that is refused depends on how deep the caller's stack already
    is -- and the file is read by load_catalogue, from a different place
    in the stack than this search runs from. A depth found by a search is
    therefore only accurate to within a few frames, and a file exactly
    at the found depth can parse in one caller and not in another.

    So the returned depth is the found one PLUS A MARGIN of a thousand
    levels, which is far more than any plausible difference between two
    call sites, and which no interpreter with a recursion limit of the
    size these have would refuse to refuse.
    """
    def parses(depth):
        document = "[" * depth + "]" * depth
        try:
            json.loads(document)
            return True
        except RecursionError:
            return False
        except ValueError:
            return False

    low, high = 2, 4
    while parses(high):
        low, high = high, high * 2
        if high > 1000000:
            raise AssertionError(
                "json.loads parsed a document nested %d levels deep, so it "
                "does not have a recursion limit any more" % high
            )
    while low + 1 < high:
        middle = (low + high) // 2
        if parses(middle):
            low = middle
        else:
            high = middle
    return high + 1000


def an_entry(desktop_id="org.example.App.desktop", groups=None, subject="maths"):
    return {
        "desktop_id": desktop_id,
        "groups": list(groups if groups is not None else ["little"]),
        "subject": subject,
        "title": {"en": "Example", "ar": "مثال"},
        "blurb": {"en": "An example app", "ar": "تطبيق مثال"},
    }


class CatalogueTest(unittest.TestCase):
    def setUp(self):
        self._temporary = tempfile.TemporaryDirectory(prefix="clayos-learn-cat.")
        self.addCleanup(self._temporary.cleanup)
        self.root = Path(self._temporary.name)
        self.catalog = self.root / "catalog.d"
        self.applications = self.root / "applications"
        self.catalog.mkdir()
        self.applications.mkdir()

    def write_entry(self, name, data):
        (self.catalog / name).write_text(
            json.dumps(data, ensure_ascii=False), encoding="utf-8"
        )

    def install_desktop(self, desktop_id, tryexec=None):
        # No TryExec argument: the plain desktop file, as before.
        text = "[Desktop Entry]\n"
        if tryexec is not None:
            text = "[Desktop Entry]\nTryExec=%s\n" % tryexec
        (self.applications / desktop_id).write_text(text, encoding="utf-8")

    # -- loading ----------------------------------------------------------------

    def test_an_installed_entry_is_loaded(self):
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(len(catalogue.entries), 1)
        self.assertEqual(catalogue.entries[0].desktop_id, "org.example.App.desktop")
        self.assertEqual(catalogue.errors, [])
        self.assertEqual(catalogue.hidden, [])

    def test_an_entry_whose_desktop_file_is_not_installed_is_hidden(self):
        self.write_entry("10-app.json", an_entry())
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(catalogue.entries, [])
        self.assertEqual(len(catalogue.hidden), 1)
        self.assertIn("not installed", catalogue.hidden[0][1])

    # -- the TryExec rule (note 19) -------------------------------------------------

    def test_an_entry_whose_tryexec_program_is_installed_is_listed(self):
        # A bare name that resolves on PATH: python3 is guaranteed for
        # any interpreter that is running these tests.
        self.install_desktop("org.example.App.desktop", tryexec="python3")
        self.write_entry("10-app.json", an_entry())
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(len(catalogue.entries), 1)
        self.assertEqual(catalogue.hidden, [])

    def test_an_entry_whose_tryexec_program_is_not_installed_is_hidden(self):
        # The hub's rule is the launcher's rule: an entry whose TryExec
        # program is neither a file at its absolute path nor a name on
        # PATH is hidden, with the reason, and not shown as something
        # to tap.
        self.install_desktop(
            "org.example.App.desktop", tryexec="/usr/bin/clayos-a-program-no-package-installs"
        )
        self.write_entry("10-app.json", an_entry())
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(catalogue.entries, [])
        self.assertEqual(len(catalogue.hidden), 1)
        self.assertEqual(
            catalogue.hidden[0][1],
            "its program /usr/bin/clayos-a-program-no-package-installs is not installed",
        )

    def test_an_entry_without_a_tryexec_key_is_listed(self):
        # No TryExec key: behaviour unchanged, the desktop file's
        # presence alone decides.
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(len(catalogue.entries), 1)
        self.assertEqual(catalogue.hidden, [])

    def test_a_malformed_file_is_reported_and_skipped(self):
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        (self.catalog / "20-broken.json").write_text("{ this is not json", encoding="utf-8")
        catalogue = load_catalogue(self.catalog, self.applications)
        # The good entry is still there.
        self.assertEqual(len(catalogue.entries), 1)
        # And the bad file is reported.
        self.assertEqual(len(catalogue.errors), 1)
        self.assertEqual(catalogue.errors[0][0], "20-broken.json")
        self.assertIn("not valid JSON", catalogue.errors[0][1])

    def test_a_deeply_nested_file_is_reported_and_skipped(self):
        """A deeply nested but VALID file is a malformed file.

        ``json.loads`` parses JSON recursively, so a file nested more
        deeply than the interpreter's stack allows raises
        ``RecursionError`` -- which is a ``RuntimeError`` and NOT a
        ``ValueError``. The catalogue's rule is that a file which cannot
        be read is REPORTED and SKIPPED, so this file has to end up in
        ``errors`` like any other bad file, and the good entry next to it
        has to survive.

        It used to escape: the exception was not a ``ValueError``, so it
        was not caught, and it left ``load_catalogue`` -- and with it
        the whole hub, which calls this with no guard around it.
        """
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        # VALID JSON: the brackets match. It is only DEEP.
        depth = a_depth_json_cannot_parse()
        (self.catalog / "20-nested.json").write_text(
            "[" * depth + "]" * depth, encoding="utf-8"
        )
        catalogue = load_catalogue(self.catalog, self.applications)
        # The good entry is still there: one bad file does not stop the
        # catalogue from being read.
        self.assertEqual(len(catalogue.entries), 1)
        # And the deep file is reported.
        self.assertEqual(len(catalogue.errors), 1)
        self.assertEqual(catalogue.errors[0][0], "20-nested.json")
        self.assertIn("nested too deeply", catalogue.errors[0][1])

    def test_a_deeply_nested_file_does_not_stop_the_catalogue_from_being_read(self):
        """The whole catalogue is read, and the deep file is one of the problems.

        The schema check reads every file and names every problem, so it
        must not stop at the first one either.
        """
        depth = a_depth_json_cannot_parse()
        (self.catalog / "20-nested.json").write_text(
            "[" * depth + "]" * depth, encoding="utf-8"
        )
        (self.catalog / "30-broken.json").write_text("{", encoding="utf-8")
        count, problems = check_catalogue(self.catalog, self.applications)
        self.assertEqual(count, 0)
        self.assertEqual(len(problems), 2)
        self.assertTrue(any("20-nested.json" in p for p in problems))
        self.assertTrue(any("30-broken.json" in p for p in problems))

    def test_an_entry_that_breaks_the_schema_is_reported_and_skipped(self):
        broken = an_entry()
        del broken["title"]["ar"]
        self.write_entry("20-broken.json", broken)
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(catalogue.entries, [])
        self.assertEqual(len(catalogue.errors), 1)
        self.assertIn("no title in ar", catalogue.errors[0][1])

    def test_an_empty_catalogue_directory_is_not_an_error(self):
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(catalogue.entries, [])
        self.assertEqual(catalogue.errors, [])

    def test_a_catalogue_directory_that_does_not_exist_is_not_an_error(self):
        catalogue = load_catalogue(self.root / "nowhere", self.applications)
        self.assertEqual(catalogue.entries, [])
        self.assertEqual(catalogue.errors, [])

    # -- groups -----------------------------------------------------------------

    def test_the_four_groups_are_the_stable_ones(self):
        self.assertEqual(GROUP_IDS, ("little", "explorers", "makers", "grownups"))

    def test_an_entry_appears_only_under_its_own_groups(self):
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry(groups=["little", "makers"]))
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(catalogue.ids_for_group("little"), ["org.example.App.desktop"])
        self.assertEqual(catalogue.ids_for_group("makers"), ["org.example.App.desktop"])
        self.assertEqual(catalogue.ids_for_group("explorers"), [])
        self.assertEqual(catalogue.ids_for_group("grownups"), [])

    def test_an_entry_that_names_an_unknown_group_is_refused(self):
        with self.assertRaises(ValueError) as caught:
            validate_entry(an_entry(groups=["teenagers"]))
        self.assertIn("unknown group", str(caught.exception))

    # -- the desktop id is a FILE NAME --------------------------------------------

    def test_a_desktop_id_that_is_a_path_is_refused(self):
        """An id with a directory part in it is not a file name.

        The id is joined to the applications directory and opened, so an
        id like ``../../etc/passwd.desktop`` names a file OUTSIDE that
        directory.
        """
        for bad in (
            "../../etc/passwd.desktop",
            "../evil.desktop",
            "subdir/app.desktop",
            "/etc/app.desktop",
            "dir\\app.desktop",
        ):
            with self.assertRaises(ValueError) as caught:
                validate_entry(an_entry(desktop_id=bad))
            self.assertIn("plain file name", str(caught.exception))

    def test_a_desktop_id_that_is_a_dot_is_refused(self):
        """``.`` and ``..`` are not file names, and a hidden one is not either."""
        for bad in (".", "..", ".hidden.desktop"):
            with self.assertRaises(ValueError) as caught:
                validate_entry(an_entry(desktop_id=bad))
            self.assertIn("plain file name", str(caught.exception))

    def test_a_desktop_id_with_a_nul_byte_is_refused(self):
        """A NUL byte truncates the name in the C library.

        ``x.desktop\\0.json`` is one file to the kernel and another to
        anything that reads the string, so it is refused.
        """
        with self.assertRaises(ValueError) as caught:
            validate_entry(an_entry(desktop_id="evil.desktop\x00.json"))
        self.assertIn("plain file name", str(caught.exception))

    def test_a_desktop_id_with_spaces_around_it_is_refused(self):
        """A name with whitespace around it is a name with a typo in it."""
        with self.assertRaises(ValueError) as caught:
            validate_entry(an_entry(desktop_id=" app.desktop "))
        self.assertIn("plain file name", str(caught.exception))

    def test_a_normal_desktop_id_is_accepted(self):
        """The rule does not break the names that are actually used."""
        for good in (
            "org.example.App.desktop",
            "gcompris.desktop",
            "org.kde.gCompris.desktop",
            "clayos-l1-test-app.desktop",
        ):
            entry = validate_entry(an_entry(desktop_id=good))
            self.assertEqual(entry.desktop_id, good)

    def test_an_entry_with_a_path_desktop_id_is_reported_and_skipped(self):
        """The catalogue SKIPS such an entry, and says so."""
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        self.write_entry(
            "20-traversal.json", an_entry(desktop_id="../../etc/passwd.desktop")
        )
        catalogue = load_catalogue(self.catalog, self.applications)
        self.assertEqual(len(catalogue.entries), 1)
        self.assertEqual(len(catalogue.errors), 1)
        self.assertEqual(catalogue.errors[0][0], "20-traversal.json")
        self.assertIn("plain file name", catalogue.errors[0][1])

    # -- the schema check -------------------------------------------------------

    def test_the_schema_check_reports_the_problems(self):
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        (self.catalog / "20-broken.json").write_text("{", encoding="utf-8")
        count, problems = check_catalogue(self.catalog, self.applications)
        self.assertEqual(count, 1)
        self.assertEqual(len(problems), 1)
        self.assertIn("20-broken.json", problems[0])

    def test_the_schema_check_is_quiet_when_everything_is_right(self):
        self.install_desktop("org.example.App.desktop")
        self.write_entry("10-app.json", an_entry())
        count, problems = check_catalogue(self.catalog, self.applications)
        self.assertEqual(count, 1)
        self.assertEqual(problems, [])

    # -- the text of an entry ----------------------------------------------------

    def test_an_entry_has_its_title_in_both_languages(self):
        entry = validate_entry(an_entry())
        self.assertEqual(entry.text("title", "en"), "Example")
        self.assertEqual(entry.text("title", "ar"), "مثال")


if __name__ == "__main__":
    unittest.main()
