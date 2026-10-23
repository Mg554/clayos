"""The CLAYOS Family policy: what a parent's choices MEAN.

This module is the CONTRACT, and it is imported by BOTH sides of the
privilege boundary:

  * the HELPER (:mod:`clayos_family.helper`), which runs as root and
    enforces the policy, and
  * the BACKEND (:mod:`clayos_family.backend`), which runs as the parent
    and asks the helper to enforce it.

So a value that is not in this module cannot be set by either side. That
is the whole point of the module being separate from both: a list of
allowed values that lives in the helper is a list the backend cannot
check, and a check the backend does alone is a check the helper does not
share.

THE MODEL. A kid is a NORMAL Linux account the parent creates in the
app -- not in sudo, not in adm -- with an age group and a language. The
policy for that kid is ONE JSON file under
``/etc/claios/family/kids.d/<user>.json``, written ONLY by the helper.

The file holds no secret: it says which apps are allowed, whether the
internet is on, and so on. It is readable by everyone on purpose, so
that the hub (running as the kid) can hide the apps the kid is not
allowed, and so that a parent can read it with ``cat``.

WHAT IS NOT HERE. Nothing in this module touches the system. It defines
WHAT a policy means; :mod:`clayos_family.helper` decides how to make it
true. That separation is what lets the whole model be unit-tested
without root, without a kernel and without a guest.
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

__all__ = [
    "AGE_GROUPS",
    "AI_MODES",
    "APP_POLICIES",
    "Group",
    "INTERNET_MODES",
    "LANGUAGES",
    "Policy",
    "PolicyError",
    "SCREEN_TIME_UNLIMITED",
    "SOFTWARE_POLICIES",
    "TERMINAL_POLICIES",
    "default_policy",
    "parse_policy",
    "policy_path",
    "read_policy",
    "validate_app",
    "validate_ai",
    "validate_group",
    "validate_internet",
    "validate_language",
    "validate_screen_time",
    "validate_software",
    "validate_terminal",
]

#: Where the policies live. Written ONLY by the helper.
POLICY_DIR = "/etc/clayos/family/kids.d"

#: The four age groups, by their stable ids. THE SAME IDS the L1 hub
#: uses, because a kid's group is the group their apps are listed under:
#: one child must not be "little" to the family app and "explorers" to
#: the hub. The Arabic names are the ones the user approved on 2026-10-22.
AGE_GROUPS = ("little", "explorers", "makers", "grownups")

#: The Arabic name of each age group, and the English one.
GROUP_NAMES = {
    "little": ("Little Ones", "الصغار"),
    "explorers": ("Explorers", "المستكشفون"),
    "makers": ("Makers", "الصانعون"),
    "grownups": ("Grown-ups", "الكبار"),
}

#: The languages the family app speaks.
LANGUAGES = ("en", "ar")

#: What a kid's internet may be.
#:
#: * ``on`` -- nothing is filtered;
#: * ``filtered`` -- the kid's DNS (udp AND tcp 53) is dnat'ed to the
#:   resolver the parent chose, and no other DNS or DNS-over-TLS (853)
#:   may leave the machine. DNS-over-HTTPS on 443 cannot be told apart
#:   from the web by a port, so it is NOT stopped;
#: * ``off`` -- nothing may leave the machine at all.
INTERNET_MODES = ("on", "filtered", "off")

#: Whether the kid may install software.
SOFTWARE_POLICIES = ("no", "yes")

#: Whether the kid may open a terminal.
TERMINAL_POLICIES = ("no", "yes")

#: What a kid's AI may be.
#:
#: * ``off`` -- no AI at all;
#: * ``local`` -- the local model only;
#: * ``remote`` -- the local model, and remote services too.
#:
#: L2 STORES this and EXPOSES it through the API. The NETWORK
#: enforcement of "local only" arrives in L6, and the UI and the docs
#: say so: a setting that is stored but not yet enforced must not be
#: shown as if it were a guarantee.
AI_MODES = ("off", "local", "remote")

#: The screen time that means "no limit".
SCREEN_TIME_UNLIMITED = "unlimited"

#: What may be done with each app.
APP_POLICIES = ("allowed", "blocked")

#: The default resolver for a FILTERED kid, when the parent has not
#: chosen one. Documented here because it is a promise about what the
#: kid's DNS will be.
DEFAULT_RESOLVER = "9.9.9.9"

#: The name of the group the four age groups are also. A kid's AGE
#: group is not a UNIX group: it says which apps the kid may see, and
#: the hub lists them. The kid's UNIX account is its own thing.


class PolicyError(ValueError):
    """A policy, or a request to change one, that is not allowed."""


@dataclass(frozen=True)
class Group:
    """One age group, by its stable id."""

    id: str
    name_en: str
    name_ar: str

    def name(self, language: str) -> str:
        """The group's name in one language."""
        return self.name_ar if language == "ar" else self.name_en


GROUPS: Tuple[Group, ...] = tuple(
    Group(gid, GROUP_NAMES[gid][0], GROUP_NAMES[gid][1]) for gid in AGE_GROUPS
)


def group_by_id(gid: str) -> Group:
    """The group with this id."""
    for group in GROUPS:
        if group.id == gid:
            return group
    raise PolicyError(
        "unknown age group %r; the groups are %s" % (gid, ", ".join(AGE_GROUPS))
    )


@dataclass
class Policy:
    """One kid's policy, as the helper enforces it.

    Every field is a VALUE, and every value comes from a fixed set in
    this module. The helper refuses anything else, and so does the
    backend, and they refuse the same things because they read the same
    lists.
    """

    user: str
    group: str = "little"
    language: str = "en"
    #: App desktop id -> "allowed" or "blocked".
    apps: Dict[str, str] = field(default_factory=dict)
    #: One of INTERNET_MODES.
    internet: str = "filtered"
    #: The resolver a FILTERED kid's DNS is forced to.
    resolver: str = DEFAULT_RESOLVER
    #: One of SOFTWARE_POLICIES.
    software: str = "no"
    #: One of TERMINAL_POLICIES.
    terminal: str = "no"
    #: Screen time in minutes per day, or SCREEN_TIME_UNLIMITED.
    screen_time: str = SCREEN_TIME_UNLIMITED
    #: One of AI_MODES.
    ai: str = "off"

    def as_dict(self) -> Dict[str, object]:
        """The policy as the JSON the helper writes."""
        return {
            "user": self.user,
            "group": self.group,
            "language": self.language,
            "apps": dict(sorted(self.apps.items())),
            "internet": self.internet,
            "resolver": self.resolver,
            "software": self.software,
            "terminal": self.terminal,
            "screen_time": self.screen_time,
            "ai": self.ai,
        }

    def is_allowed(self, desktop_id: str) -> bool:
        """Whether an app is allowed for this kid.

        An app that is not named in the policy is ALLOWED: the policy
        says what is blocked, and an app nobody has thought about is
        one the kid may use. That is the opposite of a default-deny,
        and it is deliberate: the hub hides an app the policy blocks, and
        the ACL on the executable is what actually enforces it, so a
        default-deny would need an ACL on every app on the machine.
        """
        return self.apps.get(desktop_id, "allowed") == "allowed"

    def screen_minutes(self) -> Optional[int]:
        """The screen time in minutes per day, or None when unlimited."""
        if self.screen_time == SCREEN_TIME_UNLIMITED:
            return None
        return int(self.screen_time)


# --- the validators -------------------------------------------------------------------
# Each one takes a value and returns the value, or raises PolicyError
# with a message that says what was expected. They are used by BOTH
# sides, so that a value the backend accepts is a value the helper
# accepts.


def _one_of(value, allowed, what: str) -> str:
    if value not in allowed:
        raise PolicyError(
            "unknown %s %r; the %s are %s" % (what, value, what, ", ".join(allowed))
        )
    return value


def validate_group(value: str) -> str:
    """The age group, if it is one of the four."""
    return _one_of(value, AGE_GROUPS, "age group")


def validate_language(value: str) -> str:
    """The language, if the app speaks it."""
    return _one_of(value, LANGUAGES, "language")


def validate_internet(value: str) -> str:
    """The internet mode, if it is one of the three."""
    return _one_of(value, INTERNET_MODES, "internet mode")


def validate_software(value: str) -> str:
    """The software policy, if it is yes or no."""
    return _one_of(value, SOFTWARE_POLICIES, "software policy")


def validate_terminal(value: str) -> str:
    """The terminal policy, if it is yes or no."""
    return _one_of(value, TERMINAL_POLICIES, "terminal policy")


def validate_ai(value: str) -> str:
    """The AI mode, if it is one of the three."""
    return _one_of(value, AI_MODES, "AI mode")


def validate_app(value: str) -> str:
    """The app policy, if it is allowed or blocked."""
    return _one_of(value, APP_POLICIES, "app policy")


def validate_screen_time(value) -> str:
    """The screen time, if it is a number of minutes or unlimited.

    Zero is refused: a limit of zero minutes means the kid may not use
    the machine at all, which is not what "screen time" means and is
    better expressed by taking the account away.
    """
    if value == SCREEN_TIME_UNLIMITED:
        return SCREEN_TIME_UNLIMITED
    try:
        minutes = int(value)
    except (TypeError, ValueError):
        raise PolicyError(
            "a screen time is a number of minutes or %r, not %r"
            % (SCREEN_TIME_UNLIMITED, value)
        )
    if minutes <= 0:
        raise PolicyError("a screen time of %d minutes is not a limit" % minutes)
    if minutes > 24 * 60:
        raise PolicyError(
            "a screen time of %d minutes is more than a day" % minutes
        )
    return str(minutes)


def validate_resolver(value: str) -> str:
    """The resolver, if it is an IPv4 or IPv6 address.

    The resolver is put into an nftables rule, so it has to be an
    ADDRESS and nothing else: a value with a space in it would be two
    rules, and a value with a shell character in it would be something
    else entirely.
    """
    import ipaddress

    try:
        ipaddress.ip_address(value)
    except ValueError:
        raise PolicyError(
            "the resolver must be an IP address, not %r" % (value,)
        )
    return value


# --- reading and writing ----------------------------------------------------------------


def policy_path(user: str) -> str:
    """Where the policy of this user lives."""
    if not user or "/" in user or user in (".", ".."):
        raise PolicyError("a policy is per USER, and %r is not a user name" % (user,))
    return os.path.join(POLICY_DIR, "%s.json" % user)


def default_policy(user: str, group: str = "little", language: str = "en") -> Policy:
    """The policy a new kid starts with.

    The DEFAULTS ARE THE SAFE ONES: no internet to speak of (filtered,
    and only through one resolver), no software, no terminal, no AI and
    no screen limit. A parent loosens them one at a time, and every one
    of them is enforced by the system, so the starting point has to be
    the one that does not let anything through by accident.
    """
    return Policy(
        user=user,
        group=validate_group(group),
        language=validate_language(language),
    )


def parse_policy(raw: str, source: str = "") -> Policy:
    """Read a policy from its JSON, and refuse anything malformed.

    A policy file that cannot be read is a policy that is NOT applied,
    and the helper treats that as an error rather than as "no
    restrictions": a corrupted file must not quietly unlock a kid.
    """
    where = " in %s" % source if source else ""
    try:
        data = json.loads(raw)
    except ValueError as exc:
        raise PolicyError("the policy%s is not valid JSON (%s)" % (where, exc))
    if not isinstance(data, dict):
        raise PolicyError("the policy%s is not a JSON object" % where)
    user = data.get("user")
    if not isinstance(user, str) or not user.strip():
        raise PolicyError("the policy%s has no user" % where)
    apps = data.get("apps") or {}
    if not isinstance(apps, dict):
        raise PolicyError("the policy%s has no apps list" % where)
    clean_apps: Dict[str, str] = {}
    for key, value in apps.items():
        if not isinstance(key, str) or not key.strip():
            raise PolicyError("the policy%s has an app with no name" % where)
        clean_apps[key] = validate_app(value)
    return Policy(
        user=user,
        group=validate_group(data.get("group", "little")),
        language=validate_language(data.get("language", "en")),
        apps=clean_apps,
        internet=validate_internet(data.get("internet", "filtered")),
        resolver=validate_resolver(data.get("resolver", DEFAULT_RESOLVER)),
        software=validate_software(data.get("software", "no")),
        terminal=validate_terminal(data.get("terminal", "no")),
        screen_time=validate_screen_time(data.get("screen_time", SCREEN_TIME_UNLIMITED)),
        ai=validate_ai(data.get("ai", "off")),
    )


def read_policy(path: str) -> Policy:
    """Read the policy in this file."""
    with open(path, "r", encoding="utf-8") as handle:
        return parse_policy(handle.read(), source=path)


def list_policies(directory: str = POLICY_DIR) -> List[Policy]:
    """Every policy in the directory, in name order.

    A file that cannot be read is SKIPPED, and the reason is not lost:
    :func:`list_policies_with_errors` says so. A parent whose machine
    has one bad policy file should still see the other children.
    """
    policies, _errors = list_policies_with_errors(directory)
    return policies


def list_policies_with_errors(
    directory: str = POLICY_DIR,
) -> Tuple[List[Policy], List[Tuple[str, str]]]:
    """Every policy in the directory, and every file that could not be read."""
    policies: List[Policy] = []
    errors: List[Tuple[str, str]] = []
    try:
        names = sorted(os.listdir(directory))
    except OSError:
        return policies, errors
    for name in names:
        if not name.endswith(".json"):
            continue
        path = os.path.join(directory, name)
        try:
            policies.append(read_policy(path))
        except (OSError, PolicyError) as exc:
            errors.append((name, str(exc)))
    return policies, errors
