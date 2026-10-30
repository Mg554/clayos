#!/usr/bin/python3
"""The one "no host privilege" rule that C2.0 and L1.0 both call (L4 mission A3).

Usage (through clayos-host-privilege-rule.sh):
    --tree DIR      scan DIR/scripts/**/*.sh; print every violating line as
                    "path:lineno:text"; exit 1 if any, else 0; exit 2 when DIR
                    or DIR/scripts does not exist (never "clean" by accident)
    --tree DIR --raw     the same scan WITHOUT the allowance deletions
    --allowances    one line per allowance: "<file> <clause> only, as <spelling>: <reason>"

WHAT IS A CALL. Each line that is not a comment is read by a small shell lexer.
It reads whole shell WORDS (quotes, $'...', backslashes and glued halves
removed, as the shell removes them) and keeps the parts the shell would RUN:

  * a word whose value is a tool, su, chroot, eval or trap IS that word, however
    it is quoted: "X" true, 'X' true, $'X' true, X""Y and \X run the tool;
  * any other quoted text is data -- a MENTION in a message (echo "...",
    printf '...', say "...") is not a call -- UNLESS it is handed to something
    that runs it: the word before it (a `--` skipped) is `arm`, `eval`, `trap`, or a flag
    cluster holding `c` (-c, -ec, -euc, -xc) in a command that started a shell
    (bash, sh, dash, zsh, ksh, su); or it sits inside $(...) or `...`;
  * a tool word right after "," or "=" is a value (--include=apt,locales,X or
    pkgs=X), not a command;
  * the arguments of a package or account tool (apt-get, apt, dpkg,
    debootstrap, mmdebstrap, usermod, useradd, adduser, gpasswd, groupadd) are
    names -- in THAT command only: the line is cut at ; && || | & ( and $(,
    and every other command on it is read in full.

THE MENTION POLICY. A quoted mention is data (above). An UNQUOTED tool word in
an argument list -- `echo X the image first` -- is FLAGGED: without a full
shell parser the rule cannot tell it from a call, so it errs towards the alarm.
Messages in this tree are quoted; quote a new one too.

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
  * a per-file allowance: the file's PATH under scripts/ (a same-named file
    elsewhere gets nothing), ONE clause, and ONE spelling of it. The spelling
    is masked out of the line and the line is matched again: anything else
    on it -- the same tool with another target, another tool -- still fails.
"""

import os
import re
import sys

TOOLS = ("sudo", "doas", "pkexec", "losetup", "kpartx", "mount", "umount")
TOOL_WORD = re.compile(r"(^|[^A-Za-z0-9_.-])(" + "|".join(TOOLS) + r")(\s|$)")
SU_CALL = re.compile(r"(^|[;|&(]|\$\()\s*su\s")
CHROOT_CALL = re.compile(r"(^|[^A-Za-z0-9_.-])chroot\s+\S")
CHROOT_CLAYOS = re.compile(r"chroot\s+[\"']?/clayos(/|[\"']|\s|$)")
RUNNER_WORDS = ("arm", "eval", "trap")
RUNNER_FLAG = re.compile(r"-[A-Za-z]*c[A-Za-z]*")
RUN_SHELLS = ("bash", "sh", "dash", "zsh", "ksh", "su")
CALL_WORDS = TOOLS + ("su", "chroot") + RUNNER_WORDS
DATA_COMMANDS = ("apt-get", "apt", "dpkg", "debootstrap", "mmdebstrap",
                 "usermod", "useradd", "adduser", "gpasswd", "groupadd")
KEYWORDS = ("if", "then", "else", "elif", "do", "while", "until", "!", "{", "time")
SEGMENT = re.compile(r"&&|\|\||[;|&()`]")

# (path under scripts/, the one clause, its one allowed spelling in the lexed line,
#  that spelling for people, the reason). Only these delete.
NOT_WORD = r"(?<![A-Za-z0-9_.-])"
ALLOWANCES = (
    ("clayos-c2-divert-check.sh", "chroot", NOT_WORD + r'chroot\s+"\$root"(?=\s|$)', 'chroot "$root"',
     "runs INSIDE the build container against the staged rootfs (its header says so); in_chroot() is that chroot"),
    ("c2-make-rootfs.sh", "chroot", NOT_WORD + r'chroot\s+"\$work"(?=\s|$)', 'chroot "$work"',
     "runs INSIDE the build container: it chroots into the staging tree it is building"),
    ("clayos-l2-selftest.sh", "pkexec", NOT_WORD + r"as_child\s+pkexec(?=\s)", 'as_child <one quoted argument> pkexec',
     "runs INSIDE the booted guest, as the child, to prove that pkexec REFUSES the child (L2 check)"),
)


SHELLS = ("bash", "sh", "dash", "zsh", "ssh")
HEREDOC = re.compile(r"<<(-?)[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")
WORD_END = " \t\n;|&()`"


def lex(text):
    """The file TEXT as [(code, mode)], one per line: what the shell would RUN.

    mode "code": words read as the module docstring says; mode "data": the body
    of a heredoc that is NOT fed to a shell (python3 <<, cat <<) -- those lines
    keep the old command-start rule, so nothing is weaker than before.
    """
    out, cur = [], []
    modes = []
    i, n = 0, len(text)
    state = {"last": "", "seg": [], "cont": False}
    heredocs = []

    def newline():
        out.append("".join(cur))
        modes.append("code")
        cur.clear()
        if not state["cont"]:
            state["last"], state["seg"] = "", []
        state["cont"] = False

    while i < n:
        c = text[i]
        if c == "\n":
            newline()
            i += 1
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
        if c == "\\" and text.startswith("\n", i + 1):
            state["cont"] = True
            i += 1
            continue
        if c == "#" and (i == 0 or text[i - 1] in " \t\n;|&("):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if c == "`":
            end = text.find("`", i + 1)
            end = n if end < 0 else end
            cur.append(" " + " ".join(t for t, _m in lex(text[i + 1:end])) + " ")
            state["last"], state["seg"] = "", []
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
        if c in " \t":
            cur.append(c)
            i += 1
            continue
        if c in ";|&()":
            cur.append(c)
            state["last"], state["seg"] = "", []
            i += 1
            continue
        i = _word(text, i, cur, state, newline)
    out.append("".join(cur))
    modes.append("code")
    return list(zip(out, modes))


def _word(text, i, cur, state, newline):
    """Read one shell word at I into CUR; return the index after it."""
    n = len(text)
    raw, value, plain, subs = [], [], [], []
    quoted = False
    while i < n:
        c = text[i]
        if c in WORD_END or (c == "<" and text.startswith("<<", i) and not text.startswith("<<<", i) and raw):
            break
        if c == "\\":
            if text.startswith("\n", i + 1):
                break
            raw.append(text[i:i + 2])
            value.append(text[i + 1:i + 2])
            plain.append(text[i + 1:i + 2])
            i += 2
            continue
        if c == "$" and text.startswith("'", i + 1):
            end = _closing(text, i + 1)
            raw.append(text[i:end + 1])
            value.append(re.sub(r"\\(.)", r"\1", text[i + 2:end]))
            quoted = True
            i = end + 1
            continue
        if c in "'\"":
            end = _closing(text, i)
            body = text[i + 1:end]
            raw.append(text[i:end + 1])
            value.append(body)
            if c == '"':
                subs.extend(_substitutions(body))
            quoted = True
            i = end + 1
            continue
        raw.append(c)
        value.append(c)
        plain.append(c)
        i += 1
    word_raw, v = "".join(raw), "".join(value)
    last, seg = state["last"], state["seg"]
    if os.path.basename(v) in CALL_WORDS:
        cur.append(v)
    elif not quoted:
        cur.append(word_raw)
    elif last == "chroot":
        cur.append(word_raw.replace("\n", " "))
    elif last in RUNNER_WORDS or (RUNNER_FLAG.fullmatch(last)
                                  and any(os.path.basename(w) in RUN_SHELLS for w in seg)):
        cur.append(" " + " ".join(t for t, _m in lex(v)) + " ")
    else:
        cur.append("".join(plain) + " " + " ".join(" ".join(t for t, _m in lex(s_)) for s_ in subs) + " ")
    # `--` ends the options and is not the word before the code: trap -- 'X', eval -- 'X'
    # and bash -c -- 'X' still run X.
    if v != "--":
        state["last"] = v
    state["seg"] = seg + [v]
    for _ in range(word_raw.count("\n")):
        newline()
        state["last"], state["seg"] = v, seg + [v]
    return i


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
    for seg in SEGMENT.split(code):
        words = seg.split()
        k = 0
        while k < len(words) and (words[k] in KEYWORDS or re.match(r"[A-Za-z_][A-Za-z0-9_]*=", words[k])):
            k += 1
        if k < len(words) and os.path.basename(words[k]) in DATA_COMMANDS:
            continue
        for m in TOOL_WORD.finditer(seg):
            if not (m.start(2) > 0 and seg[m.start(2) - 1] in ",="):
                hit.add(m.group(2))
    if SU_CALL.search(code):
        hit.add("su")
    if CHROOT_CALL.search(CHROOT_CLAYOS.sub(" ", code)):
        hit.add("chroot")
    elif CHROOT_CALL.search(code):
        hit.add("chroot-clayos")
    return hit


def scan(tree, raw):
    hits = []
    root = os.path.join(tree, "scripts")
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            if not name.endswith(".sh"):
                continue
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, root)
            mine = [(clause, re.compile(spelling)) for f, clause, spelling, _h, _r in ALLOWANCES if f == rel]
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
                match = clauses if mode == "code" else data_clauses
                subject = code if mode == "code" else text
                found = match(subject)
                if not raw:
                    found.discard("chroot-clayos")
                    for clause, spelling in mine:
                        if clause in found and clause not in match(spelling.sub(" ", subject)):
                            found.discard(clause)
                if found:
                    hits.append("%s:%d:%s" % (path, number, text))
    return hits


def main(argv):
    if argv[:1] == ["--allowances"]:
        for name, clause, _spelling, human, reason in ALLOWANCES:
            print("%s %s only, as %s: %s" % (name, clause, human, reason))
        return 0
    if len(argv) < 2 or argv[0] != "--tree":
        sys.stderr.write("usage: --tree DIR [--raw] | --allowances\n")
        return 2
    if not os.path.isdir(os.path.join(argv[1], "scripts")):
        sys.stderr.write("no scripts/ directory under %s: nothing can be checked\n" % argv[1])
        return 2
    hits = scan(argv[1], "--raw" in argv[2:])
    for line in hits:
        print(line)
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
