#!/usr/bin/python3
"""The unit tests of the CLAYOS Family screen time.

They run in TWO places, and they are the same tests in both:

  * at package build time, by ``dh_auto_test``, so a broken counter never
    reaches a user's machine; and
  * inside the guest, by the L2 gate, so what ships is what was tested.

The counting is about ARITHMETIC, and the arithmetic is what is tested
here: that the same seconds are not counted twice, that the time since
midnight is kept when the day turns over, and that a child with no limit
is not counted at all.

logind cannot be asked anything in a build container, so the sessions are
FAKE: the test says what logind would say, and the counting is measured
against that.
"""

import importlib.machinery
import importlib.util
import os
import sys
import types
import unittest
from pathlib import Path


def _load_screentime():
    """The counting program, loaded from where the package installs it."""
    # In the guest it is at /usr/libexec/clayos-family/screentime; at build
    # time it is in the source tree, and the tests are run from there.
    candidates = [
        Path("/usr/libexec/clayos-family/screentime"),
        Path(__file__).resolve().parent.parent.parent.parent.parent
        / "usr/libexec/clayos-family/screentime",
    ]
    for candidate in candidates:
        if candidate.exists():
            # The program has no .py suffix -- it is a program, not a
            # module -- so the loader is named rather than inferred.
            spec = importlib.util.spec_from_file_location(
                "clayos_screentime", str(candidate), loader=importlib.machinery.SourceFileLoader(
                    "clayos_screentime", str(candidate)
                )
            )
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
    raise unittest.SkipTest("the screen time program is not installed here")


class ScreenTimeCountingTest(unittest.TestCase):
    """The arithmetic, with a fake logind."""

    def setUp(self):
        self.module = _load_screentime()
        self.now = 1000000.0
        self.active_since = self.now - 500.0
        self.state = {"date": "2026-10-22", "seconds": 0, "counted_active": 0}
        self.written = []
        module = self.module
        # The clock is FAKE, and the counting program reads it through the
        # module's own `time` name, so the fake has to replace THAT and
        # not the module in sys.modules.
        self.fake_time = types.SimpleNamespace(
            time=lambda: self.now,
            strftime=lambda fmt, t=None: "2026-10-22",
            localtime=lambda t=None: (2026, 10, 22, 12, 0, 0, 0, 1, -1),
            mktime=lambda t: self.now,
        )
        module.time = self.fake_time
        module.sessions_of = lambda user: ["42"]
        # The session became active 500 seconds before the test started, and
        # it is STILL active, so the total grows with the clock. The START
        # is FIXED -- a session does not begin again every second -- so
        # the fake returns the same timestamp every time and the clock does
        # the counting.
        module.active_since_of = lambda session: self.active_since
        module.write_state = lambda user, s: (
            self.state.update(s),
            self.written.append(dict(s)),
        )
        # The state is READ from the same fake, so that a test can say
        # "the file says yesterday" and mean it.
        module.read_state = lambda user: dict(self.state)
        module.end_sessions = lambda user: False
        module.warn = lambda user, minutes: None
        module.seconds_since_midnight = lambda: 0
        self.kid = types.SimpleNamespace(screen_minutes=lambda: 2)

    def count(self):
        self.module.check_kid("kid1", self.kid)

    def test_the_first_count_adds_the_session_time(self):
        self.count()
        self.assertEqual(self.state["seconds"], 500)

    def test_the_same_seconds_are_not_counted_twice(self):
        self.count()
        first = self.state["seconds"]
        self.count()
        self.assertEqual(
            self.state["seconds"], first, "the same seconds were counted twice"
        )

    def test_the_next_count_adds_only_what_passed(self):
        self.count()
        first = self.state["seconds"]
        # Ten seconds pass. The session's START does not move -- a session
        # does not begin again -- so the total grows by exactly ten.
        self.now += 10.0
        self.count()
        self.assertEqual(self.state["seconds"], first + 10)

    def test_a_new_day_keeps_the_time_since_midnight(self):
        """The count resets, but NOT to zero: the day has already begun.

        A session that was open when the day turned over has been
        active for longer than today, and counting all of it would
        charge the child for yesterday.
        """
        self.module.seconds_since_midnight = lambda: 200
        self.state = {"date": "2026-10-21", "seconds": 99999, "counted_active": 0}
        self.count()
        self.assertEqual(self.state["date"], "2026-10-22")
        self.assertEqual(
            self.state["seconds"],
            300,
            "the count for the new day is not the time since midnight",
        )

    def test_a_child_with_no_limit_is_not_counted(self):
        self.kid = types.SimpleNamespace(screen_minutes=lambda: None)
        self.count()
        self.assertEqual(self.written, [], "a child with no limit was counted")

    def test_the_accounting_is_written_even_when_nothing_is_counted(self):
        """The file exists from the first run, so the day is never missing.

        A child with a limit and no accounting file is a child whose day
        would start from nothing.
        """
        self.state = {}
        self.module.read_state = lambda user: {"date": "", "seconds": 0}
        self.count()
        self.assertTrue(self.written, "nothing was written")
        self.assertEqual(self.written[0]["date"], "2026-10-22")


class ActiveSinceIsWhatLogindSays(unittest.TestCase):
    """The line the counter reads for a REAL session, made fake.

    GUARDS GATE RUNS 8 AND 9: logind publishes a session's ``Timestamp``
    (when it was opened), ``Seat`` and ``State`` -- and NO
    ``ActiveEnterTimestamp`` and NO ``ActiveState``: neither string is in
    systemd-logind 257 at all, and not in 252 either. So the counter
    counts an active, SEATED session from the opening, and nothing for
    a session logind calls online, or that has no seat.
    """

    def setUp(self):
        self.module = _load_screentime()
        self.module.time = types.SimpleNamespace(
            strptime=lambda stamp, fmt: (2026, 10, 22, 12, 0, 0, 2, 295, 0),
            mktime=lambda t: 1000000,
        )

    def say(self, text):
        self.module.subprocess = types.SimpleNamespace(
            run=lambda *args, **kwargs: types.SimpleNamespace(
                returncode=0, stdout=text.encode("utf-8")
            )
        )

    def test_an_active_seated_session_counts_from_its_opening(self):
        self.say("State=active\nSeat=seat0\nTimestamp=Thu 2026-10-22 12:00:00 UTC\n")
        self.assertEqual(self.module.active_since_of("3"), 1000000)

    def test_an_online_session_is_not_counted(self):
        self.say("State=online\nSeat=seat0\nTimestamp=Thu 2026-10-22 12:00:00 UTC\n")
        self.assertIsNone(self.module.active_since_of("3"))

    def test_a_session_without_a_seat_is_not_counted(self):
        # systemd's own manager registers a session of the user with no
        # seat, no VT and no screen, and logind calls it active always.
        # Counting it would use up a child's whole day on the manager's
        # behalf.
        self.say("State=active\nSeat=\nTimestamp=Thu 2026-10-22 12:00:00 UTC\n")
        self.assertIsNone(self.module.active_since_of("4"))

    def test_a_stamp_with_an_unknown_zone_is_still_read(self):
        # Python's %Z knows UTC and GMT and the local zone, and not every
        # zone a machine can be in: the stamp is read again with the zone
        # cut off rather than thrown away. (Measured in trixie's python
        # 3.13: "Thu 2026-10-22 10:38:59 UTC" parses in a UTC guest, and
        # "Fri 2026-10-16 20:46:48 EEST" does not -- and the PACKAGE BUILD
        # runs in a UTC container, so the build is where the zone matters.)
        real = _load_screentime()
        self.assertIsInstance(real._parse_stamp("Thu 2026-10-22 10:38:59 UTC"), int)
        self.assertIsInstance(real._parse_stamp("Fri 2026-10-16 20:46:48 EEST"), int)
        self.assertIsNone(real._parse_stamp("not a timestamp at all"))

    def test_a_zone_python_cannot_read_is_cut_off(self):
        real = _load_screentime()
        calls = []

        def strptime(stamp, fmt):
            calls.append((stamp, fmt))
            if fmt.endswith("%Z"):
                raise ValueError("this zone is not mine")
            if stamp.count(" ") > 2:
                # The zone is still attached, and strptime says so.
                raise ValueError("unconverted data remains")
            return (2026, 10, 22, 12, 0, 0, 2, 295, 0)

        real.time = types.SimpleNamespace(
            strptime=strptime, mktime=lambda t: 1000000
        )
        self.assertEqual(real._parse_stamp("Thu 2026-10-22 12:00:00 EEST"), 1000000)
        self.assertIn(
            ("Thu 2026-10-22 12:00:00", "%a %Y-%m-%d %H:%M:%S"), calls
        )


if __name__ == "__main__":
    unittest.main()
