#!/usr/bin/python3
"""The one "no host privilege" rule that C2.0 and L1.0 both call (L4 mission A3).

Usage (through clayos-host-privilege-rule.sh):
    --tree DIR      scan DIR/scripts/**/*.sh; print every violating line as
                    "path:lineno:text"; exit 1 if any, else 0
    --tree DIR --raw     the same scan WITHOUT the allowance deletions
    --allowances    one line per per-file allowance: "<file> <reason>"

WHAT IS A CALL. Each line that is not a comment is read by a small shell lexer
that keeps the parts the shell would RUN and drops the parts that are only DATA:

  * a quoted string is data (a message: echo "...", printf '...', say "...") --
    UNLESS it is handed to something that runs it: the word before it is
    `arm`, `eval` or a `-c` flag (bash -c, sh -c, su -c), or it sits inside a
    command substitution $(...) or `...`, whose text is code again;
  * a tool word right after "," or "=" is a value (--include=apt,locales,X or
    pkgs=X), not a command;
  * the arguments of a package or account tool (apt-get, apt, dpkg,
    debootstrap, mmdebstrap, usermod, useradd, adduser, gpasswd, groupadd) are
    names, not commands.

What remains is matched by three clauses:
  1. the privilege tools (sudo doas pkexec losetup kpartx mount umount) as a
     WORD: not preceded by a letter, digit, "_", "." or "-", so /usr/bin/X,
     env X, command X, exec X, x=1 X, if X, ! X and (X) are all caught;
  2. `su` stays anchored at a command start (line start, ; | & ( or $( ), as
     before: it is too short to be a word rule;
  3. chroot as a word with ANY target: /, "/x", "$ROOT", ${root}, ../etc.

ALLOWANCES ONLY DELETE. A line is first matched; an allowance then removes
it, and --raw shows it still matched:
  * a chroot whose target is /clayos (the build container's bind mount);
  * a per-file allowance: a file AND the one tool it may use there, with the
    reason (listed by --allowances).
"""

import os
import re
import sys

TOOLS = ("sudo", "doas", "pkexec", "losetup", "kpartx", "mount", "umount")
TOOL_WORD = re.compile(r"(^|[^A-Za-z0-9_.-])(" + "|".join(TOOLS) + r")(\s|$)")
SU_CALL = re.compile(r"(^|[;|&(]|\$\()\s*su\s")
CHROOT_CALL = re.compile(r"(^|[^A-Za-z0-9_.-])chroot\s+\S")
CHROOT_CLAYOS = re.compile(r"chroot\s+[\"']?/clayos(/|[\"']|\s|$)")
RUNNERS = ("arm", "eval", "-c")
DATA_COMMANDS = ("apt-get", "apt", "dpkg", "debootstrap", "mmdebstrap",
                 "usermod", "useradd", "adduser", "gpasswd", "groupadd")

# (file, the one clause it may match there, the reason). Only these delete.
ALLOWANCES = (
    ("clayos-c2-divert-check.sh", "chroot",
     "runs INSIDE the build container against the staged rootfs (its header says so); in_chroot() is that chroot"),
    ("c2-make-rootfs.sh", "chroot",
     "runs INSIDE the build container: it chroots into the staging tree it is building"),
    ("clayos-l2-selftest.sh", "pkexec",
     "runs INSIDE the booted guest, as the child, to prove that pkexec REFUSES the child (L2 check)"),
)


SHELLS = ("bash", "sh", "dash", "zsh", "ssh")
HEREDOC = re.compile(r"<<(-?)[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")


def lex(text):
    """The file TEXT as [(code, mode)], one per line: what the shell would RUN.

    mode "code": quoted data dropped as the module docstring says; mode "data":
    the body of a heredoc that is NOT fed to a shell (python3 <<, cat <<) --
    those lines keep the old command-start rule, so nothing is weaker than before.
    """
    out, cur = [], []
    modes = []
    i, n = 0, len(text)
    last_word = ""
    heredocs = []

    def newline():
        out.append("".join(cur))
        modes.append("code")
        cur.clear()

    while i < n:
        c = text[i]
        if c == "\n":
            newline()
            i += 1
            last_word = ""
            for strip, delim, is_shell in heredocs:
                while i < n:
                    j = text.find("\n", i)
                    j = n if j < 0 else j
                    body = text[i:j]
                    i = j + 1
                    if (body.lstrip("\t") if strip else body) == delim:
                        out.append("")
                        modes.append("code")
                        break
                    out.append(body)
                    modes.append("code" if is_shell else "data")
            heredocs = []
            continue
        if c == "\\" and i + 1 < n:
            if text[i + 1] != "\n":
                cur.append(text[i:i + 2])
                i += 2
            else:
                i += 1
            continue
        if c == "#" and (i == 0 or text[i - 1] in " \t\n;|&("):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if c in "'\"":
            end = _closing(text, i)
            body = text[i + 1:end]
            if last_word in RUNNERS or last_word == "chroot":
                cur.append(c + body.replace("\n", " ") + c)
            elif c == '"':
                cur.append(" " + " ".join(" ".join(t for t, _m in lex(s_)) for s_ in _substitutions(body)) + " ")
            else:
                cur.append(" ")
            for _ in range(body.count("\n")):
                newline()
            i = end + 1
            last_word = ""
            continue
        if c == "`":
            end = text.find("`", i + 1)
            end = n if end < 0 else end
            cur.append(" " + " ".join(t for t, _m in lex(text[i + 1:end])) + " ")
            i = end + 1
            continue
        m = HEREDOC.match(text, i) if c == "<" and not text.startswith("<<<", i) else None
        if m:
            line_start = "".join(cur).split()
            first = os.path.basename(line_start[0]) if line_start else ""
            heredocs.append((m.group(1) == "-", m.group(3), first in SHELLS))
            cur.append(m.group(0))
            i = m.end()
            continue
        if c.isspace() or c in ";|&()":
            cur.append(c)
            i += 1
            continue
        m = re.match(r"[^\s'\"`;|&()]+", text[i:i + 512])
        word = m.group(0) if m else c
        cur.append(word)
        last_word = word
        i += len(word)
    out.append("".join(cur))
    modes.append("code")
    return list(zip(out, modes))


def _closing(text, start):
    """The index of the quote that closes the one at START (or the text end)."""
    q = text[start]
    i = start + 1
    while i < len(text):
        if q == '"' and text[i] == "\\":
            i += 2
            continue
        if q == '"' and text.startswith("$(", i):
            i = _paren_end(text, i + 2)
            continue
        if text[i] == q:
            return i
        i += 1
    return len(text)


def _paren_end(text, i):
    depth = 1
    while i < len(text) and depth:
        depth += {"(": 1, ")": -1}.get(text[i], 0)
        i += 1
    return i


def _substitutions(body):
    """The $( ... ) parts of a double-quoted string."""
    found, i = [], 0
    while True:
        i = body.find("$(", i)
        if i < 0:
            return found
        end = _paren_end(body, i + 2)
        found.append(body[i + 2:end - 1])
        i = end


OLD_TOOL_CALL = re.compile(r"(^|[;|&()]|\$\()\s*(" + "|".join(TOOLS) + r"|su)\s")
OLD_CHROOT_CALL = re.compile(r"(^|[^A-Za-z0-9_.-])chroot\s+[\"']?/")


def data_clauses(text):
    """The OLD command-start rule, for the body of a heredoc not fed to a shell."""
    hit = set()
    m = OLD_TOOL_CALL.search(text)
    if m:
        hit.add(m.group(2))
    if OLD_CHROOT_CALL.search(CHROOT_CLAYOS.sub(" ", text)):
        hit.add("chroot")
    elif OLD_CHROOT_CALL.search(text):
        hit.add("chroot-clayos")
    return hit


def clauses(code):
    """The clauses CODE matches: a set of 'tool' / 'su' / 'chroot' names."""
    hit = set()
    first = code.split()[0] if code.split() else ""
    if os.path.basename(first) not in DATA_COMMANDS:
        for m in TOOL_WORD.finditer(code):
            if not (m.start(2) > 0 and code[m.start(2) - 1] in ",="):
                hit.add(m.group(2))
    if SU_CALL.search(code):
        hit.add("su")
    if CHROOT_CALL.search(CHROOT_CLAYOS.sub(" ", code)):
        hit.add("chroot")
    elif CHROOT_CALL.search(code):
        hit.add("chroot-clayos")
    return hit


def scan(tree, raw):
    allowed = {}
    for name, clause, _reason in ALLOWANCES:
        allowed.setdefault(name, set()).add(clause)
    hits = []
    root = os.path.join(tree, "scripts")
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            if not name.endswith(".sh"):
                continue
            path = os.path.join(dirpath, name)
            try:
                with open(path, encoding="utf-8", errors="replace") as handle:
                    content = handle.read()
            except OSError:
                continue
            lines = content.split("\n")
            for number, (code, mode) in enumerate(lex(content), 1):
                text = lines[number - 1] if number <= len(lines) else ""
                if re.match(r"\s*#", text):
                    continue
                found = clauses(code) if mode == "code" else data_clauses(text)
                if not raw:
                    found.discard("chroot-clayos")
                    found -= allowed.get(name, set())
                if found:
                    hits.append("%s:%d:%s" % (path, number, text))
    return hits


def main(argv):
    if argv[:1] == ["--allowances"]:
        for name, clause, reason in ALLOWANCES:
            print("%s %s only: %s" % (name, clause, reason))
        return 0
    if len(argv) < 2 or argv[0] != "--tree":
        sys.stderr.write("usage: --tree DIR [--raw] | --allowances\n")
        return 2
    hits = scan(argv[1], "--raw" in argv[2:])
    for line in hits:
        print(line)
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
