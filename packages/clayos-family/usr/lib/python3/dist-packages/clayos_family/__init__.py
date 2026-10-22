"""The CLAYOS Family app: your children's accounts and settings.

The package has three parts, and the boundary between them is the whole
design:

  * :mod:`clayos_family.policy` -- WHAT a parent's choices mean. The
    fixed lists of allowed values, and the policy file format. It is
    imported by BOTH sides of the privilege boundary, so the helper and
    the backend cannot disagree about what a value is.

  * :mod:`clayos_family.backend` -- the ONE way to ask for a change.
    It runs as the parent, unprivileged, and asks the root helper to do
    the work through ``pkexec`` and polkit. The GUI and the command
    line both go through it.

  * :mod:`clayos_family.app` -- the GTK 4 window.

And there is ONE privileged program: ``/usr/libexec/clayos-family/helper``.
"""

__all__ = ["backend", "policy"]
