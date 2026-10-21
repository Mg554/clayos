"""CLAYOS Learn — the hub, the catalogue and the progress store.

Three things live here, and they are three different jobs:

  * :mod:`clayos_learn.progress` — the per-user progress store. A SQLite
    database under ``$XDG_DATA_HOME/clayos-learn/progress.db``, and the
    stable API that L2..L6 build on. It is documented, as a contract, in
    ``docs/learn/progress-api.md``.
  * :mod:`clayos_learn.catalog` — the catalogue of learning apps. It is
    DATA, not code: one JSON file per app under
    ``/usr/share/clayos-learn/catalog.d``. L1 ships the format, a schema
    check and the empty state; L3 fills it in.
  * :mod:`clayos_learn.hub` — the GTK 4 window the learner opens.

Nothing here talks to the network, and nothing here is shared between
users: the progress store is per user, per machine, and never leaves it.
"""

__all__ = ["__version__"]

__version__ = "3.0"
