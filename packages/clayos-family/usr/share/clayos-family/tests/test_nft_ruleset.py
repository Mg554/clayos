#!/usr/bin/python3
"""The ruleset the helper hands to nft, judged by nft itself.

Twice now (supervisor note 7) an L2 gate run spent an hour in QEMU to
discover a SYNTAX error that nft finds in a second, because the two
errors share a property: nft refuses the WHOLE ruleset when ONE line of
it is wrong, and a refused ruleset is no firewall at all -- the strict
child reaches the internet, the filtered child's resolver is never
consulted, and the gate sees an empty table where the firewall should
be. First the members of a set were written without the separating
commas ("unexpected number, expecting comma or '}'"); then the
second-resolver drop said "meta nfproto nfproto ipv6" ("no symbol type
information").

So this test feeds the ruleset nft_rules_for generates to `nft -c` -- the
check, not the load -- over a MATRIX of policies, and requires rc 0
every time: every internet mode ALONE, the modes TOGETHER, two children
per mode, and resolvers in both families. `nft -c` builds the same
in-kernel objects the load builds and then throws them away, so it is a
syntax and kernel-type check and no more; it needs the netlink (a plain
root container without CAP_NET_ADMIN fails its first probe with "cache
initialization failed: Operation not permitted" -- measured), and where
nft is missing or the netlink cannot be reached the test FAILS the
build, never skips: a build environment that cannot judge the ruleset
must not pass it by default. The one permission it needs is OPT-IN
(supervisor note 7, addendum 2): the build environment is started with
scripts/in-build-env.sh --net-admin by exactly the steps that build the
family package.

The mutation nft-ruleset-syntax in scripts/l2-mutation-proof.sh writes
the nfproto/no-meta form back and shows this file FAILING on it.
"""

import importlib.machinery
import importlib.util
import shutil
import subprocess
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


def _policy(user, internet="on", resolver=None):
    return types.SimpleNamespace(user=user, internet=internet, resolver=resolver)


def _nft_check(script: str):
    """What nft itself says about the ruleset: rc, and nft's own words."""
    return subprocess.run(
        ["nft", "-c", "-f", "-"],
        input=script.encode("utf-8"),
        capture_output=True,
    )


class NftRulesetSyntaxTest(unittest.TestCase):
    """The matrix, and only nft's own verdict counts."""

    @classmethod
    def setUpClass(cls):
        cls.module = _load_helper()
        if shutil.which("nft") is None:
            self_fail = "nft is not installed in this build environment"
            raise unittest.TestCase.failureException(self_fail)
        verdict = _nft_check("table inet clayos_unit_probe {}\n")
        if verdict.returncode != 0:
            raise unittest.TestCase.failureException(
                "nft cannot reach the netlink here (the build environment "
                "did not opt in to --net-admin): %s"
                % verdict.stderr.decode("utf-8", "replace").strip()
            )
        cls.uids = {
            "kid1": 1001,
            "kid2": 1002,
            "kid3": 1003,
            "kid4": 1004,
        }
        cls.module.uid_of = lambda user: cls.uids[user]

    @classmethod
    def matrix(cls):
        """Every internet mode alone, all modes together, two per mode,
        IPv4 and IPv6 resolvers. The matrix is the MEASUREMENT, and it is
        named: a case that fails tells what shape of policy broke."""
        return (
            ("one child on", {"kid1": _policy("kid1", "on")}),
            ("one child off", {"kid1": _policy("kid1", "off")}),
            (
                "one child filtered, an IPv4 resolver",
                {"kid1": _policy("kid1", "filtered", "192.0.2.53")},
            ),
            (
                "one child filtered, an IPv6 resolver",
                {"kid1": _policy("kid1", "filtered", "2001:db8::53")},
            ),
            (
                "two children off",
                {
                    "kid1": _policy("kid1", "off"),
                    "kid2": _policy("kid2", "off"),
                },
            ),
            (
                "two children on",
                {
                    "kid1": _policy("kid1", "on"),
                    "kid2": _policy("kid2", "on"),
                },
            ),
            (
                "two children filtered, IPv4 resolvers",
                {
                    "kid1": _policy("kid1", "filtered", "192.0.2.53"),
                    "kid2": _policy("kid2", "filtered", "198.51.100.53"),
                },
            ),
            (
                "two children filtered, IPv4 and IPv6 resolvers",
                {
                    "kid1": _policy("kid1", "filtered", "192.0.2.53"),
                    "kid2": _policy("kid2", "filtered", "2001:db8::53"),
                },
            ),
            (
                "all modes together",
                {
                    "kid1": _policy("kid1", "on"),
                    "kid2": _policy("kid2", "off"),
                    "kid3": _policy("kid3", "filtered", "192.0.2.53"),
                    "kid4": _policy("kid4", "filtered", "2001:db8::53"),
                },
            ),
        )

    def test_nft_parses_the_whole_ruleset_for_every_matrix_member(self):
        for name, policies in self.matrix():
            with self.subTest(matrix=name):
                script = "\n".join(self.module.nft_rules_for(policies))
                verdict = _nft_check(script)
                self.assertEqual(
                    verdict.returncode,
                    0,
                    "nft refuses the WHOLE ruleset for %s, so the "
                    "firewall is not applied at all: %s"
                    % (name, verdict.stderr.decode("utf-8", "replace").strip()),
                )

    def test_the_l2_selftest_policies_parse(self):
        """The four policies the L2 gate's own guest sets. They are the
        ones whose refusal cost an hour of QEMU: the same check, here,
        is seconds."""
        policies = {
            "kid1": _policy("kid1", "off"),
            "kid2": _policy("kid2", "on"),
            "kid3": _policy("kid3", "filtered", "127.0.0.9"),
            "kid4": _policy("kid4", "on"),
        }
        script = "\n".join(self.module.nft_rules_for(policies))
        verdict = _nft_check(script)
        self.assertEqual(
            verdict.returncode,
            0,
            "nft refuses the L2 selftest's own policies: %s"
            % verdict.stderr.decode("utf-8", "replace").strip(),
        )


if __name__ == "__main__":
    unittest.main()
