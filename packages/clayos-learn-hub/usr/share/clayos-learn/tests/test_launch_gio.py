#!/usr/bin/python3
"""The REAL launcher: the desktop file is started by Gio, as the spec says.

A supervisor follow-up to mission A1's frozen tests (test_launch.py), which
test launch() through its seam and leave the real launcher open. The first
real launcher split the desktop file's Exec line itself and ran it with
subprocess.Popen, dropping every word that starts with "%". Two catalogue
apps show why that is wrong (measured in the staged L3 rootfs):

    Exec=kturtle -qwindowtitle %c                ->  kturtle -qwindowtitle
    Exec=kbruch -qwindowtitle %c -qwindowicon kbruch
                                                 ->  kbruch -qwindowtitle -qwindowicon kbruch

%c is the app's translated Name (the desktop-entry spec), so KBruch got the
window title "-qwindowicon". Path=, Terminal= and the other field codes are
the spec's too. The real launcher must hand the desktop file to
Gio.DesktopAppInfo.launch(), with a Gio.AppLaunchContext that carries the
child's environment: the language reaches the CHILD, the hub's own
environment is untouched.

The build container has no python3-gi, so a fake ``gi.repository.Gio`` is
put in sys.modules for these tests: it records what the product asked Gio to
do, the way the frozen tests' RecordingLauncher does for the seam.
"""

import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch

from clayos_learn import launch as launch_module
from clayos_learn.catalog import CatalogueEntry


class FakeContext:
    """Gio.AppLaunchContext: starts from the process environment."""

    def __init__(self):
        self.environment = dict(os.environ)

    def setenv(self, name, value):
        self.environment[name] = value

    def unsetenv(self, name):
        self.environment.pop(name, None)


class FakeAppInfo:
    launched = []

    def __init__(self, desktop_id):
        self.desktop_id = desktop_id

    @classmethod
    def new(cls, desktop_id):
        return cls(desktop_id)

    def launch(self, files, context):
        FakeAppInfo.launched.append((self.desktop_id, list(files), dict(context.environment)))
        return True


def fake_gi():
    gio = types.SimpleNamespace(DesktopAppInfo=FakeAppInfo, AppLaunchContext=FakeContext)
    repository = types.ModuleType("gi.repository")
    repository.Gio = gio
    gi = types.ModuleType("gi")
    gi.repository = repository
    gi.require_version = lambda *_args: None
    return {"gi": gi, "gi.repository": repository}


class RealLauncherTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="clayos-learn-gio.")
        self.addCleanup(temporary.cleanup)
        self.applications = Path(temporary.name)
        desktop = "[Desktop Entry]\nType=Application\nName=KBruch\nExec=kbruch -qwindowtitle %c -qwindowicon kbruch\n"
        (self.applications / "org.kde.kbruch.desktop").write_text(desktop, encoding="utf-8")
        self.entry = CatalogueEntry(
            desktop_id="org.kde.kbruch.desktop",
            groups=("explorers",),
            subject="maths",
            title={"en": "KBruch", "ar": "كبروخ"},
            blurb={"en": "Fractions", "ar": "الكسور"},
        )
        FakeAppInfo.launched = []
        modules = patch.dict(sys.modules, fake_gi())
        modules.start()
        self.addCleanup(modules.stop)

    def run_launch(self, language, hub_environment):
        # Every hub environment carries HOME, as a desktop session does: the catalogue
        # resolves ~/.local, and a build user without a passwd entry (C1) has no other home.
        def no_popen(*args, **_kwargs):
            raise AssertionError("the real launcher ran %r itself instead of handing the desktop file to Gio" % (args,))

        with patch.dict(os.environ, hub_environment, clear=True), patch("subprocess.Popen", no_popen):
            launch_module.launch(self.entry, language, applications_dir=self.applications)
            hub_after = dict(os.environ)
        return hub_after

    def test_gio_launches_the_desktop_id_with_no_files(self):
        self.run_launch("en", {"PATH": "/usr/bin", "LANG": "C.UTF-8", "HOME": "/home/kid"})
        self.assertEqual(len(FakeAppInfo.launched), 1, "Gio.DesktopAppInfo.launch() was not called exactly once")
        desktop_id, files, _environment = FakeAppInfo.launched[0]
        self.assertEqual(desktop_id, "org.kde.kbruch.desktop")
        self.assertEqual(files, [])

    def test_the_arabic_carrier_reaches_gio_and_the_hub_is_untouched(self):
        hub = {"PATH": "/usr/bin", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "HOME": "/home/kid"}
        hub_after = self.run_launch("ar", hub)
        _id, _files, child = FakeAppInfo.launched[0]
        self.assertNotIn("LC_ALL", child, "LC_ALL reaches the child and overrides LC_MESSAGES")
        self.assertEqual(child.get("LC_MESSAGES"), "ar_JO.UTF-8")
        self.assertEqual(child.get("LANGUAGE"), "ar")
        self.assertEqual(child.get("HOME"), "/home/kid", "the rest of the hub's environment must reach the child")
        self.assertEqual(hub_after, hub, "the hub's own environment changed")

    def test_the_english_carrier_reaches_gio(self):
        self.run_launch("en", {"PATH": "/usr/bin", "LC_ALL": "C.UTF-8", "LANGUAGE": "ar", "HOME": "/home/kid"})
        _id, _files, child = FakeAppInfo.launched[0]
        self.assertNotIn("LC_ALL", child)
        self.assertEqual(child.get("LANGUAGE"), "en")


if __name__ == "__main__":
    unittest.main()
