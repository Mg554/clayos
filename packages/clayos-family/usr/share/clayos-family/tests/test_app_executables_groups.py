#!/usr/bin/python3
"""Which GROUP of a desktop file the helper reads its programs from.

A supervisor follow-up to mission A2's frozen tests (test_app_executables.py).
Reading TryExec as well as Exec closed the Thonny hole, but a first fix read
the keys from EVERY group of the file. A ``[Desktop Action ...]`` group has
its own Exec, and it can be anything -- ``sh -c ...`` -- so the deny ACL would
land on /bin/sh for that child and lock the whole session. Only the
``[Desktop Entry]`` group names the app (the desktop-entry spec).

The fixture is the frozen test's own: the same temp applications directory and
the same proxy for the helper's ``os``.
"""

import unittest

import test_app_executables as frozen


class DesktopEntryGroupTest(unittest.TestCase):
    """Only the [Desktop Entry] group names the programs to lock."""

    # The frozen test's fixture, borrowed by function. The module is imported
    # by name, not the class, so its tests are not collected a second time.
    setUp = frozen.AppExecutablesTest.setUp
    program = frozen.AppExecutablesTest.program
    desktop = frozen.AppExecutablesTest.desktop

    def test_an_action_groups_exec_is_not_returned(self):
        app = self.program("app")
        shell = self.program("a-shell")
        self.desktop(
            "org.example.Actions.desktop",
            [
                "Exec=%s" % app,
                "Actions=Run;",
                "",
                "[Desktop Action Run]",
                "Name=Run something",
                "Exec=%s -c true" % shell,
            ],
        )

        found = self.module.app_executables("org.example.Actions.desktop")

        self.assertEqual(
            found,
            [app],
            "the [Desktop Action Run] group's program was returned too: a "
            "blocked app would lock that program (here a shell) for the child",
        )

    def test_a_tryexec_in_an_action_group_is_not_returned(self):
        app = self.program("app")
        other = self.program("other")
        self.desktop(
            "org.example.ActionTry.desktop",
            ["Exec=%s" % app, "", "[Desktop Action Edit]", "TryExec=%s" % other],
        )

        found = self.module.app_executables("org.example.ActionTry.desktop")

        self.assertEqual(found, [app])


if __name__ == "__main__":
    unittest.main()
