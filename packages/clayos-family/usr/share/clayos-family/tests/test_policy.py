#!/usr/bin/python3
"""The unit tests of the CLAYOS Family policy model.

They run in TWO places, and they are the same tests in both:

  * at package build time, by ``dh_auto_test``, so a broken policy model never
    reaches a user's machine; and
  * inside the guest, by the L2 gate, so what ships is what was tested.

They are about the promises the model makes: every value comes from a
fixed set, a policy file that cannot be read is REFUSED rather than
quietly treated as "no restrictions", and the two SIDES of the privilege
boundary -- the helper and the backend -- cannot disagree about what a
value is, because they read the same lists.
"""

import json
import os
import stat
import tempfile
import unittest
from pathlib import Path

from clayos_family import policy as policy_module
from clayos_family.policy import (
    AGE_GROUPS,
    AI_MODES,
    APP_POLICIES,
    INTERNET_MODES,
    LANGUAGES,
    Policy,
    PolicyError,
    SCREEN_TIME_UNLIMITED,
    SOFTWARE_POLICIES,
    TERMINAL_POLICIES,
    default_policy,
    list_policies_with_errors,
    parse_policy,
    policy_path,
    read_policy,
    validate_ai,
    validate_app,
    validate_group,
    validate_internet,
    validate_language,
    validate_resolver,
    validate_screen_time,
    validate_software,
    validate_terminal,
)


class PolicyModelTest(unittest.TestCase):
    """The fixed sets, and what they refuse."""

    def test_the_four_age_groups_are_the_stable_ones(self):
        self.assertEqual(AGE_GROUPS, ("little", "explorers", "makers", "grownups"))

    def test_the_groups_are_the_same_ids_the_hub_uses(self):
        """One child must not be "little" to the family app and "explorers" to the hub."""
        try:
            from clayos_learn.progress import GROUP_IDS as HUB_GROUPS
        except ImportError:
            self.skipTest("the hub's progress store is not installed here")
        self.assertEqual(tuple(AGE_GROUPS), tuple(HUB_GROUPS))

    def test_the_arabic_group_names_are_the_approved_ones(self):
        """The user approved these on 2026-10-22."""
        self.assertEqual(
            [policy_module.group_by_id(g).name_ar for g in AGE_GROUPS],
            ["الصغار", "المستكشفون", "الصانعون", "الكبار"],
        )

    def test_an_unknown_age_group_is_refused(self):
        with self.assertRaises(PolicyError):
            validate_group("teenagers")

    def test_an_unknown_language_is_refused(self):
        with self.assertRaises(PolicyError):
            validate_language("fr")

    def test_an_unknown_internet_mode_is_refused(self):
        for bad in ("yes", "maybe", "", "ON", "filtered "):
            with self.assertRaises(PolicyError):
                validate_internet(bad)

    def test_the_three_internet_modes_are_the_three(self):
        self.assertEqual(INTERNET_MODES, ("on", "filtered", "off"))

    def test_an_unknown_software_or_terminal_policy_is_refused(self):
        for bad in ("maybe", "true", ""):
            with self.assertRaises(PolicyError):
                validate_software(bad)
            with self.assertRaises(PolicyError):
                validate_terminal(bad)

    def test_the_software_and_terminal_policies_are_yes_and_no(self):
        self.assertEqual(SOFTWARE_POLICIES, ("no", "yes"))
        self.assertEqual(TERMINAL_POLICIES, ("no", "yes"))

    def test_an_unknown_ai_mode_is_refused(self):
        with self.assertRaises(PolicyError):
            validate_ai("sometimes")

    def test_the_three_ai_modes_are_the_three(self):
        self.assertEqual(AI_MODES, ("off", "local", "remote"))

    def test_an_unknown_app_policy_is_refused(self):
        with self.assertRaises(PolicyError):
            validate_app("maybe")

    def test_the_app_policies_are_allowed_and_blocked(self):
        self.assertEqual(APP_POLICIES, ("allowed", "blocked"))

    def test_a_screen_time_of_zero_is_refused(self):
        """A limit of zero minutes is not a limit."""
        with self.assertRaises(PolicyError):
            validate_screen_time("0")

    def test_a_screen_time_that_is_not_a_number_is_refused(self):
        for bad in ("soon", "", "-5", "1.5", None):
            with self.assertRaises(PolicyError):
                validate_screen_time(bad)

    def test_a_screen_time_of_more_than_a_day_is_refused(self):
        with self.assertRaises(PolicyError):
            validate_screen_time(str(24 * 60 + 1))

    def test_unlimited_is_a_screen_time(self):
        self.assertEqual(validate_screen_time("unlimited"), SCREEN_TIME_UNLIMITED)

    def test_a_resolver_that_is_not_an_address_is_refused(self):
        """The resolver goes into a firewall rule."""
        for bad in ("not-an-address", "9.9.9.9 evil", "", "9.9.9.9; rm -rf /"):
            with self.assertRaises(PolicyError):
                validate_resolver(bad)

    def test_a_resolver_that_is_an_address_is_accepted(self):
        self.assertEqual(validate_resolver("9.9.9.9"), "9.9.9.9")
        self.assertEqual(validate_resolver("2001:4860:4860::8888"), "2001:4860:4860::8888")


class PolicyFileTest(unittest.TestCase):
    """Reading and writing the policy files."""

    def setUp(self):
        self._temporary = tempfile.TemporaryDirectory(prefix="clayos-family-policy.")
        self.addCleanup(self._temporary.cleanup)
        self.root = Path(self._temporary.name)

    def test_the_default_policy_is_the_safe_one(self):
        """A new kid starts with nothing open."""
        policy = default_policy("sara")
        self.assertEqual(policy.user, "sara")
        self.assertEqual(policy.group, "little")
        self.assertEqual(policy.language, "en")
        self.assertEqual(policy.internet, "filtered")
        self.assertEqual(policy.software, "no")
        self.assertEqual(policy.terminal, "no")
        self.assertEqual(policy.ai, "off")
        self.assertEqual(policy.screen_time, SCREEN_TIME_UNLIMITED)

    def test_an_app_that_is_not_named_is_allowed(self):
        """The policy says what is BLOCKED, and an unnamed app is allowed.

        A default-deny would need an ACL on every app on the machine,
        and would break every app the moment a new one was installed.
        """
        policy = default_policy("sara")
        self.assertTrue(policy.is_allowed("org.example.App.desktop"))
        policy.apps["org.example.App.desktop"] = "blocked"
        self.assertFalse(policy.is_allowed("org.example.App.desktop"))
        policy.apps["org.example.App.desktop"] = "allowed"
        self.assertTrue(policy.is_allowed("org.example.App.desktop"))

    def test_a_policy_round_trips_through_its_json(self):
        policy = default_policy("sara", group="makers", language="ar")
        policy.internet = "off"
        policy.apps["org.example.App.desktop"] = "blocked"
        again = parse_policy(json.dumps(policy.as_dict()), source="test")
        self.assertEqual(again.as_dict(), policy.as_dict())

    def test_a_policy_that_is_not_json_is_refused(self):
        with self.assertRaises(PolicyError):
            parse_policy("{ this is not json", source="test")

    def test_a_policy_that_is_not_an_object_is_refused(self):
        with self.assertRaises(PolicyError):
            parse_policy("[1, 2, 3]", source="test")

    def test_a_policy_with_an_unknown_value_is_refused(self):
        """A policy with a value that is not in the fixed set is REFUSED.

        It is not "the unknown value is ignored": a policy that cannot be
        read is a policy that is NOT applied, and the helper treats that
        as an error rather than as "no restrictions".
        """
        raw = json.dumps({"user": "sara", "group": "teenagers"})
        with self.assertRaises(PolicyError):
            parse_policy(raw, source="test")

    def test_a_policy_with_no_user_is_refused(self):
        with self.assertRaises(PolicyError):
            parse_policy(json.dumps({"group": "little"}), source="test")

    def test_a_policy_path_is_per_user(self):
        self.assertTrue(policy_path("sara").endswith("/sara.json"))
        for bad in ("", "..", "a/b", "../etc/passwd"):
            with self.assertRaises(PolicyError):
                policy_path(bad)

    def test_the_policies_are_listed_in_name_order(self):
        for name in ("sara", "ali", "noor"):
            (self.root / (name + ".json")).write_text(
                json.dumps(default_policy(name).as_dict()), encoding="utf-8"
            )
        policies, errors = list_policies_with_errors(str(self.root))
        self.assertEqual([p.user for p in policies], ["ali", "noor", "sara"])
        self.assertEqual(errors, [])

    def test_a_policy_that_cannot_be_read_is_reported_and_the_others_are_read(self):
        """One bad file does not hide the other children."""
        (self.root / "sara.json").write_text(
            json.dumps(default_policy("sara").as_dict()), encoding="utf-8"
        )
        (self.root / "broken.json").write_text("{ not json", encoding="utf-8")
        policies, errors = list_policies_with_errors(str(self.root))
        self.assertEqual([p.user for p in policies], ["sara"])
        self.assertEqual(len(errors), 1)
        self.assertEqual(errors[0][0], "broken.json")

    def test_a_policy_with_a_bad_value_is_reported_and_not_applied(self):
        """A policy that cannot be understood is NOT "no restrictions"."""
        (self.root / "sara.json").write_text(
            json.dumps({"user": "sara", "internet": "maybe"}), encoding="utf-8"
        )
        policies, errors = list_policies_with_errors(str(self.root))
        self.assertEqual(policies, [])
        self.assertEqual(len(errors), 1)
        self.assertIn("internet mode", errors[0][1])


class ScreenTimeTest(unittest.TestCase):
    """The screen time, as a number of minutes."""

    def test_unlimited_is_no_minutes(self):
        policy = default_policy("sara")
        self.assertIsNone(policy.screen_minutes())

    def test_a_limit_is_that_many_minutes(self):
        policy = default_policy("sara")
        policy.screen_time = "45"
        self.assertEqual(policy.screen_minutes(), 45)


if __name__ == "__main__":
    unittest.main()
