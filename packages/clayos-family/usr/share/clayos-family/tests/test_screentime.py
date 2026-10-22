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
import time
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
        # The session opened 500 seconds ago, and it opened ONCE: the
        # start does not move, and the clock does the counting.
        self.started = self.now - 500.0
        self.state = {"date": "2026-10-22", "seconds": 0, "counted_active": 0}
        self.written = []
        module = self.module
        # The clock is FAKE, and the counting program reads it through the
        # module's own `time` name, so the fake has to replace THAT and
        # not the module in sys.modules.
        self.fake_time = types.SimpleNamespace(
            time=lambda: self.now,
            monotonic=lambda: self.now,
            strftime=lambda fmt, t=None: "2026-10-22",
            localtime=lambda t=None: (2026, 10, 22, 12, 0, 0, 0, 1, -1),
            mktime=lambda t: self.now,
        )
        module.time = self.fake_time
        module.sessions_of = lambda user: ["42"]
        # The session opened 500 seconds before the test started, and it is
        # STILL active, so the total grows with the clock. The START is
        # FIXED -- a session does not begin again every second -- so the
        # fake returns the same numbers every time and the clock does the
        # counting. The two clocks are logind's: the monotonic one and the
        # wall one, both as seconds.
        module.session_clocks = lambda session: {
            "monotonic": self.started,
            "wall": self.started,
        }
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
        charge the child for yesterday. So the new day's count is the
        part of the session that is ON today: the session opened 500
        seconds ago and the day began 200 seconds ago, so 200 seconds of
        the session are today's and 300 of them were yesterday's -- and
        the child is charged for the 200.

        (The old arithmetic -- the whole session minus the time since
        midnight -- said 300, and charged the child for an hour of
        yesterday. The session's own opening is what says which part of
        it is today's.)
        """
        self.module.seconds_since_midnight = lambda: 200
        self.state = {"date": "2026-10-21", "seconds": 99999, "counted_active": 0}
        self.count()
        self.assertEqual(self.state["date"], "2026-10-22")
        self.assertEqual(
            self.state["seconds"],
            200,
            "the count for the new day is the time since midnight",
        )

    def test_a_reboot_does_not_freeze_the_count(self):
        """The monotonic clock starts again after a reboot.

        The day's total is on the disk and stays -- that is the point of
        the disk -- but the counted part of the old boot's sessions is a
        number of a clock that no longer exists, so it is rebased, and
        the new boot's sessions are counted from their own start.
        """
        self.count()
        self.assertEqual(self.state["seconds"], 500)
        # A REBOOT: the monotonic clock is back at its beginning, and
        # the session is a new one that opened 30 seconds ago.
        self.now = 100.0
        self.module.session_clocks = lambda session: {
            "monotonic": 70.0,
            "wall": 70.0,
        }
        self.state["monotonic"] = int(1000000.0 * 1000000)
        self.count()
        self.assertEqual(
            self.state["seconds"],
            530,
            "the count froze after the reboot",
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


class WhatLogindSaysIsReadAsNumbers(unittest.TestCase):
    """The line the counter reads for a REAL session, made fake.

    GUARDS GATE RUNS 8, 9 AND 12: logind publishes a session's
    ``Timestamp`` (microseconds since the epoch), ``TimestampMonotonic``
    (microseconds since the boot), ``Seat`` and ``State`` -- and NO
    ``ActiveEnterTimestamp`` and NO ``ActiveState``: neither string is in
    systemd-logind 257 at all, and not in 252 either.

    THE TIMESTAMPS ARE NUMBERS. The wall-clock one is a number of
    microseconds, and a date is not read at all: a date is a display
    format, the night the clocks go back makes an hour of it ambiguous,
    and a child must not be charged an hour for a day that is not
    theirs.
    """

    def setUp(self):
        self.module = _load_screentime()
        # THE TOOLS ARE FAKE TOO: this test must not need loginctl or
        # busctl to be installed, because the PACKAGE BUILD runs in a
        # container that has neither.
        self.module.shutil = types.SimpleNamespace(
            which=lambda name: "/usr/bin/%s" % name
        )
        self.module.time = types.SimpleNamespace(
            time=lambda: 1792665600.0,
            monotonic=lambda: 1000.0,
            localtime=lambda t=None: (2026, 10, 22, 12, 0, 0, 0, 1, -1),
            mktime=lambda t: 1792665600.0,
        )

    def say(self, loginctl_text, busctl_text="t 1792665600000000"):
        """What the two tools answer: loginctl's lines and busctl's one."""

        def run(command, **kwargs):
            if command[0] == "loginctl":
                stdout = loginctl_text
            else:
                stdout = busctl_text
            return types.SimpleNamespace(
                returncode=0, stdout=stdout.encode("utf-8")
            )

        self.module.subprocess = types.SimpleNamespace(run=run)

    def test_an_active_seated_session_is_read_as_numbers(self):
        self.say("State=active\nSeat=seat0\nTimestampMonotonic=5631870118\n")
        clocks = self.module.session_clocks("3")
        self.assertIsNotNone(clocks)
        self.assertAlmostEqual(clocks["monotonic"], 5631.870118)
        self.assertAlmostEqual(clocks["wall"], 1792665600.0)

    def test_an_online_session_is_not_counted(self):
        self.say("State=online\nSeat=seat0\nTimestampMonotonic=5631870118\n")
        self.assertIsNone(self.module.session_clocks("3"))

    def test_a_session_without_a_seat_is_not_counted(self):
        # systemd's own manager registers a session of the user with no
        # seat, no VT and no screen, and logind calls it active always.
        # Counting it would use up a child's whole day on the manager's
        # behalf.
        self.say("State=active\nSeat=\nTimestampMonotonic=5631870118\n")
        self.assertIsNone(self.module.session_clocks("4"))

    def test_a_missing_busctl_falls_back_to_this_program_s_own_clocks(self):
        # No busctl, or no answer: the session's age in wall seconds is
        # what this program's own clocks say, and that is what the day
        # arithmetic needs.
        self.say("State=active\nSeat=seat0\nTimestampMonotonic=5631870118\n",
                 busctl_text="")
        self.module.shutil = types.SimpleNamespace(
            which=lambda name: None if name == "busctl" else "/usr/bin/%s" % name
        )
        clocks = self.module.session_clocks("3")
        self.assertIsNotNone(clocks)
        self.assertAlmostEqual(clocks["monotonic"], 5631.870118)


class TheCountDoesNotDependOnTheTimeZone(unittest.TestCase):
    """The same seconds, in every zone.

    THE COUNTING IS MONOTONIC, and a monotonic clock does not know what
    time zone it is in: the count of a session is the same number in
    UTC, in Asia/Hebron (where the clocks go back in October) and
    anywhere else. A count that depended on the zone would be a count
    that changed when the machine's zone was set, and the night the
    clocks go back would make an hour of a child's day ambiguous.
    """

    def counted_in(self, zone):
        module = _load_screentime()
        os.environ["TZ"] = zone
        time.tzset()
        try:
            if time.tzname == ("UTC", "UTC") and zone != "UTC":
                raise unittest.SkipTest(
                    "this machine has no time zone data for %s" % zone
                )
            module.time = types.SimpleNamespace(
                time=lambda: 1792665600.0,
                monotonic=lambda: 1000.0,
                localtime=lambda t=None: (2026, 10, 22, 12, 0, 0, 0, 1, -1),
                mktime=lambda t: 1792665600.0,
                strftime=lambda fmt, t=None: "2026-10-22",
            )
            module.sessions_of = lambda user: ["42"]
            module.session_clocks = lambda session: {
                "monotonic": 400.0,
                "wall": 1792665600.0 - 600.0,
            }
            return module.active_seconds("kid1")
        finally:
            os.environ.pop("TZ", None)
            time.tzset()

    def test_the_same_seconds_in_utc_and_in_a_zone_that_goes_back(self):
        in_utc = self.counted_in("UTC")
        in_hebron = self.counted_in("Asia/Hebron")
        self.assertEqual(in_utc, 600)
        self.assertEqual(
            in_utc,
            in_hebron,
            "the count changed with the time zone",
        )


if __name__ == "__main__":
    unittest.main()
