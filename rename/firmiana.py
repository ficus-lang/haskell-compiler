"""firmiana.py ROOT [--apply] [-v]: the rules of rename/firmiana.sh (RENAME-F, Ficus to Firmiana).

The language is Firmiana; the command is `fmn` (INTEG-37b): where `ficus` stands alone in lower case, rename/command.py
decides which of the two it becomes.

Deterministic: the same tree always gives the same result, which the conversion of open branches needs (docs/notes/RENAME-F.md).
A second run on the result changes nothing.
"""
import collections
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))     # firmiana.sh runs this with -I
import command                                                     # noqa: E402  (`ficus` alone: `fmn` or `firmiana`)

# not rewritten: the rename scripts and the note about this rename
# firmiana-tests/oldnames.py holds the old names on purpose (the identity steps build and read a compiler from before the rename)
SKIP = ("rename/", "docs/notes/RENAME-F.md", "firmiana-tests/oldnames.py")

# ---- protected text (kept as it is, printed at the end) -------------------------------------------------------------------
# Old `ficcus` names (branch, directories, gate lock, --ficcus-cmd) need no entry: "ficc" is never rewritten (see keep()).
PROTECT = [
    # directories and repositories outside this repository
    r"ficus-planning", r"(?<![\w-])vscode-ficus[\w-]*",
    # things that exist on GitHub under the old name, and commits of the past
    r"ficus-lang/linear-algebra@[0-9a-f]+", r"ficus-git-install-test",
    # git branch names
    r"feat/repl-fic",
    # a pair of the branch and its remote (before the remote alone, which would hide it), a range up to a branch
    r'(?<=\(")ficus(?=", "origin/ficus")', r"(?<==)ficus(?=\.\.\.)", r"(?<=On )ficus(?= \(after)",
    r"origin/ficus(?![-\w./])",
    r"(?<![\w./-])ficus(?=`?\s+\(?`?(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}\b)",     # `ficus` 1a2b3c4: the branch at a commit
    r"merge[ -]base[^.;:\n]{0,40}? with `?ficus(?![-\w./])",
    r"(?:(?<=into )|(?<=into `)|(?<=onto )|(?<=onto `)|(?<=emptied on ))ficus(?![-\w./])",
    r"(?<=since )ficus(?= has)", r"(?<=that )ficus(?= does not hold)", r"(?<=from )ficus(?= to commit)",
    r'(?<=BRANCH", ")ficus(?=")', r'(?<="-b", ")ficus(?=")', r'(?<="integ", ")ficus(?=")', r"(?<=, default )ficus(?=\))",
    r'ancestor\(wt, c, "ficus"\)', r'(?<="--old-map", default=")ficus(?=")',
    # the branch as notes write it (not where a command follows: "from `ficus install`")
    r"(?:(?<=\bfrom )|(?<=\bfrom `)|(?<=\bon )|(?<=\bon `)|(?<=\bOn )|(?<=\bbase )|(?<=\bbase `)|(?<=Base: )|(?<=Base: `)"
    r"|(?<=\bbranch )|(?<=\bbranch `)|(?<=\bgit merge )|(?<=\bmerge of )|(?<=\bcode of )|(?<=\bsince ))"
    r"ficus(?![-\w/])(?!\.\w)(?!`? +" + command.SUB + r"\b)",
    r"ficus(?=`? head\b)", r"`ficus`(?= branch\b)", r"ficus(?=`? does not hold)", r"(?<=map \(`)ficus", r"ficus(?=\.\.\.)",
    r"(?<=HEAD with )ficus(?![-\w/])", r"(?<=HEAD\) with )ficus(?![-\w/])", r"(?<=Sync with )ficus(?![-\w/])",
    r"(?<=HEAD )ficus(?![-\w./])",
    # history: what R1 did
    r"Ficcus (?:to|->|→) Ficus",
    # a regular expression that reads both names (FIXUPS writes it)
    r"Fic\(\?:c\)\?us",
]
PROTECT_RE = [re.compile(p) for p in PROTECT]

# English words with "fic": (what stands before "fic" in the same word, what follows it)
ENGLISH = [
    ("speci", ""), ("ef", "i"), ("traf", ""), ("of", "[ei]"), ("signi", "a"), ("certi", ""), ("modi", "a"), ("classi", ""),
    ("uni", "a"), ("noti", "a"), ("scienti", ""), ("suf", "[ei]"), ("dif", "ul"), ("de", "it"), ("justi", ""),
    ("indemni", ""), ("veri", "a"), ("quali", "a"), ("simpli", "[ae]"), ("magni", ""), ("terri", ""), ("horri", ""),
    ("proli", ""), ("arti", "i"), ("bene", "i"), ("super", "i"), ("sacri", ""), ("paci", ""),
]
# whole words with their own new name, before the rules: the magic of a .gui file's trailer is 8 bytes at a fixed offset
WHOLE = [("FICUSGUI", "FIRMIGUI")]
FIC = re.compile(r"fic|Fic|FIC")
NEW = {"fic": "fmn", "Fic": "Fmn", "FIC": "FMN"}
WORD = re.compile(r"[A-Za-z0-9_]+")


def keep(line, start, end):
    """why the "fic" at line[start:end] is not the language's short prefix, or None when it is"""
    s, after, before = line[start:end], line[end:], line[:start]
    c = after[:1]
    if c and c in ("cC" if s == "FIC" else "c") and (after[1:3] == "us" or not after[1:2].islower()):
        return "old name"                     # ficc, Ficcus (but fic_case.h as ficcase is renamed)
    if (s == "fic" and before.endswith("elm")) or (s == "FIC" and before.endswith("ELM")):
        return "binary name"                  # bin/elmficNN
    if s == "FIC" and after.startswith("LONE"):
        return "ioctl FICLONE"
    if s == "fic" and before.endswith("f") and after.startswith("-"):
        return "FFI slice c (ffic-...)"
    if s == "fic" and after.startswith(("tion", "titi")):
        return "English"
    if s != "Fic":
        run = re.search(r"[A-Z]*$" if s == "FIC" else r"[A-Z]?[a-z]*$", before).group().lower()
        rest = after.lower()
        for stem, follow in ENGLISH:
            if run.endswith(stem) and re.match(follow, rest):
                return "English"
    return None


class Stats:
    def __init__(self):
        self.protected = collections.Counter()
        self.words = collections.Counter()     # (word, decision) -> count
        self.shifted = []                      # (file, line) of layout re-alignment
        self.headers = 0
        self.commands = 0                      # `ficus` -> `fmn`
        self.kept = []                         # (reason, path, line, text): a standalone old name that became `firmiana`
        self.warnings = []


def sub(text, stats=None):
    """one line or one path component"""
    if not re.search("fic", text, re.I):
        return text
    for o, n in WHOLE:
        text = text.replace(o, n)
    kept = []

    def mask(m):
        kept.append(m.group())
        return "\x01%d\x02" % (len(kept) - 1)

    out = text
    for rx in PROTECT_RE:
        out = rx.sub(mask, out)
    if stats:
        stats.protected.update(kept)
        for w in WORD.findall(out):
            for m in FIC.finditer(w):
                if w[m.start():m.start() + 5].lower() == "ficus":
                    continue
                why = keep(w, m.start(), m.end())
                stats.words[(w, why or "renamed")] += 1
    out = out.replace("FICUS", "FIRMIANA").replace("Ficus", "Firmiana").replace("ficus", "firmiana")
    out = FIC.sub(lambda m: m.group() if keep(m.string, m.start(), m.end()) else NEW[m.group()], out)
    return re.sub("\x01(\\d+)\x02", lambda m: kept[int(m.group(1))], out)


# ---- layout: a name that grows before `do x`, `let x`, `where x`, `of x` moves the column of the block --------------------
LAYOUT = re.compile(r"(?<![\w.'])(?:do|let|where|of)(?![\w'])[ \t]+(?=[^ \t\n])")
STRING = re.compile(r'"(?:[^"\\]|\\.)*"')
HEADER = re.compile(r"^-- [A-Z0-9 ?!'`.,:()/]+? (-{4,})")


def indent(line):
    return len(line) - len(line.lstrip(" "))


def rewrite(path, text, stats):
    old = text.split("\n")
    commands, kept = command.plan(path, text, PROTECT_RE, stats.warnings)     # where the old name is the command `fmn`
    stats.commands += sum(map(len, commands.values()))
    stats.kept += [(why, path, i + 1, old[i], col) for why, i, col in kept]
    new = [sub(command.apply(l, commands.get(i)), stats) for i, l in enumerate(old)]
    for i, (a, b) in enumerate(zip(old, new)):
        grown = len(b) - len(a)
        h = HEADER.match(b) if grown > 0 else None
        h = h or (HEADER.match(b) if grown < 0 else None)
        if h and len(h.group(1)) - grown >= 4:     # Elm pads report headers to 80 columns (`fmn` is shorter than the old name)
            new[i] = b[:h.start(1)] + "-" * (len(h.group(1)) - grown) + b[h.end(1):]
            stats.headers += 1
    if path.endswith((".hs", ".fic", ".elm")):
        for i, (a, b) in enumerate(zip(old, new)):
            if a == b or a.lstrip().startswith("--"):
                continue
            blank = STRING.sub(lambda m: '"' + "x" * (len(m.group()) - 2) + '"', a)
            blank = blank.split("--")[0]
            for m in LAYOUT.finditer(blank):
                col = m.end()
                delta = len(sub(command.apply(a[:col], commands.get(i)))) - col
                if delta == 0 or a[col:].startswith(("--", "{")):
                    continue
                block = []
                for j in range(i + 1, len(old)):
                    s = old[j].strip()
                    if not s or s.startswith("--"):
                        continue
                    if indent(old[j]) < col:
                        break
                    block.append(j)
                if delta < 0 and any(indent(new[j]) < -delta for j in block):
                    stats.warnings.append("%s:%d: a layout block cannot move left" % (path, i + 1))
                    continue
                for j in block:
                    new[j] = " " * delta + new[j] if delta > 0 else new[j][-delta:]
                if block:
                    stats.shifted.append((path, i + 1))
    return "\n".join(new)


# Fixed places that the word rules cannot see, applied to the old text before them: (old path, old text, new text).
# A length of the old name written as a number, and the short prefix spelled one character at a time.
GUARD = "compiler/src/Ficus/Mono/CGen/LiteralGuard.hs"
FIXUPS = [
    # the comment that starts a program's C text: the identity steps cut the runtime there, in the C of either compiler
    ("ficus-tests/runtime_cut.py", "the Fic(?:c)?us compiler", "the (?:Firmiana|Fic(?:c)?us) compiler"),
    ("ficus-tests/bigint/bench/bench.py", "impl[6:]", "impl[9:]"),
    # idref.py looks for the executable by its name (INTEG-37b: the command is `fmn`): quoted, so the rules would not see it
    ("ficus-tests/idref.py", r'return "ficus" if "\nexecutable ficus"', r'return "fmn" if "\nexecutable fmn"'),
    ("ficus-tests/idref.py", 'os.path.join(root(), base, "ficus")', 'os.path.join(root(), base, "fmn")'),
    ("ficus-tests/idref.py", 'os.path.join(r, c, "ficus")', 'os.path.join(r, c, "fmn")'),
    ("scripts/static-relink-kit.pl", "{/ficus-tmp}", "{/fmn-tmp}"),
    # a quoted "ficus:" is a namespace to the rules; here it is the program's prefix on a message
    ("ficus-tests/t5/windkitfix1.c", 'strstr(t, "ficus:")', 'strstr(t, "fmn:")'),
    (GUARD, r'"f" : "i" : "c" : "_" : rest -> go ("_" : "c" : "i\" \"" : "f" : acc) rest',
            r'"f" : "m" : "n" : "_" : rest -> go ("_" : "n" : "m\" \"" : "f" : acc) rest'),
    (GUARD, r'"F" : "I" : "C" : "_" : rest -> go ("_" : "C" : "I\" \"" : "F" : acc) rest',
            r'"F" : "M" : "N" : "_" : rest -> go ("_" : "N" : "M\" \"" : "F" : acc) rest'),
    (GUARD, '("fi" "c_..."), which C joins', '("fm" "n_..."), which C joins'),
    (GUARD, "split comes after `i` or `I`", "split comes after `m` or `M`"),
    # gui-host (rename/outside.sh): lengths and offsets of names that grow by 3, written as numbers
    ("src/chan.c", '"ficus://app/ipc?", 16)', '"ficus://app/ipc?", 19)'),
    ("src/chan.c", "uri + 16,", "uri + 19,"),
    ("src/host_gtk.c", r'"\001ficus:", 7)', r'"\001ficus:", 10)'),
    ("src/host_gtk.c", "chan_prompt(m + 7,", "chan_prompt(m + 10,"),
    ("src/host_gtk.c", "chan_pull(uri + 17,", "chan_pull(uri + 20,"),
    ("src/host_mac.swift", r'"\u{1}ficus:", 7)', r'"\u{1}ficus:", 10)'),
    ("src/host_mac.swift", "chan_prompt(message.p + 7,", "chan_prompt(message.p + 10,"),
    ("src/host_mac.swift", '"ficus://app/pull?", 17)', '"ficus://app/pull?", 20)'),
    ("src/host_mac.swift", "chan_pull(uri.p + 17,", "chan_pull(uri.p + 20,"),
    ("src/host_w32.c", '"ficus://app/pull?", 17) == 0) chan_pull(uri + 17,', '"ficus://app/pull?", 20) == 0) chan_pull(uri + 20,'),
    ("src/host_w32.c", r'"\001ficus:", 7)', r'"\001ficus:", 10)'),
    ("src/host_w32.c", "chan_prompt(m + 7,", "chan_prompt(m + 10,"),
    ("spike/w0/w0.c", 'L"ficus://app/ipc", 15)', 'L"ficus://app/ipc", 18)'),
    ("ficus-tools/t5/src/T5/Embedded.hs", """'f' : 'i' : 'c' : '_' : cs -> "fic" ++""", """'f' : 'm' : 'n' : '_' : cs -> "fmn" ++"""),
    # CS-2: the generator's names `fic_x12` are known by the bytes `f` (102) and `i` (105)
    ("compiler/src/Ficus/Mono/CGen/Items.hs", "next == 105", "next == 109"),
]
# a letter-by-letter or byte-value spelling of the prefix that is left after the rules: a new one, to be added to FIXUPS
SPELLED = re.compile(r"""(["'])f\\1\\s*(?:::?|,)\\s*(["'])i\\2\\s*(?:::?|,)\\s*(["'])c\\3""", re.I)
# the same by byte values: `f` (102) on a line that compares with `i` (105)
SPELLED_BYTES = re.compile(r"(?:==|/=)\s*105\b")

def git(root, *args):
    return subprocess.run(["git", "-C", root] + list(args), check=True, capture_output=True).stdout.decode("utf-8", "surrogateescape")


def new_path(path):
    return "/".join(sub(c) for c in path.split("/"))


def main():
    root = sys.argv[1]
    apply = "--apply" in sys.argv[2:]
    verbose = "-v" in sys.argv[2:]
    quiet = "--other-repo" in sys.argv[2:]         # rename/outside.sh: another repository, not the compiler's
    bad = [a for a in sys.argv[2:] if a not in ("--apply", "-v", "--other-repo")]
    if bad:
        sys.exit("usage: firmiana.sh [--apply] [-v]")
    if apply and git(root, "status", "--porcelain", "--untracked-files=no"):
        sys.exit("tracked files changed: commit or stash first")

    entries = []                                   # (mode, path)
    for rec in git(root, "ls-files", "-s", "-z").split("\0"):
        if rec:
            meta, path = rec.split("\t", 1)
            entries.append((meta.split()[0], path))
    todo = [(m, p) for m, p in entries if not p.startswith(SKIP)]

    # ---- paths ----
    moves = {}                                     # old prefix (file or directory) whose last part changes -> new name
    targets = collections.Counter()
    for _, p in entries:
        if p.startswith(SKIP):
            targets[p] += 1
            continue
        targets[new_path(p)] += 1
        parts = p.split("/")
        for i, c in enumerate(parts):
            n = sub(c)
            if n != c:
                moves["/".join(parts[:i + 1])] = n
    clash = [t for t, n in targets.items() if n > 1]
    if clash:
        sys.exit("two files get the same name: " + " ".join(clash[:10]))
    moved_files = sum(1 for _, p in todo if new_path(p) != p)
    print("== paths: %d tracked files change path, %d names are moved" % (moved_files, len(moves)))
    shown = sorted(moves) if verbose else sorted(m for m in moves if "/" not in m or os.path.isdir(os.path.join(root, m)))[:40]
    for m in shown:
        print("  %s -> %s" % (m, moves[m]))

    # ---- contents ----
    stats = Stats()
    changed = []                                   # (path, lines changed)
    links = []
    writes = {}
    missed, spelled = [], []
    for mode, p in todo:
        full = os.path.join(root, p)
        if mode == "120000":
            t = os.readlink(full)
            n = "/".join(sub(c) for c in t.split("/"))
            if n != t:
                links.append((p, t, n))
            continue
        if mode == "160000" or not os.path.isfile(full):
            continue
        with open(full, "rb") as f:
            raw = f.read()
        if b"\0" in raw[:8000]:
            continue
        text = raw.decode("latin-1")               # the rules touch ASCII only: every other byte is kept
        fixes = [(o, n) for q, o, n in FIXUPS if q == p]
        if not fixes and not re.search("fic", text, re.I):
            continue
        for o, n in fixes:
            if o in text:
                text = text.replace(o, n)
            else:
                missed.append("%s: %s" % (p, o))
        done = rewrite(p, text, stats)
        spelled += ["%s:%d" % (p, i + 1) for i, l in enumerate(done.split("\n")) if SPELLED.search(l) or ("102" in l and SPELLED_BYTES.search(l))]
        out = done.encode("latin-1")
        if out != raw:
            a, b = raw.split(b"\n"), out.split(b"\n")
            changed.append((p, sum(x != y for x, y in zip(a, b))))
            writes[p] = out

    for m in missed:
        print("== WARNING: fixup did not apply (the code changed: edit FIXUPS): " + m)
    for m in spelled:
        print("== WARNING: the old prefix spelled letter by letter (add to FIXUPS): " + m)

    expected = [p for p, _ in changed
                if re.search(r"(^|/)(expected|results)/|expect\.|\.(err|stderr|report|log|sha256|script|out)$", p)]
    print("== contents: %d files, %d lines change" % (len(changed), sum(n for _, n in changed)))
    print("== the command: %d times `ficus` alone -> `fmn`" % stats.commands)
    print("== `ficus` alone -> `firmiana`, not `fmn`: %d places (read them for missed commands)" % len(stats.kept))
    for why, n in collections.Counter(k[0] for k in stats.kept).most_common():
        print("  -- %s: %d" % (why, n))
        for w, path, line, text, at in stats.kept:
            if w == why:
                print("    %s:%d  %s" % (path, line, text[max(0, at - 45):at + 50].strip()))
    for w in stats.warnings:
        print("== WARNING: " + w)
    print("== expected outputs and recorded results whose text changes: %d%s" % (len(expected), "" if verbose else " (-v lists them)"))
    if verbose:
        for p in expected:
            print("  " + p)
    print("== report headers re-padded: %d" % stats.headers)
    print("== layout blocks re-aligned: %d" % len(stats.shifted))
    for p, n in stats.shifted:
        print("  %s:%d" % (p, n))
    for p, t, n in links:
        print("== link %s: %s -> %s" % (p, t, n))

    # ---- the other words with "fic" ----
    by = collections.defaultdict(collections.Counter)
    for (w, why), n in stats.words.items():
        by[why][w] += n
    print('== words with "fic" (Ficus itself apart):')
    for why in sorted(by):
        words = by[why]
        if why == "renamed":
            other = sorted(w for w in words if not re.match(r"_*(fic_|FIC_)|fic$", w))
            print("  renamed to fmn: %d words, %d uses; %d of them are not fic_/FIC_/fic%s"
                  % (len(words), sum(words.values()), len(other), "" if verbose else " (-v lists them)"))
            if verbose:
                print("    " + " ".join(other))
        elif why == "binary name":
            print("  kept, %s: %d words (elmfic...)" % (why, len(words)))
        else:
            print("  kept, %s: %s" % (why, " ".join("%s(%d)" % kv for kv in sorted(words.items()))))

    print("== protected occurrences (kept):")
    for t, n in stats.protected.most_common():
        print("  %6d %s" % (n, t))

    # ---- apply ----
    if apply:
        if missed or spelled:
            sys.exit("not applied: see the WARNING lines")
        # a left over under a new name (an earlier build's elm-stuff) would stop `git mv` half way
        there = [new_path(m) for m in moves if os.path.lexists(os.path.join(root, new_path(m)))]
        if there:
            sys.exit("not applied: these exist already (untracked or left over), remove them: " + " ".join(sorted(there)[:10]))
        for p, out in writes.items():
            with open(os.path.join(root, p), "wb") as f:     # keeps the mode
                f.write(out)
        for p, _, n in links:
            os.remove(os.path.join(root, p))
            os.symlink(n, os.path.join(root, p))
        for old in sorted(moves, key=lambda m: (m.count("/"), m)):     # parents first
            parent = os.path.dirname(old)
            parent = new_path(parent) if parent else ""
            src = os.path.join(parent, os.path.basename(old))
            dst = os.path.join(parent, moves[old])
            if os.path.lexists(os.path.join(root, dst)):
                sys.exit("target exists (untracked or left over): " + dst)
            git(root, "mv", src, dst)
        git(root, "add", "-u")

    if not quiet:
        print("== outside the repository: rename/outside.sh (dry run by default) converts what the gates and the compiler share")

    if apply:
        print("== applied and staged (%d entries). Commit with:\n   git commit -m 'Rename Ficus to Firmiana (rename/firmiana.sh --apply)'"
              % len(git(root, "diff", "--cached", "--name-only").split("\n")[:-1]))
    else:
        print("== dry run (--apply to act)")


if __name__ == "__main__":
    main()
