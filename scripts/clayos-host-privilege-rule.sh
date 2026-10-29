#!/bin/bash
# clayos-host-privilege-rule.sh -- the ONE "no host privilege" rule that C2.0 (verify-c2.sh) and L1.0
# (verify-l1.sh) both call, so the two gates cannot drift apart again (L4 mission A3).
# The rule itself is clayos-host-privilege-rule.py, next to this file (its docstring says what a call is,
# how a message that only MENTIONS a tool is told apart, and which allowances exist). It is a .py file so
# that the rule's own pattern text is not part of the tree it scans.
#   clayos-host-privilege-rule.sh --tree <dir> [--raw]    violations as path:lineno:text; exit 1 if any
#   clayos-host-privilege-rule.sh --allowances            "<file> <reason>" per per-file allowance
exec python3 -I "$(dirname "$(readlink -f "$0")")/clayos-host-privilege-rule.py" "$@"
