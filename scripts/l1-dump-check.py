#!/usr/bin/python3
"""l1-dump-check.py — check the CLAYOS Learn hub against its OWN layout dump.

The hub writes what it measured (its direction, the allocation of every
widget that matters, the text of every group label, what the catalogue
contained) as JSON, and this script decides whether those measurements
are right.

It is a SEPARATE program from the hub on purpose. The hub is what is
under test; a check written by the same code that produced the thing
being checked is a second opinion of the same mistake. This script
reads the dump and compares it with what it can read for itself:

  * the Arabic strings are read from the INSTALLED translation
    catalogue (/usr/share/locale/ar/LC_MESSAGES/clayos-learn.mo), not
    typed in here, so "the window title is the Arabic string" means
    "the window title is what the .mo says" and not "the window title
    is what the checker expected";
  * the expected side is decided by the LAYOUT, from the allocations
    the hub reported, not by the language.

usage:
    l1-dump-check.py --dump FILE --phase english|arabic|reboot
                     [--test-app ID --test-group GROUP]
                     [--missing-app ID] [--malformed-file NAME]

Every check is printed in the same format the self-test uses, so the
host reads them all with one parser.
"""

import argparse
import gettext
import json
import os
import sys

#: The translation catalogue the hub was translated with. Read, never assumed.
LOCALE_DIR = "/usr/share/locale"
DOMAIN = "clayos-learn"

#: The strings the hub shows, as the source language writes them.
TITLE = "CLAYOS Learn"
GROUP_LABELS = {
    "little": "Little Ones",
    "explorers": "Explorers",
    "makers": "Makers",
    "grownups": "Grown-ups",
}
GROUP_ORDER = ("little", "explorers", "makers", "grownups")

#: What each phase expects. The direction and the side are what the
#: language MEANS; the layout decides whether the hub agrees.
PHASES = {
    "english": {
        "language": "en",
        "direction": "ltr",
        "side": "left",
        "layout": "in English",
        "catalogue": True,
        "restart": False,
    },
    "arabic": {
        "language": "ar",
        "direction": "rtl",
        "side": "right",
        "layout": "in Arabic",
        "catalogue": False,
        "restart": True,
    },
    "reboot": {
        "language": "ar",
        "direction": "rtl",
        "side": "right",
        "layout": "after the reboot",
        "catalogue": False,
        "restart": False,
    },
}

passed = 0
failed = 0


def check(name, ok, detail):
    """One check, printed in the report's own format."""
    global passed, failed
    if ok:
        passed += 1
        print("CHECK PASS %s :: %s" % (name, detail))
    else:
        failed += 1
        print("CHECK FAIL %s :: %s" % (name, detail))
    return ok


def translation_for(language):
    """The catalogue the hub was translated with, read from the disk."""
    if language == "en":
        return gettext.NullTranslations()
    try:
        return gettext.translation(
            DOMAIN, localedir=LOCALE_DIR, languages=[language]
        )
    except OSError as exc:
        print(
            "CHECK FAIL the Arabic translation catalogue is installed :: "
            "%s cannot be read (%s)" % (DOMAIN, exc)
        )
        return None


def position(layout, name):
    return (layout.get(name) or {})


def main(argv=None):
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--dump", required=True)
    parser.add_argument("--phase", required=True, choices=sorted(PHASES))
    parser.add_argument("--test-app", default="")
    parser.add_argument("--test-group", default="")
    parser.add_argument("--missing-app", default="")
    parser.add_argument("--malformed-file", default="")
    parser.add_argument("--nested-file", default="")
    parser.add_argument("--traversal-file", default="")
    arguments = parser.parse_args(argv)

    phase = PHASES[arguments.phase]
    layout_name = phase["layout"]

    if not os.path.exists(arguments.dump):
        for name in (
            "the hub's direction is %s %s" % (phase["direction"], layout_name),
            "the hub's group list is on the %s %s" % (phase["side"], layout_name),
            "the hub's window title is the %s string %s"
            % (phase["language"].upper(), layout_name),
            "the hub's group names are the %s strings %s"
            % (phase["language"].upper(), layout_name),
        ):
            check(name, False, "the hub wrote no layout dump at %s" % arguments.dump)
        print("DUMP-CHECKS %d passed, %d failed" % (passed, failed))
        return 1

    try:
        with open(arguments.dump, "r", encoding="utf-8") as handle:
            dump = json.load(handle)
    except (OSError, ValueError) as exc:
        print("CHECK FAIL the hub's layout dump is readable :: %s" % exc)
        print("DUMP-CHECKS %d passed, %d failed" % (passed, failed))
        return 1

    language = phase["language"]
    translation = translation_for(language)
    if translation is None:
        translation = gettext.NullTranslations()

    # 1. THE DIRECTION. What the hub says it set on its window.
    direction = dump.get("direction", "")
    check(
        "the hub's direction is %s %s" % (phase["direction"], layout_name),
        direction == phase["direction"],
        "the hub reports direction=%s, and the window is %s"
        % (direction, phase["direction"]),
    )

    # 2. THE GROUP LIST, WHERE IT ACTUALLY IS. The allocations the hub reported.
    #    The group list and the app list are SIBLINGS in the same box, so their x
    #    values are directly comparable, and the box's own x says where that box is
    #    in the window. The window's width says which half of the window the group
    #    list is in.
    layout = dump.get("layout") or {}
    group_list = position(layout, "group_list")
    app_list = position(layout, "app_list")
    window = position(layout, "window")
    width = float(window.get("width") or 0)
    # The positions are the hub's OWN coordinates: where each widget is inside the
    # window, which is what "the group list is on the right" means.
    group_x = float(group_list.get("x") or 0)
    group_w = float(group_list.get("width") or 0)
    app_x = float(app_list.get("x") or 0)
    if width <= 0:
        check(
            "the hub's group list is on the %s %s" % (phase["side"], layout_name),
            False,
            "the hub reported a window of %s pixels, so there is no layout to measure"
            % width,
        )
    else:
        centre = group_x + group_w / 2.0
        if phase["side"] == "right":
            ok = group_x > app_x and centre > width / 2.0
        else:
            ok = group_x < app_x and centre < width / 2.0
        detail = (
            "the group list is at x=%d of a %d pixel window (the app list at x=%d), "
            "and its middle is at %d"
            % (group_x, width, app_x, centre)
        )
        check(
            "the hub's group list is on the %s %s" % (phase["side"], layout_name),
            ok,
            detail,
        )

    # 3. THE WINDOW TITLE, against the catalogue the hub was translated with.
    #    In ARABIC the title must also be a DIFFERENT string from the English one: a
    #    catalogue that fell back to English would otherwise satisfy "the title is what
    #    the .mo says" without the hub ever having been translated.
    expected_title = translation.gettext(TITLE)
    actual_title = dump.get("window_title", "")
    if language == "ar":
        title_ok = actual_title == expected_title and expected_title != TITLE
    else:
        title_ok = actual_title == expected_title
    check(
        "the hub's window title is the %s string %s" % (language.upper(), layout_name),
        title_ok,
        "the window title is %r, and the %s catalogue says %r"
        % (actual_title, language, expected_title),
    )

    # 4. THE GROUP NAMES, against the same catalogue.
    labels = {}
    for group in dump.get("groups") or []:
        labels[group.get("id")] = group.get("label")
    wrong = []
    for group in GROUP_ORDER:
        wanted = translation.gettext(GROUP_LABELS[group])
        if labels.get(group) != wanted:
            wrong.append("%s is %r, not %r" % (group, labels.get(group), wanted))
        elif language == "ar" and wanted == GROUP_LABELS[group]:
            wrong.append("%s is still the English string %r" % (group, wanted))
    check(
        "the hub's group names are the %s strings %s"
        % (language.upper(), layout_name),
        not wrong,
        "all four group names are the %s strings" % language
        if not wrong
        else "; ".join(wrong),
    )

    # 5. THE RESTART. The hub starts a new process when the language changes, and the
    #    new process counts the generations. A generation of zero would mean the window
    #    was never restarted, and the language was changed some other way.
    if phase["restart"]:
        generation = dump.get("generation", 0)
        check(
            "the hub restarted itself in the new language",
            isinstance(generation, int) and generation >= 1,
            "this is generation %s of the hub, so it is the process the first one started"
            % generation,
        )

    # 6. THE CATALOGUE.
    catalogue = dump.get("catalogue") or {}
    entries = catalogue.get("entries") or []
    hidden = catalogue.get("hidden") or []
    errors = catalogue.get("errors") or []
    if phase["catalogue"]:
        shown = dump.get("shown_by_group") or {}
        test_app = arguments.test_app
        test_group = arguments.test_group
        groups_with_it = [
            group for group in GROUP_ORDER if test_app in (shown.get(group) or [])
        ]
        check(
            "the catalogue entry appears under its group only",
            groups_with_it == [test_group] if test_group else bool(groups_with_it),
            "%s appears under %s, and the entry declares %s"
            % (test_app, ", ".join(groups_with_it) or "no group", test_group),
        )
        missing = arguments.missing_app
        hidden_ids = [entry.get("desktop_id") for entry in hidden]
        entry_ids = [entry.get("desktop_id") for entry in entries]
        check(
            "an entry for an uninstalled app is hidden",
            missing in hidden_ids and missing not in entry_ids,
            "%s is hidden (%s) and is not in the list of apps"
            % (missing, ", ".join(hidden_ids) or "nothing"),
        )
        malformed = arguments.malformed_file
        error_files = [entry.get("file") for entry in errors]
        check(
            "a malformed catalogue file is reported and skipped",
            malformed in error_files,
            "the catalogue reports %s" % (", ".join(error_files) or "nothing"),
        )
        # A file that is VALID JSON but nested too deeply to be parsed.
        # json.loads raises RecursionError on it, which is not a ValueError,
        # so it used to escape the catalogue reader and stop the hub from
        # opening at all. The contract is that EVERY bad file is reported
        # and skipped, so this one is measured too.
        nested = arguments.nested_file
        check(
            "a deeply nested catalogue file is reported and skipped",
            nested in error_files,
            "the catalogue reports %s" % (", ".join(error_files) or "nothing"),
        )
        # An entry whose desktop_id is a PATH rather than a file name. The
        # id is joined to the applications directory and opened, so this
        # one names a file outside that directory. It must be reported and
        # skipped, like any other bad file.
        traversal = arguments.traversal_file
        check(
            "a catalogue entry with a path in its desktop id is skipped",
            traversal in error_files,
            "the catalogue reports %s" % (", ".join(error_files) or "nothing"),
        )
        check(
            "the hub still opens with a malformed catalogue file",
            bool(dump.get("app_id")) and bool(dump.get("window_title")),
            "the hub opened with the app id %r" % dump.get("app_id"),
        )

    print("DUMP-CHECKS %d passed, %d failed" % (passed, failed))
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
