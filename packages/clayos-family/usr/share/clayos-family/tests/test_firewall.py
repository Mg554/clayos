#!/usr/bin/python3
"""The unit tests of the CLAYOS Family firewall rules.

The gate measures the firewall from inside the guest, with real children
and real traffic. These tests measure the THING the rules are made of: the
ruleset the helper hands to nft, before nft has anything to say about it.

THE COMMA. nft writes a set's members as "elements = { 1001, 1002 }", and
the comma is not decoration: "elements = { 1001 1002 }" is refused with
"syntax error, unexpected number, expecting comma or '}'" (measured in
trixie's nftables). And nft refuses the WHOLE ruleset when one line of it
is wrong -- so one missing comma, with two children whose internet is off,
takes the firewall away from EVERYBODY, and the child whose internet is on
is stopped as well. The mutation internet-off-for-everybody found it, and
this test is why it cannot come back.
"""

import importlib.machinery
import importlib.util
import types
import unittest
from pathlib import Path


def _load_helper():
    """The root helper, loaded from where the package installs it."""
    candidates = [
        Path("/usr/libexec/clayos-family/helper"),
        Path(__file__).resolve().parent.parent.parent.parent.parent
        / "usr/libexec/clayos-family/helper",
    ]
    for candidate in candidates:
        if candidate.exists():
            spec = importlib.util.spec_from_file_location(
                "clayos_family_helper",
                str(candidate),
                loader=importlib.machinery.SourceFileLoader(
                    "clayos_family_helper", str(candidate)
                ),
            )
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
    raise unittest.SkipTest("the helper is not installed here")


def _policy(user, internet="on"):
    return types.SimpleNamespace(user=user, internet=internet)


class FirewallRulesTest(unittest.TestCase):
    """The ruleset the helper hands to nft."""

    def setUp(self):
        self.module = _load_helper()
        self.uids = {"kid1": 1001, "kid2": 1002, "kid3": 1003}
        self.module.uid_of = lambda user: self.uids[user]

    def rules(self, policies):
        return "\n".join(self.module.nft_rules_for(policies))

    def elements_line(self, rules, name="internet_off"):
        for line in rules.splitlines():
            if "elements = {" in line and name.split("_")[0] in line:
                return line.strip()
        return ""

    def test_one_child_with_the_internet_off_is_written(self):
        rules = self.rules({"kid1": _policy("kid1", "off")})
        self.assertIn("elements = { 1001 }", rules)

    def test_two_children_with_the_internet_off_are_separated_by_commas(self):
        rules = self.rules(
            {"kid1": _policy("kid1", "off"), "kid2": _policy("kid2", "off")}
        )
        self.assertIn(
            "elements = { 1001, 1002 }",
            rules,
            "the members of the set are not separated by commas",
        )

    def test_three_children_with_the_internet_off_are_separated_by_commas(self):
        rules = self.rules(
            {
                "kid1": _policy("kid1", "off"),
                "kid2": _policy("kid2", "off"),
                "kid3": _policy("kid3", "off"),
            }
        )
        self.assertIn("elements = { 1001, 1002, 1003 }", rules)

    def test_two_filtered_children_are_separated_by_commas(self):
        rules = self.rules(
            {
                "kid1": _policy("kid1", "filtered"),
                "kid2": _policy("kid2", "filtered"),
            }
        )
        self.assertIn("elements = { 1001, 1002 }", rules)

    def test_an_empty_set_has_no_elements_line_at_all(self):
        # "elements = { }" is a syntax error -- "unexpected '}'" -- so an
        # empty set is written with no members line at all.
        rules = self.rules({"kid1": _policy("kid1", "on")})
        self.assertNotIn("elements = { }", rules)

    def test_no_line_of_the_ruleset_has_two_members_without_a_comma(self):
        """The whole ruleset, checked the way nft would check it.

        Every "elements = { ... }" line is read the way nft reads it: a
        list of numbers, separated by commas. A line with two numbers and
        no comma between them is the syntax error that takes the whole
        firewall away.
        """
        rules = self.rules(
            {
                "kid1": _policy("kid1", "off"),
                "kid2": _policy("kid2", "filtered"),
                "kid3": _policy("kid3", "off"),
            }
        )
        for line in rules.splitlines():
            if "elements = {" not in line:
                continue
            members = line.split("{", 1)[1].split("}", 1)[0].strip()
            if not members:
                continue
            parts = [part.strip() for part in members.split(",")]
            self.assertTrue(all(part.isdigit() for part in parts),
                            "a member of the set is not a number: %r" % line)
            self.assertGreater(len(parts), 0)
            for part in parts:
                self.assertNotIn(" ", part, "two members and no comma: %r" % line)


if __name__ == "__main__":
    unittest.main()
