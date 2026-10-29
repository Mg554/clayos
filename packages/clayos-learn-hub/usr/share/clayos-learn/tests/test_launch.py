#!/usr/bin/python3
"""The unit tests of the CLAYOS Learn hub's app launcher.

THE DEFECT THESE TESTS ARE WRITTEN FOR (L3 review C3): the hub's rows were
two Gtk.Labels and nothing in any package ever launched an app.  A row has
to launch the desktop id the catalogue names, with the learner's language
carried to the CHILD PROCESS ONLY:

    Arabic   LC_ALL removed, LC_MESSAGES=ar_JO.UTF-8, LANGUAGE=ar
    English  LANGUAGE=en

The hub's own environment and the system default stay exactly as they were.

THE CONTRACT THE PRODUCT HAS TO MEET.  ``clayos_learn.launch`` exposes:

    LaunchError
        raised when an entry must not be launched (its desktop file is not
        installed, or its TryExec program is not on the machine).

    launch(entry, language, *, launcher=None, applications_dir=None)
        ``entry`` is a :class:`clayos_learn.catalog.CatalogueEntry` and
        ``language`` is ``"ar"`` or ``"en"``.  It builds the child's
        environment as a COPY of ``os.environ`` with the carrier above
        applied, then calls ``launcher(entry.desktop_id, child_environment)``
        exactly once.  ``launcher`` is a seam for these tests (the real one
        is Gio.DesktopAppInfo); it is not required when the hub runs.
        ``applications_dir`` is the directory the desktop file is looked
        for in (the real default is the catalogue's own
        ``/usr/share/applications``).  It does not touch ``os.environ``.

The module must import without PyGObject: the package's unit tests run at
build time, in the build container, which has no python3-gi.  The real Gio
launcher is therefore imported inside the launch path, not at module level.

THE ROW ITSELF.  The hub connects the app list's ``row-activated`` signal to
the launch function; the L3 gate activates a row through AT-SPI (do_action)
and reads the started app's own /proc/<pid>/environ, and the named mutation
``hub-row-activation-dropped`` removes that connection.
"""

import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from clayos_learn.catalog import CatalogueEntry
from clayos_learn.launch import LaunchError, launch


class RecordingLauncher:
    """A launcher seam that records what the product asked it to start."""

    def __init__(self):
        self.calls = []

    def __call__(self, desktop_id, environment):
        self.calls.append((desktop_id, dict(environment)))


def an_entry(desktop_id="org.example.App.desktop"):
    return CatalogueEntry(
        desktop_id=desktop_id,
        groups=("little",),
        subject="maths",
        title={"en": "Example", "ar": "مثال"},
        blurb={"en": "An example app", "ar": "تطبيق مثال"},
    )


class LaunchTest(unittest.TestCase):
    def setUp(self):
        self._temporary = tempfile.TemporaryDirectory(prefix="clayos-learn-launch.")
        self.addCleanup(self._temporary.cleanup)
        self.root = Path(self._temporary.name)
        self.applications = self.root / "applications"
        self.applications.mkdir()
        self.entry = an_entry()
        self.launcher = RecordingLauncher()

    def install_desktop(self, text=None):
        if text is None:
            text = (
                "[Desktop Entry]\n"
                "Type=Application\n"
                "Name=Example\n"
                "Exec=/bin/true\n"
            )
        (self.applications / self.entry.desktop_id).write_text(
            text, encoding="utf-8"
        )

    def run_launch(self, language):
        return launch(
            self.entry,
            language,
            launcher=self.launcher,
            applications_dir=self.applications,
        )

    # -- the desktop id and the carrier -----------------------------------------

    def test_arabic_launch_gets_the_desktop_id_and_the_arabic_carrier(self):
        self.install_desktop()
        with patch.dict(os.environ, {"LC_ALL": "C.UTF-8"}, clear=False):
            self.run_launch("ar")
        self.assertEqual(len(self.launcher.calls), 1)
        desktop_id, environment = self.launcher.calls[0]
        self.assertEqual(desktop_id, self.entry.desktop_id)
        self.assertEqual(environment.get("LANGUAGE"), "ar")
        self.assertEqual(environment.get("LC_MESSAGES"), "ar_JO.UTF-8")

    def test_english_launch_gets_the_desktop_id_and_the_english_carrier(self):
        self.install_desktop()
        self.run_launch("en")
        self.assertEqual(len(self.launcher.calls), 1)
        desktop_id, environment = self.launcher.calls[0]
        self.assertEqual(desktop_id, self.entry.desktop_id)
        self.assertEqual(environment.get("LANGUAGE"), "en")

    def test_lc_all_is_absent_from_the_child_environment(self):
        self.install_desktop()
        with patch.dict(os.environ, {"LC_ALL": "C.UTF-8"}, clear=False):
            self.run_launch("ar")
            self.run_launch("en")
        self.assertEqual(len(self.launcher.calls), 2)
        for desktop_id, environment in self.launcher.calls:
            self.assertNotIn(
                "LC_ALL",
                environment,
                "the child launched for %s inherited LC_ALL=%r; LC_ALL "
                "overrides LC_MESSAGES, so the Arabic carrier would be dead"
                % (desktop_id, environment.get("LC_ALL")),
            )

    def test_the_hubs_own_environment_is_not_changed(self):
        self.install_desktop()
        with patch.dict(os.environ, {"LC_ALL": "C.UTF-8"}, clear=False):
            before = dict(os.environ)
            self.run_launch("ar")
            self.assertEqual(
                dict(os.environ),
                before,
                "launch() changed the hub's own environment; the carrier is "
                "for the child process only",
            )
            self.assertEqual(os.environ.get("LC_ALL"), "C.UTF-8")

    # -- a hidden entry is never launchable -------------------------------------

    def test_a_hidden_entry_is_not_launchable(self):
        # The catalogue hides an entry whose desktop file is not installed.
        # The launcher must refuse it too, not only the list.
        with self.assertRaises(LaunchError):
            self.run_launch("ar")
        self.assertEqual(
            self.launcher.calls,
            [],
            "launch() called the launcher for an entry the catalogue hides",
        )

    def test_an_entry_whose_tryexec_program_is_missing_is_not_launchable(self):
        self.install_desktop(
            "[Desktop Entry]\n"
            "Type=Application\n"
            "Name=Example\n"
            "TryExec=/nonexistent/clayos-l4-missing-program\n"
            "Exec=/bin/true\n"
        )
        with self.assertRaises(LaunchError):
            self.run_launch("ar")
        self.assertEqual(
            self.launcher.calls,
            [],
            "launch() called the launcher for an entry whose TryExec program "
            "is not installed",
        )

    def test_a_visible_entry_is_launchable(self):
        # The other half of the rule: a hidden-entry test that passes because
        # launch() refuses EVERYTHING would prove nothing.
        self.install_desktop()
        self.run_launch("ar")
        self.assertEqual(len(self.launcher.calls), 1)


if __name__ == "__main__":
    unittest.main()
