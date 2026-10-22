"""Writing the CLAYOS Learn hub's layout dump.

The hub writes down what it measured -- its direction, the allocation of
every widget that matters, the text of every group label, what the
catalogue contained -- as JSON, and the L1 gate reads that file to check
the hub's own measurements. The writing is a separate program from the
reading, and the reading is a separate program from the hub: a check
written by the same code that produced the thing being checked is a
second opinion of the same mistake.

This module holds the writing, and it holds NOTHING ELSE, so that it can
be tested without a display, without GTK and without a session. The hub
calls it; the test calls it; the gate reads what it wrote.

THE DUMP IS PRIVATE. It carries the LEARNER's profile -- their language,
their age group and their display name -- and the progress store it
describes is 0600 in a 0700 directory. A dump that is 0644 tells every
other account on the machine what it says, so it is 0600 as well, and
the mode is set AT CREATION rather than afterwards with a chmod: a file
that exists for a moment at 0644 is readable by everyone for that
moment.
"""

from __future__ import annotations

import json
import os
from typing import Any

__all__ = ["DUMP_MODE", "write_dump_file"]

#: The mode the dump is created with. The same mode the progress store
#: uses for its database.
DUMP_MODE = 0o600


def write_dump_file(target, data: Any) -> None:
    """Write the dump to ``target``, and make it private.

    The data is written as JSON, with the keys sorted and the indentation
    of one space, so that two dumps of the same thing are the same bytes
    and a diff of two of them says something.

    The file is written to a temporary name and RENAMED into place, so a
    reader never reads half a dump: the file appears complete or not at
    all.

    The temporary file is created with ``O_CREAT | O_EXCL``, which means
    it must not exist yet. So it cannot be a symlink that another
    account planted in a world-writable directory, and it cannot be a
    leftover from a previous run with the wrong mode.
    """
    target = os.fspath(target)
    payload = json.dumps(data, ensure_ascii=False, indent=1, sort_keys=True)
    temporary = target + ".tmp"
    try:
        os.unlink(temporary)
    except OSError:
        pass
    handle = os.open(temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, DUMP_MODE)
    with os.fdopen(handle, "w", encoding="utf-8") as stream:
        stream.write(payload)
        stream.write("\n")
    os.replace(temporary, target)
