"""Translations for the CLAYOS Learn hub.

English is the source language. Arabic is a translation, shipped as a
compiled catalogue in ``/usr/share/locale/ar/LC_MESSAGES/clayos-learn.mo``
and built from ``po/ar.po`` at package build time.

The Arabic must be COMPLETE: the build fails if any message is
untranslated or fuzzy, because a half-translated hub shows an English
sentence in the middle of an Arabic screen, and a child reads that as a
broken program.

Nothing here talks to the network and nothing here downloads anything.
The catalogue is a file that ships with the package.
"""

from __future__ import annotations

import gettext
import os
from typing import Optional

__all__ = ["DOMAIN", "LOCALE_DIR", "LANGUAGES", "translation"]

#: The gettext domain, which is also the name of the .mo file.
DOMAIN = "clayos-learn"

#: Where the compiled catalogues live.
LOCALE_DIR = "/usr/share/locale"

#: The languages the hub speaks.
LANGUAGES = ("en", "ar")


def translation(language: Optional[str] = None):
    """The translation for one language.

    English is the source, so English is the identity translation and no
    catalogue is needed for it. A language with no catalogue installed
    falls back to the source strings rather than failing: a hub that
    cannot open is worse than a hub that is not quite translated.
    """
    if not language or language == "en":
        return gettext.NullTranslations()
    try:
        return gettext.translation(
            DOMAIN, localedir=LOCALE_DIR, languages=[language]
        )
    except OSError:
        return gettext.NullTranslations()


def environment_language() -> str:
    """The language the environment asks for, if it names one we speak."""
    for name in ("LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"):
        value = os.environ.get(name)
        if not value:
            continue
        base = value.split(":")[0].split(".")[0].split("_")[0].lower()
        if base in LANGUAGES:
            return base
    return "en"
