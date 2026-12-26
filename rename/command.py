"""command.py -- INTEG-37b: the command is `fmn`, the language is Firmiana (decided by the user). Where the old name `ficus`
stands in lower case, this says which of the two it becomes. rename/firmiana.py calls plan() once for every file it converts.

`fmn` is the rule: a `ficus` in a message, help text, note, shell line or comment names the command. It stays `firmiana`
where it is part of a longer name (firmiana-tests, firmiana.json), a name in code, a string that is not plainly a command
(the elm.json key "firmiana", a language label), a directory (share/firmiana), a package author or a namespace. Those
that stand alone are listed by the dry run, with the reason. The branch name `ficus` is protected before any of this
(firmiana.py, PROTECT)."""
import io, re, tokenize

ALONE = re.compile(r"(?<![A-Za-z0-9_])ficus(?![A-Za-z0-9_])")
NEW = "fmn"
SUB = r"(?:make|run|init|install|repl|reactor|publish|bump|diff|lsp|playground|gui|format|test|version|help|--version|--help)"

# a quoted "ficus" is a command only in these places: (what stands before the opening quote, what follows the closing one)
QUOTED_COMMAND = [
    (r"""(["'])bin\1,\s*$""", r""),                                   # a path: "bin", "ficus"
    (r"", r"""^\s*,\s*(["'])""" + SUB + r"""\1"""),                   # an argument list: "ficus", "make"
    (r"""xeName\s*=\s*$""", r""),                                     # Dist.exeName
    (r"""(?:basename\(.*\)|a\.ref\))\s*[!=]=\s*$""", r""),           # the file name of a binary
    (r"""(?:which|spawn|spawnSync|execFile|execFileSync|proc)\(\s*$""", r""),
    (r"""\bargs\s*=\s*\[\s*$""", r""),                                   # argv[0] of the compiler as a WASI program
]

# why a standalone `ficus` keeps the language's name; None: not listed (part of a longer name)
COMPOUND = "part of a longer name"
FILE = "a file, setting or import module"
PROTOCOL = "the GUI host's URL scheme, message handler or channel"
# what follows the name where it is that of the scheme or of the message handler, not of the command
PROTOCOL_AFTER = r"`? (?:handler|scheme|registered)\b|`? with `?ICore|`? \(the gui\.json services|\|ficusipc\) handler"


def why_kept(line, s, e, code):
    """the reason line[s:e] stays the language's name, or None when it is the command"""
    before, after = line[:s], line[e:]
    if after.startswith("-tmp") and before.endswith("/"): return None       # cabal's build directory is named after the executable
    if before.endswith("-") or after.startswith("-"): return COMPOUND
    if re.match(r"\.(?:exe|Oz\.wasm|wasm)\b", after): return None          # the executable's own file names
    if before.endswith("::") or "ficusipc" in line or re.match(PROTOCOL_AFTER, after): return PROTOCOL
    if before.endswith("to `") and after.startswith("` and "): return PROTOCOL
    if re.search(r'L"\\x01" L"$', before): return PROTOCOL
    if before.endswith("."): return "after a dot (the home directory, an attribute, a setting)"
    if re.match(r"\.[A-Za-z_]", after): return FILE
    if re.search(r"(?:\\001|\\u\{1\})$", before): return "the GUI host's channel prefix"
    if re.search(r"""\bexe:$""", before): return None                       # cabal's target
    if re.match(r""":(?:[A-Za-z@/]|["'`])""", after): return "a namespace or URL scheme"
    if re.search(r"(?:share|cache|opt|APPDATA%)(?:/|\\{1,2})$", before): return "a directory (share/, a cache, the home folder)"
    if code: return "a name in code"
    if re.match(r" (?:object|key|member)\b", after): return "the elm.json key, in prose"
    if re.search(r"(?:language id|document selector|`kind` is|has as) `$", before) or re.match(r"` line\b", after):
        return "the language's id or kind"
    m = re.search(r"""\\*["']$""", before)                                    # a quote, escaped or not: \"ficus\"
    q = m.group() if m else ""
    if q and after.startswith(q):
        head, tail = before[:-len(q)], after[len(q):]
        for pre, post in QUOTED_COMMAND:
            if re.search(pre, head) and re.search(post, tail): return None
        if re.search(r"\belse\s+$", head) and "ficus.exe" in line: return None
        return "a quoted string (the elm.json key, a language label)"
    if after.startswith("/"):
        return None if re.search(r"(?:\bx|\bbuild)/$", before) else "a directory or a package author"
    if after.startswith((", c, rust", "/haskell")): return "a language label"
    return None


# ---- which occurrences are names in code (not in a string or a comment) ----------------------------------------------------

def _python(text):
    found = set()
    try:
        for t in tokenize.generate_tokens(io.StringIO(text).readline):
            if t.type == tokenize.NAME and t.string == "ficus":
                found.add((t.start[0] - 1, t.start[1]))
    except (tokenize.TokenError, SyntaxError, IndentationError):
        return None
    return found


def _skip_quoted(text, i, q):
    n = len(text); i += 1
    while i < n and text[i] != q and (text[i] != "\n" or q == "`"):
        i += 2 if text[i] == "\\" else 1
    return i + 1


def _code_spans(text, haskell, script):
    """[(start, end)] of text that is neither a string nor a comment: Haskell, or the C family (script: JavaScript)"""
    n, i, start, spans, braces = len(text), 0, 0, [], []

    def cut(a, b):
        nonlocal start
        if a > start: spans.append((start, a))
        start = b

    while i < n:
        c, two = text[i], text[i:i + 2]
        if haskell and two == "{-":
            depth, j = 1, i + 2
            while j < n and depth:
                if text[j:j + 2] == "{-": depth, j = depth + 1, j + 2
                elif text[j:j + 2] == "-}": depth, j = depth - 1, j + 2
                else: j += 1
        elif (haskell and re.match(r"--+(?![!#$%&*+./<=>?@\\^|~:-])", text[i:i + 80])) or (not haskell and two == "//"):
            j = text.find("\n", i); j = n if j < 0 else j
        elif not haskell and two == "/*":
            j = text.find("*/", i + 2); j = n if j < 0 else j + 2
        elif c == '"' or (not haskell and c == "'"):
            j = _skip_quoted(text, i, c)
        elif haskell and c == "'" and not (i and (text[i - 1].isalnum() or text[i - 1] in "_'")):
            m = re.match(r"'(?:\\[^'\n]+|\\'|[^\\'\n])'", text[i:i + 12])
            j = i + len(m.group()) if m else i + 1
            if not m: i = j; continue
        elif script and (c == "`" or (c == "}" and braces and braces[-1] == 0)):
            if c == "}": braces.pop()
            j = i + 1
            while j < n and text[j] != "`" and text[j:j + 2] != "${":
                j += 2 if text[j] == "\\" else 1
            if text[j:j + 2] == "${": braces.append(0); j += 2
            else: j += 1
        elif script and c == "/" and re.search(r"(?:^|[(,=:\[!&|?{};+]|\breturn)\s*$", text[max(0, i - 40):i]):
            j = _skip_quoted(text, i, "/")
        else:
            if braces and c in "{}": braces[-1] += 1 if c == "{" else -1
            i += 1
            continue
        cut(i, j); i = j
    cut(n, n)
    return spans


def code_places(path, text, warnings):
    """{(line, column)} of the standalone `ficus` that are names in code"""
    if path.endswith(".py") or text.startswith("#!/usr/bin/env python"):
        found = _python(text)
        if found is None:
            warnings.append("%s: not tokenized as Python; every `ficus` in it is read as text" % path)
            return set()
        return found
    # .tsv: tables of Haskell expressions, keyed by names in code
    haskell, script = path.endswith((".hs", ".tsv")), path.endswith((".js", ".mjs", ".ts"))
    if not (haskell or script or path.endswith((".c", ".h"))): return set()
    spans, found, k = _code_spans(text, haskell, script), set(), 0
    for m in ALONE.finditer(text):
        while k < len(spans) and spans[k][1] <= m.start(): k += 1
        if k < len(spans) and spans[k][0] <= m.start():
            found.add((text.count("\n", 0, m.start()), m.start() - text.rfind("\n", 0, m.start()) - 1))
    return found


def plan(path, text, protect, warnings):
    """(commands, kept): commands = {line: [column]} of the `ficus` that become `fmn`; kept = [(reason, line)] of those
    that stand alone and become `firmiana`"""
    commands, kept = {}, []
    if not ALONE.search(text): return commands, kept
    code = code_places(path, text, warnings)
    for i, line in enumerate(text.split("\n")):
        found = list(ALONE.finditer(line))
        if not found: continue
        held = [m.span() for rx in protect for m in rx.finditer(line)]
        for m in found:
            s, e = m.span()
            if any(a < e and s < b for a, b in held): continue          # protected: it stays as it is
            why = why_kept(line, s, e, (i, s) in code)
            if why is None: commands.setdefault(i, []).append(s)
            elif why not in (COMPOUND, FILE): kept.append((why, i, s))
    return commands, kept


def apply(line, columns):
    """line with the `ficus` at these columns as `fmn` (columns past the end of line are ignored)"""
    for s in sorted(columns or (), reverse=True):
        if s + 5 <= len(line): line = line[:s] + NEW + line[s + 5:]
    return line
