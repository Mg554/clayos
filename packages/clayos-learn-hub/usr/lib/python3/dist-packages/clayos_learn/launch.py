"""The CLAYOS Learn hub's app launcher.

One catalogue entry names a desktop file; this module starts the app that
desktop file describes, in the learner's language, with the language
carried to the CHILD process only.

THE CONTRACT. ``LaunchError`` is raised when an entry must not be
launched (its desktop file is not installed, or its TryExec program is
not on this machine). ``launch`` builds the child's environment as a COPY
of ``os.environ`` with the carrier applied, then calls
``launcher(entry.desktop_id, child_environment)`` exactly once.
``launcher`` is a seam for the tests. ``applications_dir`` is the
directory the desktop file is looked for in (the real default is the
catalogue's own ``/usr/share/applications``). The module does not touch
``os.environ``.

THE REAL LAUNCHER. It hands the desktop file itself to Gio:
``Gio.DesktopAppInfo.new(desktop_id)`` (``LaunchError`` when Gio knows no
such entry), then a ``Gio.AppLaunchContext`` whose environment is the
child's — every name absent from the child is unset, every name whose
value differs is set — and finally ``app_info.launch([], context)``. No
subprocess is started and the Exec line is never split by hand: ``%c``
and the other field codes are Gio's to expand (the desktop-entry spec).

THE CARRIER. The child gets only its LANGUAGE and (for Arabic) its
LC_MESSAGES; the hub's own environment and the system default are
untouched. LC_ALL is dropped for both languages, because it overrides
LC_MESSAGES (note 14: on trixie, LANGUAGE=ar alone cannot carry Arabic
under a C locale, but a surviving LC_ALL= C.UTF-8 would kill LC_MESSAGES
too).

THE IMPORT RULE. The module imports without PyGObject: the package's
unit tests run at build time, in the build container, which has no
python3-gi. The real Gio launcher is therefore imported inside the
launch path, not at module level.
"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Callable, Dict, Optional

from .catalog import APPLICATIONS_DIR
from .catalog import CatalogueEntry
from .catalog import _desktop_is_installed
from .catalog import _desktop_tryexec
from .catalog import _tryexec_program_installed

__all__ = ["LaunchError", "launch"]


class LaunchError(Exception):
    """An entry that must not be launched.

    Raised when the entry's desktop file is not installed, or its TryExec
    program is not on this machine — the same conditions the catalogue
    hides an entry for. The launcher must refuse it, not only the list.
    """


def _arabic_environment(environment: Dict[str, str]) -> Dict[str, str]:
    """The Arabic carrier for a child process.

    LC_ALL is removed because it overrides LC_MESSAGES (the note-14
    carrier: LANGUAGE=ar alone is dead under a C locale on trixie, but a
    surviving LC_ALL=C.UTF-8 kills LC_MESSAGES too). LC_MESSAGES and
    LANGUAGE carry Arabic to the child only.
    """
    child = dict(environment)
    child.pop("LC_ALL", None)
    child["LC_MESSAGES"] = "ar_JO.UTF-8"
    child["LANGUAGE"] = "ar"
    return child


def _english_environment(environment: Dict[str, str]) -> Dict[str, str]:
    """The English carrier for a child process.

    LC_ALL is removed too: the hub's own LC_ALL, if any, would override
    the child's locale, and LC_ALL overrides LC_MESSAGES everywhere.
    LANGUAGE=en carries English to the child only.
    """
    child = dict(environment)
    child.pop("LC_ALL", None)
    child["LANGUAGE"] = "en"
    return child


#: The carrier for each supported language, keyed by language code.
#: The Arabic locale string is the one clayos-base's postinst generates
#: (note 14), and it is what the launch unit tests assert on.
_CARRIERS = {
    "ar": _arabic_environment,
    "en": _english_environment,
}


def _default_launcher(desktop_id: str, environment: Dict[str, str]) -> None:
    """The real launcher: Gio.DesktopAppInfo, with a child environment.

    Gio expands the Exec line (``%c`` and the other field codes are the
    desktop-entry spec's, not something to split by hand), and a
    ``Gio.AppLaunchContext`` carries the child's environment: each name
    the child does not have is unset, each name whose value differs is
    set. The Gio import is deferred to here so that the module imports
    without python3-gi (the build container has none) — see the module
    docstring.
    """
    from gi.repository import Gio

    app_info = Gio.DesktopAppInfo.new(desktop_id)
    if app_info is None:
        raise LaunchError(
            "the desktop entry %s is not found by Gio" % desktop_id
        )
    context = Gio.AppLaunchContext()
    for name in os.environ:
        if name not in environment:
            context.unsetenv(name)
    for name, value in environment.items():
        if os.environ.get(name) != value:
            context.setenv(name, value)
    if not app_info.launch([], context):
        raise LaunchError("Gio could not start %s" % desktop_id)


def launch(
    entry: CatalogueEntry,
    language: str,
    *,
    launcher: Optional[Callable[[str, Dict[str, str]], None]] = None,
    applications_dir: Optional[os.PathLike] = None,
) -> None:
    """Launch the app a catalogue entry names, in the learner's language.

    The child's environment is a copy of ``os.environ`` with the language
    carrier applied — the hub's own environment and the system default are
    untouched. An entry whose desktop file is not installed, or whose
    TryExec program is not on this machine, raises :class:`LaunchError`
    before the launcher is called.
    """
    if applications_dir is None:
        applications_dir = APPLICATIONS_DIR
    applications_dir = Path(applications_dir)

    if not _desktop_is_installed(entry.desktop_id, applications_dir):
        raise LaunchError(
            "the desktop file %s is not installed" % entry.desktop_id
        )
    tryexec = _desktop_tryexec(entry.desktop_id, applications_dir)
    if tryexec is not None and not _tryexec_program_installed(tryexec):
        raise LaunchError(
            "the TryExec program %s is not installed" % tryexec
        )

    carrier = _CARRIERS.get(language)
    if carrier is None:
        raise LaunchError("unknown language %r" % language)
    child_environment = carrier(dict(os.environ))

    if launcher is None:
        launcher = _default_launcher
    launcher(entry.desktop_id, child_environment)
