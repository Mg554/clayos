"""The CLAYOS Family BACKEND: the one way to ask for a change.

The GUI and the command line are two faces of this module. Both run as
the PARENT, unprivileged, and both ask the root helper to do the work
through :func:`call_helper`, which is the ONLY place in the product that
runs ``pkexec``.

So there is one code path from a parent's choice to the system's
answer, and it is the one that goes through polkit. A second path --
one that changed a policy file directly, or that ran a command with
``sudo`` -- would be a way around the authorization, and the gate
checks that there is not one.

WHAT THIS MODULE IS NOT. It does not decide anything. It does not know
what "filtered" means or which apps exist; it validates the REQUEST
against the same fixed lists the helper uses (see
:mod:`clayos_family.policy`), and then asks the helper.

THE HELPERS IT CALLS.

  * ``list``     -- every kid and their policy
  * ``get``      -- one kid's policy
  * ``set``      -- change one setting
  * ``add``      -- create a kid
  * ``remove``   -- remove a kid's policy
  * ``report``   -- a kid's stars, badges and levels
  * ``apps``     -- the apps whose permissions can be set
  * ``apply``    -- make every policy true again
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from typing import Dict, List, Optional

sys.path.insert(0, "/usr/lib/python3/dist-packages")

from clayos_family import policy as policy_module  # noqa: E402
from clayos_family.policy import Policy, PolicyError  # noqa: E402

__all__ = [
    "Backend",
    "BackendError",
    "HELPER_PATH",
    "POLKIT_ACTION",
    "call_helper",
    "helper_available",
]

#: The ONE root helper. Every change goes through this program.
HELPER_PATH = "/usr/libexec/clayos-family/helper"

#: The polkit action the helper is reached under.
POLKIT_ACTION = "org.clayos.family.manage"


class BackendError(Exception):
    """The helper refused, or could not be reached.

    The MESSAGE is what the parent is shown, so it says what went wrong
    and not merely that something did.
    """


def helper_available() -> bool:
    """Whether the helper is installed on this machine."""
    return os.path.exists(HELPER_PATH) and os.access(HELPER_PATH, os.X_OK)


def call_helper(
    command: str, *arguments: str, password: str = ""
) -> Dict[str, object]:
    """Run the root helper, and return its answer.

    The helper is run through ``pkexec``, which asks polkit whether the
    CALLER may run it, under the action ``org.clayos.family.manage``.
    The answer is JSON on the helper's standard output; the helper's
    standard error is the human-readable part and is passed on when
    there is no answer.

    The arguments are validated HERE as well as in the helper. That is
    not duplication for its own sake: the backend refuses a value the
    helper would refuse, so the parent gets the message immediately and
    without a password prompt, and the helper still refuses it because
    it does not trust the caller.

    THE PASSWORD goes on the helper's standard input, never on its
    command line. A command line is in the process list, and every
    account on the machine can read that.
    """
    if not helper_available():
        raise BackendError(
            "the CLAYOS Family helper is not installed at %s" % HELPER_PATH
        )
    if shutil.which("pkexec") is None:
        raise BackendError(
            "pkexec is not installed, so the family settings cannot be changed"
        )
    command_line = ["pkexec", HELPER_PATH, "--family", command] + list(arguments)
    payload = ("%s\n" % password).encode("utf-8") if password else b""
    result = subprocess.run(command_line, input=payload, capture_output=True, check=False)
    stdout = result.stdout.decode("utf-8", "replace").strip()
    stderr = result.stderr.decode("utf-8", "replace").strip()
    if result.returncode != 0:
        raise BackendError(stderr or stdout or "the helper refused the request")
    if not stdout:
        raise BackendError("the helper said nothing")
    try:
        answer = json.loads(stdout.splitlines()[-1])
    except ValueError as exc:
        raise BackendError("the helper's answer was not JSON (%s)" % exc)
    if not isinstance(answer, dict):
        raise BackendError("the helper's answer was not an object")
    return answer


class Backend:
    """The family settings, as the parent sees them.

    This is the object the GUI and the command line both hold. Every
    method that CHANGES something goes through the helper; the methods
    that only READ something read the policy files, which are readable
    by everybody on purpose.
    """

    def __init__(self) -> None:
        self._policies: Optional[Dict[str, Policy]] = None

    # -- reading ------------------------------------------------------------------

    def refresh(self) -> Dict[str, Policy]:
        """Read every policy from the disk."""
        policies, errors = policy_module.list_policies_with_errors()
        self._policies = {kid.user: kid for kid in policies}
        self.errors = errors
        return self._policies

    @property
    def policies(self) -> Dict[str, Policy]:
        """Every policy, read once and kept."""
        if self._policies is None:
            self.refresh()
        assert self._policies is not None
        return self._policies

    @property
    def errors(self) -> List[tuple]:
        """The policy files that could not be read, and why."""
        if not hasattr(self, "_errors"):
            self._errors = []
        return self._errors

    @errors.setter
    def errors(self, value) -> None:
        self._errors = value

    def kids(self) -> List[str]:
        """The names of the kids, in name order."""
        return sorted(self.policies)

    def get(self, user: str) -> Policy:
        """One kid's policy."""
        policies = self.policies
        if user not in policies:
            raise BackendError("this helper does not manage %r" % user)
        return policies[user]

    def apps(self) -> List[str]:
        """The apps whose permissions the parent can set."""
        answer = call_helper("apps")
        return list(answer.get("apps") or [])

    # -- changing -----------------------------------------------------------------

    def set(self, user: str, key: str, value: str) -> Policy:
        """Change one setting of one kid, and make it true.

        The value is checked HERE, against the same lists the helper
        uses, so that a mistake is refused with a clear message and
        without a password prompt. The helper checks it again.
        """
        if key == "group":
            policy_module.validate_group(value)
        elif key == "language":
            policy_module.validate_language(value)
        elif key == "internet":
            policy_module.validate_internet(value)
        elif key == "resolver":
            policy_module.validate_resolver(value)
        elif key == "software":
            policy_module.validate_software(value)
        elif key == "terminal":
            policy_module.validate_terminal(value)
        elif key == "screen_time":
            policy_module.validate_screen_time(value)
        elif key == "ai":
            policy_module.validate_ai(value)
        elif key == "app":
            if "=" not in value:
                raise BackendError(
                    "an app is set as <desktop id>=<allowed|blocked>, not %r" % value
                )
            _desktop_id, _, decision = value.partition("=")
            policy_module.validate_app(decision)
        else:
            raise BackendError(
                "unknown setting %r; the settings are group, language, internet, "
                "resolver, software, terminal, screen_time, ai and app" % key
            )
        call_helper("set", user, key, value)
        self.refresh()
        return self.get(user)

    def add(
        self, user: str, group: str = "little", language: str = "en", password: str = ""
    ) -> Policy:
        """Create a kid's account and their policy.

        The password is passed to the helper on its standard input, and
        never on a command line: a command line is in the process list,
        and every account on the machine can read that.
        """
        policy_module.validate_group(group)
        policy_module.validate_language(language)
        call_helper("add", user, "--group", group, "--language", language, password=password)
        self.refresh()
        return self.get(user)

    def remove(self, user: str) -> None:
        """Remove a kid's policy, and everything it created."""
        call_helper("remove", user)
        self.refresh()

    def apply(self) -> None:
        """Make every policy true again."""
        call_helper("apply")
        self.refresh()

    # -- the report -----------------------------------------------------------------

    def report(self, user: str) -> Dict[str, object]:
        """A kid's stars, badges and levels, for the parent.

        It is read through the helper, because the progress store is
        0600 and belongs to the kid: the parent is reading the child's
        own record, and the child's record stays the child's.
        """
        answer = call_helper("report", user)
        return answer
