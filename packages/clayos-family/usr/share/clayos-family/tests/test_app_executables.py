#!/usr/bin/python3
"""The unit tests of the Family helper's app_executables().

WHY THIS FILE EXISTS. The Family toggle takes the execute permission away
from an app's executable, and the helper finds that executable in the
app's desktop entry. It used to take only the FIRST word of the ``Exec``
key. That was right until L3 diverted Thonny's desktop entry: the entry
now says

    Exec=/usr/libexec/clayos-learn-apps/thonny-first-run %F
    TryExec=/usr/bin/thonny

so the deny ACL landed on the wrapper and ``/usr/bin/thonny`` itself
stayed executable for a blocked child. The desktop-entry specification
puts the real program in ``TryExec`` exactly for this: "the program to
execute to see if the entry is valid", and every launcher hides an entry
whose TryExec is missing. A parent who blocks Thonny means both: the
wrapper the entry launches AND the program the entry says it is.

WHAT THE FUNCTION MUST RETURN, and this is the whole contract:

  * the program the ``Exec`` key names (absolute -> it must exist; bare ->
    looked up in PATH), as before;
  * the program the ``TryExec`` key names, on the same two rules;
  * de-duplicated: a TryExec that names the same program as Exec is
    returned once, because setfacl/clear_acl are applied per path and a
    path listed twice would be locked and unlocked twice for no reason.

A desktop entry that is not there, has no Exec, or whose TryExec program
is missing still gives what it can: nothing to lock down is not an error.

THE TEST NEVER WRITES IN /usr/share/applications. The helper joins a
desktop id to that directory; this test gives the helper a TEMPORARY
applications directory by standing a proxy for the helper module's ``os``
in front of it -- the one join to /usr/share/applications answers with
the temp dir, every other call passes through to the real os -- and, when
the helper exposes its applications directory as a module constant, that
constant is pointed at the temp dir as well. The temp dir is removed
after each test.
"""

import importlib.machinery
import importlib.util
import os
import shutil
import stat
import tempfile
import unittest
from pathlib import Path


APPLICATIONS_DIR = "/usr/share/applications"


def _load_helper():
    """The root helper, loaded from where the package installs it."""
    candidates = [
        Path("/usr/libexec/clayos-family/helper"),
        Path(__file__).resolve().parent.parent.parent.parent.parent
        / "usr/libexec/clayos-family/helper",
    ]
    for candidate in candidates:
        if candidate.exists():
            spec = importlib.util.spec_from_file_location(
                "clayos_family_helper",
                str(candidate),
                loader=importlib.machinery.SourceFileLoader(
                    "clayos_family_helper", str(candidate)
                ),
            )
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
    raise unittest.SkipTest("the helper is not installed here")


class _PathProxy:
    """os.path, with the applications directory answered by a temp dir."""

    def __init__(self, real_path, directory):
        self._real = real_path
        self._directory = directory

    def join(self, *parts):
        if parts and parts[0] == APPLICATIONS_DIR:
            return self._real.join(self._directory, *parts[1:])
        return self._real.join(*parts)

    def __getattr__(self, name):
        return getattr(self._real, name)


class _OsProxy:
    """The helper's `os`, with only the applications-dir join redirected."""

    def __init__(self, real_os, directory):
        self._real = real_os
        self.path = _PathProxy(real_os.path, directory)

    def __getattr__(self, name):
        return getattr(self._real, name)


class AppExecutablesTest(unittest.TestCase):
    """What a blocked app's permission is taken away from."""

    def setUp(self):
        self.module = _load_helper()
        self.directory = tempfile.TemporaryDirectory(prefix="clayos-family-apps.")
        self.addCleanup(self.directory.cleanup)

        saved_os = self.module.os
        self.module.os = _OsProxy(saved_os, self.directory.name)
        self.addCleanup(setattr, self.module, "os", saved_os)

        if hasattr(self.module, "APPLICATIONS_DIR"):
            saved_dir = self.module.APPLICATIONS_DIR
            self.module.APPLICATIONS_DIR = self.directory.name
            self.addCleanup(
                setattr, self.module, "APPLICATIONS_DIR", saved_dir
            )

    # --- the fixture ------------------------------------------------------------------
    def program(self, name):
        """An executable in the temp dir: what Exec and TryExec can name."""
        path = os.path.join(self.directory.name, name)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("#!/bin/sh\nexit 0\n")
        os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return path

    def desktop(self, desktop_id, lines):
        """A desktop entry in the temp applications directory."""
        path = os.path.join(self.directory.name, desktop_id)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("[Desktop Entry]\nType=Application\n")
            for line in lines:
                handle.write(line + "\n")
        return path

    # --- the contract -----------------------------------------------------------------
    def test_exec_and_tryexec_are_both_returned(self):
        """The wrapper Exec launches and the TryExec program is the app.

        This is the Thonny case: the entry's Exec is a wrapper, the real
        program is named by TryExec, and a blocked app has to lose the
        permission on BOTH -- otherwise the child runs the real program
        directly.
        """
        wrapper = self.program("wrapper")
        real = self.program("real")
        self.desktop(
            "org.example.Kid.desktop",
            ["Exec=%s %%F" % wrapper, "TryExec=%s" % real],
        )

        found = self.module.app_executables("org.example.Kid.desktop")

        self.assertEqual(sorted(found), sorted([wrapper, real]))

    def test_tryexec_missing_returns_only_exec(self):
        """An entry with no TryExec is still lockable through its Exec."""
        wrapper = self.program("wrapper")
        self.desktop("org.example.Kid.desktop", ["Exec=%s %%F" % wrapper])

        self.assertEqual(
            self.module.app_executables("org.example.Kid.desktop"), [wrapper]
        )

    def test_tryexec_that_does_not_exist_adds_nothing(self):
        """An absolute TryExec is returned only when that program exists."""
        wrapper = self.program("wrapper")
        self.desktop(
            "org.example.Kid.desktop",
            [
                "Exec=%s %%F" % wrapper,
                "TryExec=%s" % os.path.join(self.directory.name, "not-installed"),
            ],
        )

        self.assertEqual(
            self.module.app_executables("org.example.Kid.desktop"), [wrapper]
        )

    def test_tryexec_bare_name_is_looked_up_in_path(self):
        """A bare TryExec is a PATH lookup, like a bare Exec."""
        wrapper = self.program("wrapper")
        self.desktop(
            "org.example.Kid.desktop",
            ["Exec=%s %%F" % wrapper, "TryExec=sh"],
        )
        expected = shutil.which("sh")
        if not expected:
            self.skipTest("this machine has no sh in PATH")

        found = self.module.app_executables("org.example.Kid.desktop")

        self.assertEqual(sorted(found), sorted([wrapper, expected]))

    def test_tryexec_bare_name_that_is_missing_adds_nothing(self):
        """A bare TryExec that PATH does not have is not returned."""
        wrapper = self.program("wrapper")
        self.desktop(
            "org.example.Kid.desktop",
            [
                "Exec=%s %%F" % wrapper,
                "TryExec=clayos-no-such-program-in-path",
            ],
        )

        self.assertEqual(
            self.module.app_executables("org.example.Kid.desktop"), [wrapper]
        )

    def test_tryexec_naming_the_exec_program_is_returned_once(self):
        """De-duplicated: one path is locked once, not twice."""
        wrapper = self.program("wrapper")
        self.desktop(
            "org.example.Kid.desktop",
            ["Exec=%s %%F" % wrapper, "TryExec=%s" % wrapper],
        )

        self.assertEqual(
            self.module.app_executables("org.example.Kid.desktop"), [wrapper]
        )

    def test_a_missing_desktop_entry_gives_nothing(self):
        """Nothing to lock down is not an error."""
        self.assertEqual(
            self.module.app_executables("org.example.Absent.desktop"), []
        )


if __name__ == "__main__":
    unittest.main()
