"""The CLAYOS Learn hub.

A GTK 4 window that lists the learning apps by age group, in the
language the learner chose.

WHAT THIS IS, and what it deliberately is not:

  * It is a launcher and a catalogue, not a web page. There is no web
    server, no browser, no network access of any kind, and nothing is
    downloaded. The apps it lists are already installed on the machine.
  * The catalogue is DATA (:mod:`clayos_learn.catalog`), not code. The
    hub never edits another package's desktop file; it names them.
  * The language is the learner's choice. It is stored in the progress
    store and the hub RESTARTS itself in the new language, so that the
    whole window — its direction, its groups, its labels — changes at
    once instead of being a mix of two languages.
  * In Arabic the whole window is RIGHT TO LEFT. That is one decision
    made once, on the window, and not a per-widget hack: GTK lays the
    window out in that direction and everything inside it follows.

THE TEST HOOK. ``CLAYOS_LEARN_TEST_DUMP`` makes the hub write what it
measured — the window's direction, the allocation of every widget that
matters, the text of every group label, what the catalogue contained —
as JSON. It exists so that the L1 gate can check the LAYOUT instead of
assuming it. It writes a file and changes nothing else.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from typing import Dict, List, Optional, Tuple

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk  # noqa: E402

from . import catalog as catalogue_module  # noqa: E402
from . import i18n  # noqa: E402
from .dump import write_dump_file  # noqa: E402
from .launch import LaunchError, launch  # noqa: E402
from .progress import (  # noqa: E402
    GROUP_IDS,
    LANGUAGES,
    ProgressError,
    ProgressStore,
)

__all__ = ["LearnHub", "GROUP_LABELS", "main"]

#: The age groups, by their stable ids, and the English name of each.
#: The name is the message that gets translated; the id never changes.
GROUP_LABELS = {
    "little": "Little Ones",
    "explorers": "Explorers",
    "makers": "Makers",
    "grownups": "Grown-ups",
}

#: The order the groups are shown in.
GROUP_ORDER = tuple(gid for gid in GROUP_IDS)

#: The languages, in the order the chooser shows them. The index in this
#: tuple is the index of the chooser.
LANGUAGE_ORDER = ("en", "ar")

DIRECTION_NAMES = {
    Gtk.TextDirection.NONE: "none",
    Gtk.TextDirection.LTR: "ltr",
    Gtk.TextDirection.RTL: "rtl",
}

CSS = b"""
.clayos-learn-header {
    /* A COLOUR OF ITS OWN, so that the gate can find the header in the
       screenshot without knowing where the window is. The picture is the
       witness, and a witness that has to be found by guesswork is not one. */
    background-color: #243b53;
    /* AND THE TEXT ON IT IS READABLE. The header is dark, so the text on
       it has to be LIGHT. The theme's own foreground is a dark grey,
       which on this background measured a contrast ratio of 1.10:1 -- the
       ratio of two colours nobody can tell apart.

       The colour is set on the header AND on each piece of text in it.
       It has to be on the text: the theme sets a colour of its own on
       every label, and a label with a colour of its own does not take
       the one it would inherit. Setting it in one place and hoping is
       how the header ended up unreadable in the first place. */
    color: #f7f9fc;
    padding: 10px 14px;
}
.clayos-learn-title {
    color: #f7f9fc;
    font-size: 20pt;
    font-weight: bold;
}
.clayos-learn-arabic-title {
    font-family: "CLAYOS Arabic Display", "Noto Kufi Arabic", "Amiri", sans-serif;
    font-size: 22pt;
    font-weight: bold;
}
.clayos-learn-subtitle {
    color: #e8eef7;
    font-size: 11pt;
}
.clayos-learn-group {
    padding: 8px 14px;
}
.clayos-learn-app {
    padding: 8px 12px;
}
.clayos-learn-blurb {
    font-size: 11pt;
}
.clayos-learn-empty {
    padding: 18px 14px;
    font-style: italic;
}
.clayos-learn-footer {
    padding: 6px 14px;
    font-size: 10pt;
}
"""


def _direction_name(direction) -> str:
    return DIRECTION_NAMES.get(direction, "unknown")


class LearnHub(Gtk.Application):
    """The hub application.

    A Gtk.Application and NOT a plain Gio.Application: Gtk.ApplicationWindow's
    "application" property is a GtkApplication, and a Gio.Application cannot
    be put in it. Measured, in the first boot of the first gate run:
        TypeError: could not convert value for property `application' from
        LearnHub to GtkApplication
    and the window never opened.
    """

    def __init__(
        self,
        language: Optional[str] = None,
        group: Optional[str] = None,
    ) -> None:
        super().__init__(
            application_id="clayos-learn.desktop",
            flags=Gio.ApplicationFlags.NON_UNIQUE,
        )
        self._forced_language = language
        self._forced_group = group
        self._language = "en"
        self._trans = i18n.translation("en")
        self._store: Optional[ProgressStore] = None
        self._store_error = ""
        self._catalogue = catalogue_module.Catalogue()
        self._active_group = GROUP_ORDER[0]
        self._visible_entries: List[catalogue_module.CatalogueEntry] = []
        self._group_labels: List[Tuple[str, Gtk.Label]] = []
        self._window: Optional[Gtk.ApplicationWindow] = None
        self._group_list: Optional[Gtk.ListBox] = None
        self._body: Optional[Gtk.Box] = None
        self._app_list: Optional[Gtk.ListBox] = None
        self._title_label: Optional[Gtk.Label] = None
        self._language_dropdown: Optional[Gtk.DropDown] = None
        self._status_label: Optional[Gtk.Label] = None

    # -- the strings ------------------------------------------------------------

    def _(self, message: str) -> str:
        """A translated string."""
        return self._trans.gettext(message)

    # -- state ------------------------------------------------------------------

    def _open_store(self) -> None:
        """Open the progress store, if it can be opened.

        A store that cannot be opened is NOT a reason to refuse to open
        the hub: a child still gets their apps. The error is shown in the
        footer instead, and the store's file is left exactly as it was
        found — a corrupt database is never reset to make the program
        comfortable.
        """
        try:
            self._store = ProgressStore()
        except ProgressError as exc:
            self._store = None
            self._store_error = str(exc)

    def _choose_language(self) -> str:
        """Which language the hub starts in.

        The command line wins, then the environment (which is how the
        restart carries the choice), then the learner's stored profile,
        and English when nothing says otherwise.
        """
        for candidate in (
            self._forced_language,
            os.environ.get("CLAYOS_LEARN_LANGUAGE"),
        ):
            if candidate in LANGUAGES:
                return candidate
        if self._store is not None:
            try:
                stored = self._store.profile().language
            except ProgressError:
                stored = None
            if stored in LANGUAGES:
                return stored
        return "en"

    def _choose_group(self) -> str:
        """Which age group the hub opens on."""
        for candidate in (
            self._forced_group,
            self._store.profile().group if self._store is not None else None,
        ):
            if candidate in GROUP_IDS:
                return candidate
        return GROUP_ORDER[0]

    def _apply_direction(self, widget, direction) -> None:
        """Make this widget and everything inside it right to left.

        ONE decision, applied once, to the whole tree.

        IT HAS TO BE DONE THIS WAY, and the measurement is why. GTK 4.18 does NOT
        inherit the direction from the parent widget: measured, in a window whose own
        direction was RTL from the start,

            window=rtl box=ltr label=ltr | lbl.x=0 lbl2.x=10

        the box still laid its children out left to right. Setting the direction on the
        box as well flips the layout:

            window=rtl box=rtl label=ltr | lbl.x=390 lbl2.x=380

        and setting it on the labels as well makes the TEXT right to left too. So the
        direction is set on the window, and then on the tree below it, in one pass.

        This is not a per-widget hack: it is one call, from one place, and every widget
        in the window is given the same direction. A widget that was added later is
        given it too, by _apply_direction, which is called again when that happens.
        """
        widget.set_direction(direction)
        child = widget.get_first_child()
        while child is not None:
            self._apply_direction(child, direction)
            child = child.get_next_sibling()

    def _direction(self):
        """The direction the window is laid out in."""
        return (
            Gtk.TextDirection.RTL
            if self._language == "ar"
            else Gtk.TextDirection.LTR
        )

    # -- the window -------------------------------------------------------------

    def do_activate(self) -> None:  # noqa: N802 (a GObject virtual function)
        """Build the window and show it."""
        if self._window is not None:
            self._window.present()
            return

        self._open_store()
        self._language = self._choose_language()
        self._trans = i18n.translation(self._language)
        self._active_group = self._choose_group()
        self._catalogue = catalogue_module.load_catalogue()

        window = Gtk.ApplicationWindow(application=self, title=self._("CLAYOS Learn"))
        window.set_default_size(1100, 720)
        self._window = window

        provider = Gtk.CssProvider()
        provider.load_from_data(CSS)
        display = Gdk.Display.get_default()
        if display is not None:
            Gtk.StyleContext.add_provider_for_display(
                display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            )

        # ONE HEADER, AND IT IS OURS. GtkApplicationWindow draws a titlebar of its
        # own, and setting a titlebar does NOT replace it: measured in the guest, the
        # window had GTK's titlebar AND ours, and the title was drawn twice, in two
        # different sizes, at the top of the window.
        #
        # So the titlebar is REMOVED (set_titlebar(None), measured: the window then
        # has one child instead of two) and the hub's own header is the first thing
        # in the window.
        window.set_titlebar(None)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        root.append(self._build_header())
        root.append(self._build_body())
        root.append(self._build_footer())
        window.set_child(root)

        # ONE decision, applied to the whole window: in Arabic the window is right to
        # left, and everything inside it is laid out that way. See _apply_direction
        # for the measurement that says why it has to be applied to the tree and not
        # only to the window.
        self._apply_direction(window, self._direction())

        window.connect("map", self._on_window_mapped)
        window.connect("close-request", self._on_close_request)
        window.present()

    def _build_header(self) -> Gtk.Box:
        """The header: the title.

        The title is the FIRST child of a horizontal box, so it is on the
        LEFT in English and on the RIGHT in Arabic. That is the layout
        rule, applied once, rather than a position set per widget.

        The language chooser is NOT here. It is in the footer, because the
        footer is the one part of the window that may carry ink on
        either side, and the header is the part whose ink says which way
        the window is laid out: a chooser in the header would put text on
        both sides and the picture would say nothing.
        """
        header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        header.add_css_class("clayos-learn-header")

        title = Gtk.Label(label=self._("CLAYOS Learn"))
        title.set_xalign(0.0)
        title.add_css_class("clayos-learn-title")
        if self._language == "ar":
            title.add_css_class("clayos-learn-arabic-title")
        self._title_label = title
        header.append(title)

        subtitle = Gtk.Label(label=self._("Apps for every age"))
        subtitle.set_xalign(0.0)
        subtitle.add_css_class("clayos-learn-subtitle")
        header.append(subtitle)

        spacer = Gtk.Box()
        spacer.set_hexpand(True)
        header.append(spacer)

        return header

    def _build_body(self) -> Gtk.Box:
        """The body: the age groups on one side, the apps of that group on the other."""
        body = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        body.set_vexpand(True)
        self._body = body

        group_list = Gtk.ListBox()
        group_list.set_selection_mode(Gtk.SelectionMode.SINGLE)
        group_list.set_vexpand(True)
        for group in GROUP_ORDER:
            row = Gtk.ListBoxRow()
            label = Gtk.Label(label=self._(GROUP_LABELS[group]))
            label.set_xalign(0.0)
            label.add_css_class("clayos-learn-group")
            row.set_child(label)
            group_list.append(row)
            self._group_labels.append((group, label))
        group_list.connect("row-selected", self._on_group_selected)
        self._group_list = group_list
        body.append(group_list)

        app_list = Gtk.ListBox()
        app_list.set_vexpand(True)
        self._app_list = app_list
        app_list.connect("row-activated", self._on_row_activated)
        body.append(app_list)

        self._select_group(self._active_group)
        return body

    def _build_footer(self) -> Gtk.Box:
        """The footer: the empty state, and the language chooser."""
        footer = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        footer.add_css_class("clayos-learn-footer")
        status = Gtk.Label(label="")
        status.set_xalign(0.0)
        status.set_hexpand(True)
        self._status_label = status
        footer.append(status)

        language_label = Gtk.Label(label=self._("Language"))
        footer.append(language_label)

        dropdown = Gtk.DropDown.new_from_strings(
            [self._("English"), self._("Arabic")]
        )
        dropdown.set_selected(
            LANGUAGE_ORDER.index(self._language)
            if self._language in LANGUAGE_ORDER
            else 0
        )
        dropdown.connect("notify::selected", self._on_language_selected)
        self._language_dropdown = dropdown
        footer.append(dropdown)

        self._set_status(self._initial_status())
        return footer

    def _initial_status(self) -> str:
        if self._store_error:
            return self._(
                "The progress store could not be opened: {error}"
            ).format(error=self._store_error)
        return self._("More learning apps arrive in later updates.")

    def _set_status(self, text: str) -> None:
        if self._status_label is not None:
            self._status_label.set_text(text)

    # -- the group list ---------------------------------------------------------

    def _select_group(self, group: str) -> None:
        """Show one age group, and remember which one."""
        self._active_group = group
        if self._group_list is None:
            return
        index = GROUP_ORDER.index(group) if group in GROUP_ORDER else 0
        row = self._group_list.get_row_at_index(index)
        if row is not None and not row.is_selected():
            self._group_list.select_row(row)
        # The list is filled here as well as in the handler, because a row
        # that is ALREADY selected fires no signal, and an empty app list
        # is a bug that is easy to miss.
        self._fill_apps()

    def _on_group_selected(self, _list_box, row) -> None:
        if row is None:
            return
        index = row.get_index()
        if 0 <= index < len(GROUP_ORDER):
            self._active_group = GROUP_ORDER[index]
        self._fill_apps()
        self._write_dump()

    # -- the app list -----------------------------------------------------------

    def _fill_apps(self) -> None:
        """Fill the app list with the apps of the selected group."""
        if self._app_list is None:
            return
        child = self._app_list.get_first_child()
        while child is not None:
            following = child.get_next_sibling()
            self._app_list.remove(child)
            child = following

        entries = self._catalogue.for_group(self._active_group)
        self._visible_entries = entries
        if not entries:
            label = Gtk.Label(
                label=self._(
                    "No apps here yet. More learning apps arrive in later updates."
                )
            )
            label.set_xalign(0.0)
            label.add_css_class("clayos-learn-empty")
            self._app_list.append(label)
            return
        for entry in entries:
            row = Gtk.ListBoxRow()
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
            box.add_css_class("clayos-learn-app")
            title = Gtk.Label(label=entry.text("title", self._language))
            title.set_xalign(0.0)
            box.append(title)
            blurb = Gtk.Label(label=entry.text("blurb", self._language))
            blurb.set_xalign(0.0)
            blurb.set_wrap(True)
            blurb.add_css_class("clayos-learn-blurb")
            box.append(blurb)
            # GTK 4.18 gives an AT-SPI action to a button, not to a
            # Gtk.ListBoxRow: a child using assistive technology finds no
            # action on the row and can never open the app. So the box goes
            # inside a flat button (the row looks as it did), the button is
            # the row's child, and the button's activation calls the row's
            # own activate(), which emits the list's row activation: the one
            # launch path stays the one launch path. The row is bound as a
            # default argument, not read from the loop's last value.
            button = Gtk.Button()
            button.add_css_class("flat")
            button.set_child(box)
            button.connect("clicked", lambda _button, target=row: target.activate())
            row.set_child(button)
            self._app_list.append(row)

    def _on_row_activated(self, list_box, row) -> None:
        """A row was activated (click, Enter, Space, AT-SPI do_action): launch it."""
        if row is None:
            return
        index = row.get_index()
        if 0 <= index < len(self._visible_entries):
            entry = self._visible_entries[index]
            try:
                launch(entry, self._language)
            except Exception as exc:
                self._set_status(
                    self._("Cannot start {app}: {error}").format(
                        app=entry.text("title", self._language),
                        error=str(exc),
                    )
                )

    # -- the language -----------------------------------------------------------

    def _on_language_selected(self, dropdown, _pspec) -> None:
        """The learner picked a language: store it, and restart in it."""
        index = dropdown.get_selected()
        if index < 0 or index >= len(LANGUAGE_ORDER):
            return
        language = LANGUAGE_ORDER[index]
        if language == self._language:
            return
        self._switch_language(language)

    def _switch_language(self, language: str) -> None:
        """Store the new language, then restart the hub in it."""
        if self._store is not None:
            try:
                self._store.set_profile(language=language)
            except ProgressError as exc:
                self._set_status(
                    self._("The progress store could not be opened: {error}").format(
                        error=exc
                    )
                )
                return
        self._restart(language)

    def _restart(self, language: str) -> None:
        """Start the hub again, in the new language, and let this one go.

        A NEW PROCESS, not a re-exec: a re-exec would hand the new
        process the Wayland connection of the old one, and the new
        window would draw on a connection the compositor has already
        seen closed. The new process opens its own connection.
        """
        environment = dict(os.environ)
        environment["CLAYOS_LEARN_LANGUAGE"] = language
        try:
            environment["CLAYOS_LEARN_GENERATION"] = str(
                int(environment.get("CLAYOS_LEARN_GENERATION", "0") or 0) + 1
            )
        except ValueError:
            environment["CLAYOS_LEARN_GENERATION"] = "1"
        environment.pop("CLAYOS_LEARN_TEST_PICK_LANGUAGE", None)
        # The restart runs the MODULE, not the script that was on the command line: a
        # program that is started through a path of its own must be able to start
        # itself again, and its own path is not something it can rely on.
        argv = [sys.executable, "-m", "clayos_learn.hub"] + list(sys.argv[1:])
        try:
            subprocess.Popen(
                argv,
                env=environment,
                close_fds=True,
            )
        except OSError as exc:
            self._set_status(
                self._("The hub could not restart in the chosen language: {error}").format(
                    error=exc
                )
            )
            return
        if self._window is not None:
            self._window.destroy()
        self.quit()

    def _on_close_request(self, _window) -> bool:
        if self._store is not None:
            self._store.close()
        return False

    # -- the test dump ----------------------------------------------------------

    def _on_window_mapped(self, _window) -> None:
        """Write the dump once the window is on the screen and laid out.

        The dump is written AGAIN AND AGAIN until the window has a size, and
        the file is replaced atomically, so that whoever reads it reads a
        whole one.
        """
        GLib.timeout_add(200, self._write_dump)
        # The test hook: pick a language THE WAY THE CHOOSER DOES, so that
        # the real path runs - the same signal, the same handler, the same
        # store and the same restart. The hook only sets the widget's
        # value; it does not do the work the chooser does.
        #
        # The DELAY is there so that the English window can be measured
        # and photographed BEFORE the switch. CLAYOS_LEARN_TEST_PICK_DELAY
        # is how long the hub waits before it picks.
        target = os.environ.get("CLAYOS_LEARN_TEST_PICK_LANGUAGE")
        if target in LANGUAGE_ORDER:
            try:
                delay = float(os.environ.get("CLAYOS_LEARN_TEST_PICK_DELAY", "3"))
            except ValueError:
                delay = 3.0
            delay = max(0.0, min(delay, 600.0))
            GLib.timeout_add(int(delay * 1000), self._pick_language_for_test, target)

    def _pick_language_for_test(self, target: str) -> bool:
        if self._language_dropdown is None:
            return GLib.SOURCE_REMOVE
        index = LANGUAGE_ORDER.index(target)
        if self._language_dropdown.get_selected() != index:
            self._language_dropdown.set_selected(index)
        return GLib.SOURCE_REMOVE

    def _write_dump_again(self) -> bool:
        self._write_dump()
        return GLib.SOURCE_REMOVE

    def _write_dump(self) -> bool:
        """Write what the hub measured, as JSON, for the gate to read.

        The file is ``<CLAYOS_LEARN_TEST_DUMP>.<language>.json``: one
        file per language, so the English run and the Arabic run can
        both be on the machine at once.
        """
        base = os.environ.get("CLAYOS_LEARN_TEST_DUMP")
        if not base:
            return GLib.SOURCE_REMOVE
        # A WINDOW THAT HAS NOT BEEN LAID OUT YET has no size, and a dump of it
        # says nothing: the first run of the gate read a window of 0 pixels and
        # failed the layout checks for a reason that had nothing to do with the
        # layout. So the dump waits for a window that has a size.
        if self._window is None or self._window.get_width() <= 0:
            return GLib.SOURCE_CONTINUE
        target = "%s.%s.json" % (base, self._language)
        try:
            write_dump_file(target, self._dump_data())
        except OSError:
            pass
        return GLib.SOURCE_CONTINUE

    def _allocation(self, widget) -> Dict[str, int]:
        """A widget's size, in pixels."""
        return {
            "x": 0,
            "y": 0,
            "width": int(widget.get_width()),
            "height": int(widget.get_height()),
        }

    def _position_in_window(self, widget) -> Optional[Dict[str, int]]:
        """Where a widget is, in the window's own coordinates.

        gtk_widget_compute_bounds is the public way to ask this. (The older
        gtk_widget_get_allocation is deprecated, and gtk_widget_translate_coordinates
        answers FALSE for a widget whose parent has no allocation yet, which is
        exactly when the dump is written.)
        """
        if self._window is None:
            return None
        try:
            result = widget.compute_bounds(self._window)
        except (TypeError, ValueError):
            return None
        # gtk_widget_compute_bounds answers (ok, rect): the rectangle is in the
        # TARGET widget's coordinates, which is the window here.
        try:
            ok, rect = result
        except (TypeError, ValueError):
            return None
        if not ok or rect is None:
            return None
        try:
            return {
                "x": int(rect.origin.x),
                "y": int(rect.origin.y),
                "width": int(rect.size.width),
                "height": int(rect.size.height),
            }
        except AttributeError:
            return None

    def _dump_data(self) -> Dict[str, object]:
        """Everything the gate needs to check the hub, and nothing else."""
        window = self._window
        direction = Gtk.TextDirection.NONE
        if window is not None:
            direction = window.get_direction()
        layout: Dict[str, object] = {}
        if window is not None:
            layout["window"] = self._allocation(window)
        if self._group_list is not None:
            layout["group_list"] = self._position_in_window(self._group_list)
        if self._app_list is not None:
            layout["app_list"] = self._position_in_window(self._app_list)
        if self._title_label is not None:
            layout["title"] = self._position_in_window(self._title_label)
        try:
            generation = int(os.environ.get("CLAYOS_LEARN_GENERATION", "0") or 0)
        except ValueError:
            generation = 0
        profile: Dict[str, object] = {}
        if self._store is not None:
            try:
                profile = self._store.profile().as_dict()
            except ProgressError:
                profile = {}
        return {
            "app_id": self.get_application_id() or "",
            "language": self._language,
            "direction": _direction_name(direction),
            "generation": generation,
            "window_title": (window.get_title() if window is not None else "") or "",
            "groups": [
                {"id": group, "label": label.get_text()}
                for group, label in self._group_labels
            ],
            "active_group": self._active_group,
            "shown_by_group": {
                group: self._catalogue.ids_for_group(group) for group in GROUP_ORDER
            },
            "visible_apps": [entry.desktop_id for entry in self._visible_entries],
            "status": self._status_label.get_text()
            if self._status_label is not None
            else "",
            "profile": profile,
            "catalogue": {
                "entries": [
                    {
                        "desktop_id": entry.desktop_id,
                        "groups": list(entry.groups),
                        "subject": entry.subject,
                    }
                    for entry in self._catalogue.entries
                ],
                "hidden": [
                    {"desktop_id": entry.desktop_id, "reason": reason}
                    for entry, reason in self._catalogue.hidden
                ],
                "errors": [
                    {"file": name, "error": message}
                    for name, message in self._catalogue.errors
                ],
            },
            "layout": layout,
        }


def check_catalogue_command() -> int:
    """``clayos-learn --check-catalogue``: the schema check.

    Every catalogue file is read and checked, and every problem is
    named. The exit status is 0 when the catalogue is good and 1 when it
    is not, so it can be used in a script.
    """
    count, problems = catalogue_module.check_catalogue()
    if problems:
        for problem in problems:
            sys.stderr.write("clayos-learn: %s\n" % problem)
        sys.stderr.write(
            "clayos-learn: %d catalogue problem(s) in %s\n"
            % (len(problems), catalogue_module.CATALOG_DIR)
        )
        return 1
    print("%d catalogue entr(ies) in %s, all valid" % (count, catalogue_module.CATALOG_DIR))
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    """The ``clayos-learn`` command."""
    argv = list(sys.argv if argv is None else argv)
    language = None
    group = None
    check_only = False
    rest: List[str] = []
    index = 1
    while index < len(argv):
        argument = argv[index]
        if argument == "--language" and index + 1 < len(argv):
            language = argv[index + 1]
            index += 2
            continue
        if argument.startswith("--language="):
            language = argument.split("=", 1)[1]
            index += 1
            continue
        if argument == "--group" and index + 1 < len(argv):
            group = argv[index + 1]
            index += 2
            continue
        if argument.startswith("--group="):
            group = argument.split("=", 1)[1]
            index += 1
            continue
        if argument == "--check-catalogue":
            check_only = True
            index += 1
            continue
        rest.append(argument)
        index += 1
    if rest:
        sys.stderr.write("clayos-learn: unknown argument %r\n" % rest[0])
        sys.stderr.write(
            "usage: clayos-learn [--language en|ar] [--group little|explorers|"
            "makers|grownups] [--check-catalogue]\n"
        )
        return 2

    if check_only:
        return check_catalogue_command()

    # The program name is what sway shows as the window's app_id when the
    # application id is not enough, so it is set before anything is built.
    GLib.set_prgname("clayos-learn")
    GLib.set_application_name("CLAYOS Learn")

    application = LearnHub(language=language, group=group)
    return application.run([])


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
