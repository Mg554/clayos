"""The CLAYOS Family app: the WINDOW.

A GTK 4 application, in Arabic and English, laid out right to left in
Arabic -- the same lesson the L1 hub learned, applied the same way:

  * the DIRECTION IS SET IN ONE PLACE, on the window, and then applied
    to the tree below it in one pass. GTK 4 does not inherit the
    direction from the parent widget: measured in L1, a window with
    RTL direction and a box with LTR direction puts the box's children
    out left to right. So the direction is applied to the tree.
  * the ARABIC TITLE uses the Arabic display face, and the Arabic
    strings come from the translation catalogue, never from a table
    typed in here.

THE READABLE-CONTRAST RULE. The L1 hub's header was unreadable for a
whole milestone: dark grey on dark navy, a contrast ratio of 1.10:1.
The colours here are chosen against the same WCAG maths, and the L2
gate measures them from the screenshot the same way:

    the title        #f7f9fc on #243b53   10.91:1
    the subtitle     #e8eef7 on #243b53    9.86:1
    the body text    #1b1f24 on #f7f9fc   15.70:1
    the warning      #7a1f1f on #fdf3f3    9.44:1
    the all-clear    #14532d on #f0fdf4    8.70:1

WHAT IT DOES. It lists the children, adds one, and changes their
settings. Every change goes through the backend, and the backend goes
through the root helper, so the window has no more power than the
command line has.
"""

from __future__ import annotations

import gettext
import json
import os
import subprocess
import sys
from typing import Dict, List, Optional

import gi

gi.require_version("Gtk", "4.0")
# Gdk's version matters too: the Gdk that goes with Gtk 4.0 is not the
# Gdk that goes with Gtk 3.0, and without this the warning says so and
# the wrong one may be loaded.
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk  # noqa: E402

from clayos_family import policy as policy_module  # noqa: E402
from clayos_family.backend import Backend, BackendError  # noqa: E402

__all__ = ["FamilyApp", "main"]

#: The gettext domain.
DOMAIN = "clayos-family"

#: Where the compiled catalogues live.
LOCALE_DIR = "/usr/share/locale"

#: The languages the app speaks.
LANGUAGES = ("en", "ar")

#: The names of the text directions, as the gate reads them.
DIRECTION_NAMES = {
    Gtk.TextDirection.NONE: "none",
    Gtk.TextDirection.LTR: "ltr",
    Gtk.TextDirection.RTL: "rtl",
}

#: The colours, with the reason they are what they are.
#:
#: EVERY ONE OF THEM IS MEASURED. The header is the L1 hub's dark
#: navy, so the text on it is light; the window is light, so the text
#: on it is dark. The ratio of each pair is written next to it, and the
#: L2 gate measures the same ratio from the picture.
CSS = b"""
.clayos-family-header {
    background-color: #243b53;
    color: #f7f9fc;
    padding: 12px 16px;
}
.clayos-family-title {
    color: #f7f9fc;
    font-size: 22pt;
    font-weight: bold;
}
.clayos-family-arabic-title {
    color: #f7f9fc;
    font-family: "CLAYOS Arabic Display", "Noto Kufi Arabic", "Amiri", sans-serif;
    font-size: 24pt;
    font-weight: bold;
}
.clayos-family-subtitle {
    color: #e8eef7;
    font-size: 12pt;
}
.clayos-family-window {
    background-color: #f7f9fc;
    color: #1b1f24;
}
.clayos-family-kid {
    padding: 10px 14px;
}
.clayos-family-kid-name {
    font-size: 15pt;
    font-weight: bold;
    color: #1b1f24;
}
.clayos-family-kid-detail {
    font-size: 11pt;
    color: #3f4756;
}
.clayos-family-setting {
    padding: 4px 10px;
}
.clayos-family-warning {
    color: #7a1f1f;
    font-weight: bold;
}
.clayos-family-ok {
    color: #14532d;
    font-weight: bold;
}
.clayos-family-note {
    font-size: 10pt;
    color: #3f4756;
    font-style: italic;
}
"""


def translation(language: str):
    """The translation for one language."""
    if language == "en":
        return gettext.NullTranslations()
    try:
        return gettext.translation(DOMAIN, localedir=LOCALE_DIR, languages=[language])
    except OSError:
        return gettext.NullTranslations()


def environment_language() -> str:
    """The language the environment asks for, if it names one we speak."""
    for name in ("LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"):
        value = os.environ.get(name)
        if not value:
            continue
        base = value.split(":")[0].split(".")[0].split("_")[0].lower()
        if base in LANGUAGES:
            return base
    return "en"


class FamilyApp(Gtk.Application):
    """The CLAYOS Family window.

    It is a ``Gtk.Application`` and NOT a plain ``Gio.Application``:
    ``Gtk.ApplicationWindow``'s "application" property is a
    ``GtkApplication``, and a ``Gio.Application`` cannot be put in it.
    (Measured in L1: the window was never created and twenty-eight
    checks failed for one reason.)
    """

    def __init__(self, language: Optional[str] = None) -> None:
        super().__init__(
            application_id="clayos-family.desktop",
            flags=Gio.ApplicationFlags.NON_UNIQUE,
        )
        self._forced_language = language
        self._language = language or environment_language()
        # The environment may ask for a language too, and it is what the
        # RESTART uses: the new process is told which language to open in.
        if not self._forced_language:
            self._forced_language = os.environ.get("CLAYOS_FAMILY_LANGUAGE") or None
            if self._forced_language in LANGUAGES:
                self._language = self._forced_language
        self._trans = translation(self._language)
        self._backend = Backend()
        self._window: Optional[Gtk.ApplicationWindow] = None
        self._kids_box: Optional[Gtk.ListBox] = None
        self._title_label: Optional[Gtk.Label] = None
        self._status_label: Optional[Gtk.Label] = None
        self._selected: Optional[str] = None
        self._settings_box: Optional[Gtk.Box] = None
        self._kids: List[str] = []

    def _(self, message: str) -> str:
        """A translated string."""
        return self._trans.gettext(message)

    # -- the window ---------------------------------------------------------------

    def do_activate(self) -> None:  # noqa: N802 (a GObject virtual function)
        """Build the window and show it -- or say, plainly, why not.

        THE DISPLAY IS NOT OURS TO CREATE. A window needs a compositor,
        and where there is none GTK refuses the window. Measured, the
        refusal came out THREE ways with no one of them saying the thing
        as a sentence: Gtk-CRITICAL warnings about an icon theme with no
        display, a RuntimeError from the window's own constructor, and a
        PRINT of that RuntimeError's traceback -- and a traceback printed
        from inside the activate callback is swallowed, so the app sat
        in its main loop with no window and left with the exit status of
        success. All three were measured on a machine with no session at
        all. So the app asks the question itself, in ONE place:

          * is there a display? -- the sentence, and exit 1;
          * does the window refuse anyway? -- the same sentence with the
            refusal in it, and exit 1.
        """
        if self._window is not None:
            self._window.present()
            return
        if Gdk.Display.get_default() is None:
            self._refuse("there is no graphical session to open the window in")
        try:
            self._build_window()
        except RuntimeError as exc:
            self._refuse("the window refused to open: %s" % exc)

    def _refuse(self, reason: str) -> "NoReturn":  # type: ignore[valid-type]
        """Say why the window is not opening, and leave, nonzero."""
        sys.stderr.write("clayos-family: %s\n" % reason)
        try:
            sys.stderr.flush()
        finally:
            # os._exit, not SystemExit: the exception would surface
            # inside the SAME callback machinery that swallowed the
            # RuntimeError, and the refusal would be a silent exit 0
            # again.
            os._exit(1)

    def _build_window(self) -> None:
        """Build the window, show it, and start its own measurement."""
        window = Gtk.ApplicationWindow(application=self, title=self._("CLAYOS Family"))
        window.set_default_size(900, 640)
        window.add_css_class("clayos-family-window")
        self._window = window

        provider = Gtk.CssProvider()
        provider.load_from_data(CSS)
        display = Gdk.Display.get_default()
        if display is not None:
            Gtk.StyleContext.add_provider_for_display(
                display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            )

        window.set_titlebar(None)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        root.append(self._build_header())
        root.append(self._build_body())
        root.append(self._build_footer())
        window.set_child(root)

        self._apply_direction(window, self._direction())
        window.connect("close-request", self._on_close_request)
        self._reload()
        window.present()
        # The dump is written on a timer, because the window has to have
        # been LAID OUT before its measurements mean anything: a dump of a
        # window with no size says nothing.
        GLib.timeout_add(200, self._write_dump)

    def _build_header(self) -> Gtk.Box:
        """The header: the title."""
        header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        header.add_css_class("clayos-family-header")

        title = Gtk.Label(label=self._("CLAYOS Family"))
        title.set_xalign(0.0)
        title.add_css_class("clayos-family-title")
        if self._language == "ar":
            title.add_css_class("clayos-family-arabic-title")
        self._title_label = title
        header.append(title)

        subtitle = Gtk.Label(label=self._("Your children's accounts and settings"))
        subtitle.set_xalign(0.0)
        subtitle.add_css_class("clayos-family-subtitle")
        header.append(subtitle)

        spacer = Gtk.Box()
        spacer.set_hexpand(True)
        header.append(spacer)
        return header

    def _build_body(self) -> Gtk.Box:
        """The body: the children on one side, their settings on the other."""
        body = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        body.set_vexpand(True)

        panel = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        panel.set_margin_top(12)
        panel.set_margin_bottom(12)
        panel.set_margin_start(12)
        panel.set_margin_end(12)

        heading = Gtk.Label(label=self._("Children"))
        heading.set_xalign(0.0)
        heading.add_css_class("clayos-family-kid-name")
        panel.append(heading)

        kids = Gtk.ListBox()
        kids.set_selection_mode(Gtk.SelectionMode.SINGLE)
        kids.connect("row-selected", self._on_kid_selected)
        self._kids_box = kids
        panel.append(kids)

        add = Gtk.Button(label=self._("Add a child"))
        add.connect("clicked", self._on_add_clicked)
        panel.append(add)
        body.append(panel)

        self._settings_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        self._settings_box.set_vexpand(True)
        self._settings_box.set_margin_top(12)
        self._settings_box.set_margin_bottom(12)
        self._settings_box.set_margin_start(12)
        self._settings_box.set_margin_end(12)
        body.append(self._settings_box)
        return body

    def _build_footer(self) -> Gtk.Box:
        """The footer: the language chooser and the status."""
        footer = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        footer.set_margin_top(6)
        footer.set_margin_bottom(8)
        footer.set_margin_start(12)
        footer.set_margin_end(12)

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
        dropdown.set_selected(LANGUAGE_ORDER_INDEX(self._language))
        dropdown.connect("notify::selected", self._on_language_selected)
        footer.append(dropdown)
        return footer

    # -- the direction -------------------------------------------------------------

    def _direction(self):
        """The direction the window is laid out in."""
        return (
            Gtk.TextDirection.RTL
            if self._language == "ar"
            else Gtk.TextDirection.LTR
        )

    # -- the layout dump ------------------------------------------------------------

    def _write_dump(self) -> bool:
        """Write what the app measured, as JSON, for the gate to read.

        The file is ``<CLAYOS_FAMILY_TEST_DUMP>.<language>.json``: one file
        per language, so the English run and the Arabic run can both be on
        the machine at once.

        The dump is PRIVATE, and it is created with that mode AT CREATION
        and not with a chmod afterwards: it carries the parent's view of
        the children -- their names, their groups and their settings -- and
        a file that exists for a moment at 0644 is readable by everybody
        for that moment.

        The same lesson as L1's dump: the file is written to a temporary
        name and RENAMED into place, so a reader never reads half a dump.
        """
        base = os.environ.get("CLAYOS_FAMILY_TEST_DUMP")
        if not base:
            return GLib.SOURCE_REMOVE
        if self._window is None or self._window.get_width() <= 0:
            # A WINDOW THAT HAS NOT BEEN LAID OUT YET has no size, and a
            # dump of it says nothing.
            return GLib.SOURCE_CONTINUE
        target = "%s.%s.json" % (base, self._language)
        temporary = target + ".tmp"
        try:
            payload = json.dumps(
                self._dump_data(), ensure_ascii=False, indent=1, sort_keys=True
            )
            try:
                os.unlink(temporary)
            except OSError:
                pass
            handle = os.open(
                temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600
            )
            with os.fdopen(handle, "w", encoding="utf-8") as stream:
                stream.write(payload)
                stream.write("\n")
            os.replace(temporary, target)
        except OSError:
            pass
        return GLib.SOURCE_CONTINUE

    def _position_in_window(self, widget) -> Optional[Dict[str, int]]:
        """Where a widget is, in the window's own coordinates."""
        if self._window is None:
            return None
        try:
            result = widget.compute_bounds(self._window)
        except (TypeError, ValueError):
            return None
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
        """Everything the gate needs to check the app, and nothing else."""
        window = self._window
        direction = Gtk.TextDirection.NONE
        if window is not None:
            direction = window.get_direction()
        layout: Dict[str, object] = {}
        if window is not None:
            layout["window"] = {
                "x": 0,
                "y": 0,
                "width": int(window.get_width()),
                "height": int(window.get_height()),
            }
        if self._kids_box is not None:
            layout["kids"] = self._position_in_window(self._kids_box)
        if self._settings_box is not None:
            layout["settings"] = self._position_in_window(self._settings_box)
        kids = []
        for user in self._kids:
            policy = self._backend.policies.get(user)
            if policy is None:
                continue
            kids.append(
                {
                    "user": user,
                    "group": policy.group,
                    "group_name": policy_module.group_by_id(policy.group).name(
                        self._language
                    ),
                    "internet": policy.internet,
                    "software": policy.software,
                    "terminal": policy.terminal,
                    "screen_time": policy.screen_time,
                    "ai": policy.ai,
                }
            )
        return {
            "direction": DIRECTION_NAMES.get(direction, "unknown"),
            "language": self._language,
            "window_title": self._window.get_title() if self._window else "",
            "layout": layout,
            "kids": kids,
            "generation": int(os.environ.get("CLAYOS_FAMILY_GENERATION", "0") or 0),
        }

    def _apply_direction(self, widget, direction) -> None:
        """Set the direction on this widget AND on everything under it.

        ONE decision, applied in one pass. GTK 4 does not inherit the
        direction from the parent widget, so setting it on the window
        alone leaves the tree laid out left to right.

        THE WALK USES get_next_sibling, NOT get_next_child. A widget's
        CHILDREN are its children and a widget's SIBLINGS are the
        widgets next to it, and the walk needs the siblings: a box with
        three labels has three children, and each of them has to be
        visited.
        """
        widget.set_direction(direction)
        child = widget.get_first_child()
        while child is not None:
            self._apply_direction(child, direction)
            child = child.get_next_sibling()

    # -- the children --------------------------------------------------------------

    def _reload(self) -> None:
        """Read the policies and show them."""
        if self._kids_box is None:
            return
        child = self._kids_box.get_first_child()
        while child is not None:
            following = child.get_next_sibling()
            self._kids_box.remove(child)
            child = following
        try:
            self._backend.refresh()
        except BackendError as exc:
            self._set_status(str(exc))
            return
        kids = self._backend.kids()
        self._kids = list(kids)
        if not kids:
            empty = Gtk.Label(label=self._("No children yet."))
            empty.set_xalign(0.0)
            empty.add_css_class("clayos-family-note")
            self._kids_box.append(empty)
            self._fill_settings(None)
            return
        for user in kids:
            policy = self._backend.get(user)
            row = Gtk.ListBoxRow()
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
            box.add_css_class("clayos-family-kid")
            name = Gtk.Label(label=user)
            name.set_xalign(0.0)
            name.add_css_class("clayos-family-kid-name")
            box.append(name)
            group = policy_module.group_by_id(policy.group)
            detail = Gtk.Label(
                label="%s \u00b7 %s"
                % (group.name(self._language), policy.language)
            )
            detail.set_xalign(0.0)
            detail.add_css_class("clayos-family-kid-detail")
            box.append(detail)
            row.set_child(box)
            self._kids_box.append(row)
        if self._selected in kids:
            for row in self._kids_box:
                # GTK 4 has no get_children: the child's NAME is the first
                # of its children.
                box = row.get_child()
                name_label = box.get_first_child() if box is not None else None
                if name_label is not None and name_label.get_text() == self._selected:
                    self._kids_box.select_row(row)
                    break
        else:
            self._kids_box.select_row(self._kids_box.get_row_at_index(0))
        self._fill_settings(self._selected)

    def _on_kid_selected(self, _list_box, row) -> None:
        """A child was picked."""
        if row is None:
            return
        child = row.get_child()
        if child is None:
            return
        # GTK 4 has no get_children: a box's children are walked with
        # get_first_child and get_next_sibling, and the child's NAME is
        # the first of them.
        name_label = child.get_first_child()
        if name_label is None:
            return
        self._selected = name_label.get_text()
        self._fill_settings(self._selected)

    def _fill_settings(self, user: Optional[str]) -> None:
        """Show one child's settings, with a control for each."""
        if self._settings_box is None:
            return
        child = self._settings_box.get_first_child()
        while child is not None:
            following = child.get_next_sibling()
            self._settings_box.remove(child)
            child = following
        if user is None:
            label = Gtk.Label(label=self._("Pick a child to see their settings."))
            label.set_xalign(0.0)
            label.add_css_class("clayos-family-note")
            self._settings_box.append(label)
            return
        try:
            policy = self._backend.get(user)
        except BackendError as exc:
            self._set_status(str(exc))
            return

        heading = Gtk.Label(label=user)
        heading.set_xalign(0.0)
        heading.add_css_class("clayos-family-kid-name")
        self._settings_box.append(heading)

        self._add_choice(
            "group",
            policy.group,
            [policy_module.group_by_id(g).name(self._language) for g in policy_module.AGE_GROUPS],
            policy_module.AGE_GROUPS,
        )
        self._add_choice(
            "language", policy.language, ["English", "Arabic"], policy_module.LANGUAGES
        )
        self._add_choice(
            "internet",
            policy.internet,
            [self._("on"), self._("filtered"), self._("off")],
            policy_module.INTERNET_MODES,
        )
        self._add_choice(
            "software",
            policy.software,
            [self._("no"), self._("yes")],
            policy_module.SOFTWARE_POLICIES,
        )
        self._add_choice(
            "terminal",
            policy.terminal,
            [self._("no"), self._("yes")],
            policy_module.TERMINAL_POLICIES,
        )
        self._add_choice(
            "ai",
            policy.ai,
            [self._("off"), self._("local only"), self._("remote allowed")],
            policy_module.AI_MODES,
        )
        self._add_screen_time(policy)

        note = Gtk.Label(
            label=self._(
                "The AI setting is stored now. The network rule that keeps "
                "\"local only\" local arrives in a later release."
            )
        )
        note.set_xalign(0.0)
        note.set_wrap(True)
        note.add_css_class("clayos-family-note")
        self._settings_box.append(note)

        report_button = Gtk.Button(label=self._("Show their progress"))
        report_button.connect("clicked", self._on_report_clicked)
        self._settings_box.append(report_button)

    def _add_choice(self, key, current, labels, values) -> None:
        """One setting, as a chooser."""
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        row.add_css_class("clayos-family-setting")
        name = Gtk.Label(label=self._setting_name(key))
        name.set_xalign(0.0)
        name.set_hexpand(True)
        # THE HONEST SENTENCE ABOUT FILTERED (note 4 item 1): a port rule
        # cannot do the impossible, and the parent must know what they
        # are choosing.
        if key == "internet":
            name.set_tooltip_text(
                self._(
                    "Filtered sends this child's DNS to the resolver you "
                    "chose (UDP AND TCP), and stops other DNS and "
                    "DNS-over-TLS on port 853. DNS-over-HTTPS on port 443 "
                    "cannot be told apart from the web by a port, so it "
                    "is not stopped."
                )
            )
        row.append(name)
        dropdown = Gtk.DropDown.new_from_strings(labels)
        if current in values:
            dropdown.set_selected(values.index(current))
        dropdown.connect(
            "notify::selected",
            lambda widget, pspec, k=key, v=values: self._on_choice(
                widget, pspec, k, v
            ),
        )
        row.append(dropdown)
        assert self._settings_box is not None
        self._settings_box.append(row)

    def _setting_name(self, key: str) -> str:
        """The name of a setting, in the app's language."""
        return {
            "group": self._("Age group"),
            "language": self._("Language"),
            "internet": self._("The internet"),
            "software": self._("Installing software"),
            "terminal": self._("The terminal"),
            "ai": self._("AI"),
        }.get(key, key)

    def _add_screen_time(self, policy) -> None:
        """The screen time, as a chooser of limits."""
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        row.add_css_class("clayos-family-setting")
        name = Gtk.Label(label=self._("Screen time"))
        name.set_xalign(0.0)
        name.set_hexpand(True)
        row.append(name)
        choices = ["30", "60", "120", "240", policy_module.SCREEN_TIME_UNLIMITED]
        labels = [
            self._("30 minutes"),
            self._("an hour"),
            self._("two hours"),
            self._("four hours"),
            self._("unlimited"),
        ]
        dropdown = Gtk.DropDown.new_from_strings(labels)
        if policy.screen_time in choices:
            dropdown.set_selected(choices.index(policy.screen_time))
        dropdown.connect(
            "notify::selected",
            lambda widget, pspec, c=choices: self._on_screen_time(widget, pspec, c),
        )
        row.append(dropdown)
        assert self._settings_box is not None
        self._settings_box.append(row)

    # -- the actions ---------------------------------------------------------------

    def _on_choice(self, widget, _pspec, key, values) -> None:
        """A setting was changed."""
        index = widget.get_selected()
        if index < 0 or index >= len(values):
            return
        self._set_value(key, values[index])

    def _on_screen_time(self, widget, _pspec, choices) -> None:
        """The screen time was changed."""
        index = widget.get_selected()
        if index < 0 or index >= len(choices):
            return
        self._set_value("screen_time", choices[index])

    def _set_value(self, key: str, value: str) -> None:
        """Change one setting, and say what happened."""
        if not self._selected:
            return
        try:
            self._backend.set(self._selected, key, value)
        except (BackendError, policy_module.PolicyError) as exc:
            self._set_status(str(exc))
            self._reload()
            return
        self._set_status(
            self._("The setting was changed, and the system now enforces it.")
        )

    def _on_add_clicked(self, _button) -> None:
        """Add a child."""
        dialog = Gtk.Dialog(
            title=self._("Add a child"),
            transient_for=self._window,
            modal=True,
        )
        dialog.add_button(self._("Cancel"), Gtk.ResponseType.CANCEL)
        dialog.add_button(self._("Add"), Gtk.ResponseType.OK)
        content = dialog.get_content_area()
        content.set_spacing(8)
        content.set_margin_top(8)
        content.set_margin_bottom(8)
        content.set_margin_start(8)
        content.set_margin_end(8)

        name_entry = Gtk.Entry()
        name_entry.set_placeholder_text(self._("the child's name"))
        content.append(name_entry)

        group_label = Gtk.Label(label=self._("Age group"))
        group_label.set_xalign(0.0)
        content.append(group_label)
        group_dropdown = Gtk.DropDown.new_from_strings(
            [policy_module.group_by_id(g).name(self._language) for g in policy_module.AGE_GROUPS]
        )
        content.append(group_dropdown)

        language_label = Gtk.Label(label=self._("Language"))
        language_label.set_xalign(0.0)
        content.append(language_label)
        language_dropdown = Gtk.DropDown.new_from_strings(
            [self._("English"), self._("Arabic")]
        )
        content.append(language_dropdown)

        password_entry = Gtk.Entry()
        password_entry.set_visibility(False)
        password_entry.set_placeholder_text(self._("the child's password"))
        content.append(password_entry)

        response = dialog.run()
        user = name_entry.get_text().strip()
        group = policy_module.AGE_GROUPS[group_dropdown.get_selected()]
        language = policy_module.LANGUAGES[language_dropdown.get_selected()]
        password = password_entry.get_text()
        dialog.destroy()
        if response != Gtk.ResponseType.OK:
            return
        if not user:
            self._set_status(self._("A child needs a name."))
            return
        try:
            self._backend.add(
                user, group=group, language=language, password=password
            )
        except (BackendError, policy_module.PolicyError) as exc:
            self._set_status(str(exc))
            return
        self._selected = user
        self._reload()
        self._set_status(self._("%s was added.") % user)

    def _on_report_clicked(self, _button) -> None:
        """Show the child's progress."""
        if not self._selected:
            return
        try:
            report = self._backend.report(self._selected)
        except (BackendError, policy_module.PolicyError) as exc:
            self._set_status(str(exc))
            return
        totals = report.get("totals") or {}
        if not totals:
            self._set_status(self._("No progress yet."))
            return
        parts = ", ".join(
            "%s %s" % (value, kind) for kind, value in sorted(totals.items())
        )
        self._set_status(self._("Progress: %s") % parts)

    # -- the language ---------------------------------------------------------------

    def _on_language_selected(self, dropdown, _pspec) -> None:
        """The language was changed."""
        index = dropdown.get_selected()
        if index < 0 or index >= len(LANGUAGES):
            return
        language = LANGUAGES[index]
        if language == self._language:
            return
        self._restart(language)

    def _restart(self, language: str) -> None:
        """Start the app again, in the new language.

        A NEW PROCESS, not a re-exec: a re-exec would hand the new
        process the Wayland connection of the old one, and the old
        window would be gone while the new one draws on a connection the
        compositor has already seen closed.
        """
        environment = dict(os.environ)
        environment["CLAYOS_FAMILY_LANGUAGE"] = language
        try:
            environment["CLAYOS_FAMILY_GENERATION"] = str(
                int(environment.get("CLAYOS_FAMILY_GENERATION", "0") or 0) + 1
            )
        except ValueError:
            environment["CLAYOS_FAMILY_GENERATION"] = "1"
        try:
            argv = [sys.executable, "-m", "clayos_family.app"] + list(sys.argv[1:])
            subprocess.Popen(argv, env=environment, close_fds=True)
        except OSError as exc:
            self._set_status(
                self._("The app could not restart in the chosen language: {error}").format(
                    error=exc
                )
            )
            return
        if self._window is not None:
            self._window.close()

    # -- the status -----------------------------------------------------------------

    def _set_status(self, text: str) -> None:
        """Say something at the bottom of the window."""
        if self._status_label is not None:
            self._status_label.set_text(text)

    def _on_close_request(self, _window, _event) -> bool:
        """The window is closing."""
        return False


def LANGUAGE_ORDER_INDEX(language: str) -> int:
    """The index of this language in the chooser."""
    return LANGUAGES.index(language)


def main(argv: Optional[List[str]] = None) -> int:
    """Run the app."""
    application = FamilyApp()
    return application.run(argv)


if __name__ == "__main__":
    sys.exit(main())
