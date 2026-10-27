"""The CLAYOS Learn catalogue.

THE CATALOGUE IS DATA, NOT CODE. One JSON file per learning app, under
``/usr/share/clayos-learn/catalog.d``:

    {
      "desktop_id": "org.kde.gCompris.desktop",
      "groups": ["little", "explorers"],
      "subject": "math-logic",
      "title": {"en": "GCompris", "ar": "جيكومريس"},
      "blurb": {"en": "Maths, logic and reading games",
                "ar": "ألعاب الرياضيات والمنطق والقراءة"}
    }

Three rules, and each of them exists because the alternative is worse:

  * **The hub never edits another package's desktop file.** An entry
    NAMES a desktop file; it does not own it, and it does not change it.
  * **An entry whose desktop file is not installed is HIDDEN.** A hub
    that lists an app it cannot start is a hub that shows broken things,
    and a child cannot tell the difference between "not for me" and
    "broken".
  * **So is an entry whose TryExec program is not installed.** The rule
    a desktop launcher applies (note 19): if the desktop file names a
    TryExec program and that program is neither a file at its absolute
    path nor a name on PATH, the entry is hidden with the reason, and
    the hub does not offer a tap that goes nowhere. No TryExec key, no
    change in behaviour.
  * **A malformed file is reported and skipped.** One bad file must not
    stop the hub from opening, or a single typo takes the whole learning
    track away from the machine.

L1 ships the format, this module, the schema check and the empty state.
L3 fills the catalogue in; the L1 gate installs its own test entry.
"""

from __future__ import annotations

import json
import os
import shutil
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

__all__ = [
    "CATALOG_DIR",
    "GROUP_IDS",
    "Catalogue",
    "CatalogueEntry",
    "check_catalogue",
    "load_catalogue",
    "validate_entry",
]

#: Where the catalogue lives. One JSON file per app.
CATALOG_DIR = Path("/usr/share/clayos-learn/catalog.d")

#: Where desktop files live. An entry is only shown when its desktop file
#: is installed here.
APPLICATIONS_DIR = Path("/usr/share/applications")

#: The four age groups, by their stable ids.
GROUP_IDS = ("little", "explorers", "makers", "grownups")

#: The languages a title and a blurb must be written in.
LANGUAGES = ("en", "ar")


@dataclass(frozen=True)
class CatalogueEntry:
    """One learning app, as the catalogue describes it."""

    desktop_id: str
    groups: Tuple[str, ...]
    subject: str
    title: Dict[str, str]
    blurb: Dict[str, str]
    source: str = ""

    def text(self, field_name: str, language: str) -> str:
        """The title or the blurb in one language.

        The learner's language wins; English is the fallback, because
        English is the source language of the whole project and an entry
        that has no Arabic title is still worth showing.
        """
        values = getattr(self, field_name)
        if language in values and values[language]:
            return values[language]
        if "en" in values and values["en"]:
            return values["en"]
        for value in values.values():
            if value:
                return value
        return ""

    def in_group(self, group: str) -> bool:
        """Whether this app belongs to an age group."""
        return group in self.groups


@dataclass
class Catalogue:
    """What the catalogue holds, and what went wrong while reading it.

    ``entries`` are the apps that can be shown. ``hidden`` are entries
    whose desktop file is not installed: they are recorded, with the
    reason, and they are NOT shown. ``errors`` are files that could not
    be read: they are recorded, with the reason, and they are skipped.
    """

    entries: List[CatalogueEntry] = field(default_factory=list)
    hidden: List[Tuple[CatalogueEntry, str]] = field(default_factory=list)
    errors: List[Tuple[str, str]] = field(default_factory=list)
    directory: str = str(CATALOG_DIR)

    def for_group(self, group: str) -> List[CatalogueEntry]:
        """The apps of one age group, in catalogue order."""
        return [entry for entry in self.entries if entry.in_group(group)]

    def ids_for_group(self, group: str) -> List[str]:
        """The desktop ids of one age group."""
        return [entry.desktop_id for entry in self.for_group(group)]

    def hidden_ids(self) -> List[str]:
        """The desktop ids that are hidden, and why."""
        return ["%s (%s)" % (entry.desktop_id, reason) for entry, reason in self.hidden]

    def error_files(self) -> List[str]:
        """The files that could not be read, and why."""
        return ["%s (%s)" % (name, message) for name, message in self.errors]


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def _is_plain_basename(name: str) -> bool:
    """Whether a name is a plain file name: one component, nothing else.

    A ``desktop_id`` is used as a FILE NAME. L3 will launch an app by it,
    so the id is joined to the applications directory and opened. A name
    that is not a plain basename is a way out of that directory:

      * ``/etc/passwd`` and ``a/b.desktop`` name a path, not a name in
        the directory;
      * ``..`` and ``../x.desktop`` walk UP out of the directory;
      * a NUL byte truncates the name in the C library, so
        ``x.desktop\\0.json`` is one file to the kernel and another to
        anything that reads the string;
      * a leading dot names a HIDDEN file, which is not what a catalogue
        entry is: the hub looks for the id in /usr/share/applications and
        the name it finds must be the name the entry named.

    So the id has to be a single path component and nothing else. The
    rule is about the NAME, and it is checked here, in the one place
    that knows what a catalogue entry is -- not in the launcher that
    happens to use it later.
    """
    if not name or name != name.strip():
        return False
    if "\x00" in name:
        return False
    if "/" in name or "\\" in name:
        return False
    if name in (".", ".."):
        return False
    if name.startswith("."):
        return False
    return True


def validate_entry(data: object, source: str = "") -> CatalogueEntry:
    """Check one catalogue file's contents against the schema.

    Raises :class:`ValueError` with a message that says what is wrong.
    The schema is small on purpose: an entry names a desktop file, the
    age groups it belongs to, a subject, and a title and a blurb in each
    of the two languages.
    """
    where = " in %s" % source if source else ""
    _require(isinstance(data, dict), "the entry%s is not a JSON object" % where)

    desktop_id = data.get("desktop_id")
    _require(
        isinstance(desktop_id, str) and desktop_id.strip() != "",
        "the entry%s has no desktop_id" % where,
    )
    # The id is a FILE NAME, so it has to be a plain basename: one
    # component, with no path, no way up out of the directory and no
    # NUL byte in it. L3 launches an app by this id, so a name that
    # pointed somewhere else would be a name that pointed somewhere
    # else. See _is_plain_basename.
    #
    # The SHAPE of the name is checked BEFORE the suffix, so that a name
    # like ".." or one with a NUL byte in it is refused for what it is,
    # and not for the accident that it also does not end in ".desktop".
    _require(
        _is_plain_basename(desktop_id),
        "the desktop_id %r%s is not a plain file name; it must be one "
        "component, with no directory part, no '..' and no leading dot"
        % (desktop_id, where),
    )
    _require(
        desktop_id.endswith(".desktop"),
        "the desktop_id %r%s is not a desktop file name" % (desktop_id, where),
    )

    groups = data.get("groups")
    _require(
        isinstance(groups, list) and len(groups) > 0,
        "the entry %s%s has no groups" % (desktop_id, where),
    )
    for group in groups:
        _require(
            isinstance(group, str) and group in GROUP_IDS,
            "the entry %s%s names the unknown group %r; the groups are %s"
            % (desktop_id, where, group, ", ".join(GROUP_IDS)),
        )

    subject = data.get("subject")
    _require(
        isinstance(subject, str) and subject.strip() != "",
        "the entry %s%s has no subject" % (desktop_id, where),
    )

    texts: Dict[str, Dict[str, str]] = {}
    for field_name in ("title", "blurb"):
        value = data.get(field_name)
        _require(
            isinstance(value, dict),
            "the entry %s%s has no %s" % (desktop_id, where, field_name),
        )
        texts[field_name] = {}
        for language in LANGUAGES:
            text = value.get(language)
            _require(
                isinstance(text, str) and text.strip() != "",
                "the entry %s%s has no %s in %s"
                % (desktop_id, where, field_name, language),
            )
            texts[field_name][language] = text

    return CatalogueEntry(
        desktop_id=desktop_id,
        groups=tuple(groups),
        subject=subject,
        title=texts["title"],
        blurb=texts["blurb"],
        source=source,
    )


def _desktop_is_installed(desktop_id: str, applications_dir: Path) -> bool:
    """Whether the desktop file an entry names is installed.

    Both the system directory and the user's own are searched, because a
    desktop file a user installed for themselves is just as installed as
    one from a package.
    """
    candidates = [
        applications_dir / desktop_id,
        Path.home() / ".local" / "share" / "applications" / desktop_id,
    ]
    return any(candidate.exists() for candidate in candidates)


def _desktop_tryexec(desktop_id: str, applications_dir: Path) -> Optional[str]:
    """The TryExec program the entry's desktop file names, or None.

    TryExec is a key of the ``[Desktop Entry]`` group (note 19: a TryExec
    in a ``[Desktop Action ...]`` group is an unknown key, and
    desktop-file-validate reports it as an error, so the launcher rule
    here only reads the first group). A key that is not there -- or an
    empty one, which is the same thing to a launcher -- gives None, and
    None means unchanged behaviour: the entry is judged by the desktop
    file's presence alone.
    """
    for path in [
        applications_dir / desktop_id,
        Path.home() / ".local" / "share" / "applications" / desktop_id,
    ]:
        try:
            with path.open("r", encoding="utf-8") as handle:
                for line in handle:
                    line = line.strip()
                    if not line or line.startswith("#"):
                        continue
                    if line.startswith("[") and line.endswith("]"):
                        # [Desktop Entry] is always the FIRST group; the
                        # moment a DIFFERENT group starts, the entry group
                        # is done with its keys, and TryExec was already
                        # seen if it was there.
                        if line != "[Desktop Entry]":
                            return None
                        continue
                    key = line[0:line.find("=")] if "=" in line else ""
                    if key != "TryExec":
                        continue
                    return line[len("TryExec="):].strip() or None
        except OSError:
            continue
    return None


def _tryexec_program_installed(program: str) -> bool:
    """Whether a TryExec program is really on this machine.

    THE LAUNCHER'S RULE, not a new one: desktop-file-validate's own
    --no-key-names doc, and every launcher (fuzzel, GNOME Shell, KDE)
    hide an entry whose TryExec program does not exist. An absolute
    path is looked for as a file; a bare name is looked up on PATH.
    """
    if os.path.isabs(program):
        return os.path.exists(program)
    return shutil.which(program) is not None


def load_catalogue(
    directory: os.PathLike = CATALOG_DIR,
    applications_dir: os.PathLike = APPLICATIONS_DIR,
) -> Catalogue:
    """Read the catalogue.

    Every ``*.json`` file in the directory is read. A file that cannot be
    parsed, or that does not match the schema, is recorded in
    ``errors`` and skipped. An entry whose desktop file is not installed
    is recorded in ``hidden`` and not shown.
    """
    directory = Path(directory)
    applications_dir = Path(applications_dir)
    catalogue = Catalogue(directory=str(directory))

    if not directory.is_dir():
        return catalogue

    for path in sorted(directory.glob("*.json")):
        name = path.name
        try:
            raw = path.read_text(encoding="utf-8")
        except OSError as exc:
            catalogue.errors.append((name, "cannot be read (%s)" % exc))
            continue
        except UnicodeDecodeError as exc:
            catalogue.errors.append((name, "is not UTF-8 (%s)" % exc))
            continue
        try:
            data = json.loads(raw)
        except ValueError as exc:
            catalogue.errors.append((name, "is not valid JSON (%s)" % exc))
            continue
        except RecursionError:
            # A deeply NESTED but perfectly VALID file. json.loads parses it
            # recursively, and Python's recursion limit is reached before the
            # file is done -- so the failure is a RecursionError, which is a
            # RuntimeError and NOT a ValueError.
            #
            # It used to escape this function entirely: load_catalogue is
            # called by the hub with no guard around it, so one such file
            # took the whole hub down, and the rule "a malformed file is
            # reported and skipped" was a rule about a typo and not about a
            # file.
            #
            # A RecursionError leaves the interpreter close to its limit, so
            # the message is built by hand rather than by formatting the
            # exception (which is where the recursion usually bites).
            catalogue.errors.append(
                (name, "is nested too deeply to be read")
            )
            continue
        try:
            entry = validate_entry(data, source=name)
        except ValueError as exc:
            catalogue.errors.append((name, str(exc)))
            continue
        if not _desktop_is_installed(entry.desktop_id, applications_dir):
            catalogue.hidden.append(
                (entry, "its desktop file %s is not installed" % entry.desktop_id)
            )
            continue
        # Note 19, the same rule a desktop launcher applies: an entry whose
        # TryExec program is not on the machine is hidden, not listed. A
        # hub that lists an app it cannot start is a hub that shows broken
        # things, and a --no-install-recommends install (thonny absent,
        # our displaced desktop file present) is exactly that case.
        tryexec = _desktop_tryexec(entry.desktop_id, applications_dir)
        if tryexec is not None and not _tryexec_program_installed(tryexec):
            catalogue.hidden.append(
                (entry, "its program %s is not installed" % tryexec)
            )
            continue
        catalogue.entries.append(entry)
    return catalogue


def check_catalogue(
    directory: os.PathLike = CATALOG_DIR,
    applications_dir: os.PathLike = APPLICATIONS_DIR,
) -> Tuple[int, List[str]]:
    """The schema check: ``(entries, problems)``.

    Every file is read and checked against the schema, whatever the
    outcome. A problem is a message that says which file and what is
    wrong with it.
    """
    catalogue = load_catalogue(directory, applications_dir)
    problems = ["%s: %s" % (name, message) for name, message in catalogue.errors]
    return len(catalogue.entries), problems
