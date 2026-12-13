#!/usr/bin/env python3
"""pparser.py --compiler FICUS [--t5 EXE] [--work DIR] [--files N | --all] [--changes N] [--bench ROUNDS] [--deep]
The pilot P-parser: Parse.* (and what it needs), translated and compiled by Ficus, against Haskell. Each module of the typed corpus
(corpus/pkgs-sample, corpus/apps), and each .fic file and type case of the workspace, is parsed as it is and with changes that give
errors; the whole syntax tree or the whole text of the error must be the same (pparser/ParseCases.hs has the cases' format).
run.py calls it with a few files (gate step t5); --all, --bench (time and memory) and --deep (the C stack) are run by hand."""
import argparse, collections, os, random, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
import pilots, presult

CASES = os.path.join(HERE, "pparser")
CORPUS = presult.CORPUS
TYPES = os.path.join("tests", "types", "cases")
GATE = 60          # files of each kind in the gate

MAIN = presult.MAIN.replace("ResultCases", "ParseCases")


# CHANGES: name -> function (random, bytes) -> (offset, length, new bytes), or None where the module has no such place

def at(rng, regex, text, group=0):
    """a random match; starts at a random place, so that a large module is not searched whole"""
    start = rng.randrange(len(text) + 1)
    m = re.compile(regex).search(text, start) or re.compile(regex).search(text)
    return m and m.span(group)


def line(rng, text):
    """(start, end) of a random line that is not empty, without its newline"""
    s = at(rng, rb"(?m)^.+$", text)
    return s


def replaced(regex, news, group=0):
    def f(rng, text):
        s = at(rng, regex, text, group)
        return s and (s[0], s[1] - s[0], rng.choice(news))
    return f


def inserted(news, regex=None):
    def f(rng, text):
        if regex is None: p = rng.randrange(len(text) + 1)
        else:
            s = at(rng, regex, text)
            if not s: return None
            p = s[1]
        return p, 0, rng.choice(news)
    return f


def swapped(rng, text):
    if len(text) < 2: return None
    p = rng.randrange(len(text) - 1)
    return p, 2, text[p + 1:p + 2] + text[p:p + 1]


def swapped_tokens(rng, text):
    s = at(rng, rb"(\w+|[^\w\s]+)([ ]+)(\w+|[^\w\s]+)", text)
    if not s: return None
    m = re.match(rb"(\w+|[^\w\s]+)([ ]+)(\w+|[^\w\s]+)", text[s[0]:s[1]])
    return s[0], s[1] - s[0], m.group(3) + m.group(2) + m.group(1)


def outdented(rng, text):
    s = at(rng, rb"(?m)^ +(?=\S)", text)
    return s and (s[0], rng.randint(1, s[1] - s[0]), b"")


def indented(rng, text):
    s = at(rng, rb"(?m)^ *(?=\S)", text)
    return s and (s[1], 0, b" " * rng.choice([1, 2, 3, 4, 8]))


def line_out(rng, text):
    s = line(rng, text)
    return s and (s[0], s[1] - s[0] + 1, b"")


def cut_in_token(rng, text):
    """cut off behind a character after which something must follow"""
    s = at(rng, rb"[(\[{,=|:\\\"'.]|->|\b(if|then|else|case|of|let|in|import|exposing|as|type|alias|port|module)\b", text)
    return s and (s[1], len(text) - s[1], rng.choice([b"", b" ", b"\n", b"\n\n    ", b"\n\n", b" x"]))


NUMBERS = [b"0x", b"0X1F", b"0xG", b"0x1g", b"01", b"00", b"1.", b"1.e5", b".5", b"1e", b"1e+", b"1.5e-", b"1a", b"1_000", b"1__0", b"1_", b"0b", b"0b102", b"0b11", b"0x_1", b"1.2.3", b"99999999999999999999999",
           b"0xFFFFFFFFFFFFFFFFFFFF", b"1.0e400", b"-5", b"- 5", b"1.5_5", b"1e1_0", b"0o7"]
ESCAPES = [b"\\q", b"\\u", b"\\u{", b"\\u{}", b"\\u{12}", b"\\u{zzzz}", b"\\u{110000}", b"\\u{D800}", b"\\u{DFFF}", b"\\u{0001F600}", b"\\u{1F600", b"\\u1234", b"\\x41", b"\\", b"\\0", b"\"", b"\n", b"\r", b"\\t", b"\\'", b"\\u{00e9}",
           b"\\u{10FFFF}", b"\"\"\"", b"\xf0\x9f\x98\x80", b"\\ "]
CHARS = [b"''", b"'ab'", b"'", b"'\\'", b"'\\u{D800}'", b"'\\q'", b"'\\u{41}'", b"'\\u{0041}'", b"'\n'", b"'\xf0\x9f\x98\x80'", b"'\xc3\xa9'", b"'\"'", b"'a", b"a'", b"'''"]
SURROGATE = b"'\\u{D800}'"       # a Char of Ficus cannot hold it. A build to C refuses it; to JavaScript Elm accepts it, and the translated parser makes U+FFFD of it
INVALID = [b"\xff", b"\xc3", b"\xe2\x82", b"\xf0\x9f\x98", b"\xc0\x80", b"\xc1\xbf", b"\xe0\x80\x80", b"\xed\xa0\x80", b"\xf4\x90\x80\x80", b"\xf8\x88\x80\x80\x80", b"\x80", b"\xbf", b"\xf5\x80\x80\x80", b"\xfe"]
ODD = [b"\xc2\xa0", b"\xe2\x80\x8b", b"\xef\xbb\xbf", b"\x00", b"\x0c", b"\x0b", b"\x1b", b"\x7f", b"\xc2\x85", b"\xe2\x80\xa8", b"\xe3\x80\x80", b"\xc2\xad", b"\r", b"\r\n", b"\xce\xbb", b"\xe2\x86\x92", b"\xcc\x81"]
SIGNS = [x.encode() for x in "( ) [ ] { } , = | : \\ \" ' - . -> :: .. _ ; # $ @ ? ! % & * + / < > ^ ~ ` -- {- -} {-| \"\"\" == /= && || |> <| ++ ... <- => === !== & | =: '' () [] {} @@ ** 5 a A _x x_ X.y .x X. ^^".split()]
WORDS = [x.encode() for x in "if then else case of let in import exposing as type alias port module where effect infix left right non derive extern task True False 1 x X number comparable".split()]
WORD = rb"\b(if|then|else|case|of|let|in|import|exposing|as|type|alias|port|module|where)\b"
# between declarations, at the start of a line
DECLS = [b"import List\n", b"import\n", b"import list\n", b"import List as\n", b"import List as l\n", b"import List exposing\n", b"import List exposing (\n", b"import List exposing (..\n", b"import List exposing (map,)\n", b"import List.\n",
         b"type\n", b"type T\n", b"type T =\n", b"type T = A |\n", b"type T = a\n", b"type t = A\n", b"type alias\n", b"type alias A\n", b"type alias A =\n", b"type alias a = Int\n", b"type alias A = {\n", b"type alias A = { x\n", b"type alias A = { x :\n",
         b"type alias A = { x : Int,\n", b"type alias A = { x : Int, }\n", b"type alias A = { a | }\n", b"type alias A = { a | x : Int }\n", b"type alias A = ( Int\n", b"type alias A = ( Int,\n", b"type alias A = ( Int, Int, Int, Int )\n", b"type alias A = Int ->\n",
         b"type alias A = (Int\n)\n", b"type alias A = List.\n", b"type alias A = [Int]\n", b"port x : Int\n", b"port x\n", b"port x :\n", b"port X : Int\n", b"port\n", b"port module X exposing (..)\n", b"infix left 5 (+) = add\n", b"infix right 0 (<|) = apL\n", b"infix\n", b"infix left\n",
         b"infix left 12 (+) = add\n", b"infix non 4 (==)\n", b"x : Int\n", b"x : Int\ny = 1\n", b"x = 1\nx = 2\n", b"x =\n", b"x 1 =\n", b"x ( = 1\n", b"x (a, b) = 1\n", b"x { a, } = 1\n", b"x { a } = 1\n", b"x [ a = 1\n", b"x -1 = 1\n", b"x (-1) = 1\n", b"x 1.5 = 1\n",
         b"x = if\n", b"x = if a\n", b"x = if a then\n", b"x = if a then b\n", b"x = if a then b else\n", b"x = case\n", b"x = case a\n", b"x = case a of\n", b"x = case a of\n  b\n", b"x = case a of\n  b ->\n", b"x = case a of\n  b -> 1\n   c -> 2\n", b"x = case a of\n  b -> 1\n c -> 2\n",
         b"x = case a of\n  1.5 -> 1\n", b"x = case a of\n  -1 -> 1\n", b"x = case a of\n  B.c -> 1\n", b"x = case a of\n  b :: -> 1\n", b"x = case a of\n  b as -> 1\n", b"x = case a of\n  if -> 1\n", b"x = case a of b -> 1\n", b"x = let\n", b"x = let a = 1\n", b"x = let a = 1 in\n", b"x = let in 1\n",
         b"x =\n  let\n    a : Int\n  in 1\n", b"x =\n  let\n    a : Int\n    b = 1\n  in 1\n", b"x =\n  let\n    (a, b = 1\n  in 1\n", b"x =\n  let\n    a = 1\n     b = 2\n  in 1\n", b"x =\n  let\n    a = 1\n   b = 2\n  in 1\n", b"x = \\\n", b"x = \\a\n", b"x = \\a ->\n", b"x = \\ -> 1\n", b"x = (\n", b"x = (1\n",
         b"x = (1,\n", b"x = (1, 2\n", b"x = (+\n", b"x = (+)\n", b"x = (-)\n", b"x = ( , )\n", b"x = [\n", b"x = [1\n", b"x = [1,\n", b"x = [1,]\n", b"x = [,]\n", b"x = {\n", b"x = { a\n", b"x = { a =\n", b"x = { a = 1\n", b"x = { a = 1,\n", b"x = { a = 1, }\n", b"x = { a | }\n", b"x = { a | b\n",
         b"x = { a | b = 1\n", b"x = { a | b = 1 }\n", b"x = { A = 1 }\n", b"x = { if = 1 }\n", b"x = { a : 1 }\n", b"x = 1 +\n", b"x = + 1\n", b"x = 1 + + 1\n", b"x = a.\n", b"x = a.B\n", b"x = A.\n", b"x = A.b.c\n", b"x = .\n", b"x = .A\n", b"x = a . b\n", b"x = a.b.c.\n", b"x = - 1\n", b"x = -a\n", b"x = a -1\n",
         b"x = a-1\n", b"x = 1 |> \n", b"x = a = b\n", b"x = a => b\n", b"x = a != b\n", b"x = a % b\n", b"x = a ** b\n", b"x = a === b\n", b"x = a .. b\n", b"x = [1 .. 5]\n", b"x = a : b\n", b"x = a | b\n", b"x = a <- b\n", b"x = \"\n", b"x = \"\"\"\n", b"x = \"\"\"a\n  b\"\"\"\n", b"x = '\n", b"x = {-\n", b"x = {- {- -}\n",
         b"x = 1 {- a -} 2\n", b"x = 1 -- a\n", b"{-| doc -}\n", b"{-| doc -}\n{-| doc -}\nx = 1\n", b"{-\n", b"-}\n", b"1\n", b"=\n", b")\n", b"X = 1\n", b"x' = 1\n", b"x_ = 1\n", b"_x = 1\n", b"if = 1\n", b"type = 1\n", b"let x = 1\n", b"module X exposing (..)\n", b"effect module X where { command = X } exposing (..)\n",
         b"extern f : Int -> Int = \"f\"\n", b"extern task f : Int -> Task Int Int\n", b"extern\n", b"type T = A\n  where\n    derive Eq\n", b"type T = A where\n", b"type T a = A where\n  f : T a -> Int\n  f x = 1\n", b"f : a -> a where a has compare\nf x = x\n", b"f : a where\nf = 1\n"]
HEADS = [b"module\n", b"module x exposing (..)\n", b"module X\n", b"module X exposing\n", b"module X exposing (\n", b"module X exposing ()\n", b"module X exposing (a\n", b"module X exposing (a,)\n", b"module X exposing (a b)\n", b"module X exposing (A(..), (+), b)\n", b"module X exposing (A(B))\n", b"module X exposing (A(..)\n",
         b"module X exposing (+)\n", b"module X. exposing (..)\n", b"module X.y exposing (..)\n", b"module X exposing (..) x\n", b"port module X exposing (..)\n", b"port X exposing (..)\n", b"effect module X where { command = C } exposing (..)\n", b"effect module X where { subscription = S } exposing (..)\n",
         b"effect module X where { command = C, subscription = S } exposing (..)\n", b"effect module X where {} exposing (..)\n", b"effect module X exposing (..)\n", b" module X exposing (..)\n", b"module X exposing (..)\nimport A\n", b"module X exposing (if)\n", b"module X exposing (..)\n{-| a\n@docs b, C\n-}\n", b"", b"\n\n", b"-- only\n"]


def header(rng, text):
    s = at(rng, rb"(?ms)\A.*?^(port |effect )?module\b.*?exposing.*?\)\s*?$", text)
    return (0, s[1] if s else 0, rng.choice(HEADS))


def declaration(rng, text):
    s = at(rng, rb"\n\n(?=\S)", text)
    return s and (s[1], 0, rng.choice(DECLS) + rng.choice([b"", b"\n\n"]))


CHANGES = {
    "cut": lambda rng, t: (lambda p: (p, len(t) - p, b""))(rng.randrange(len(t) + 1)),
    "cut-in": cut_in_token,
    "delete": lambda rng, t: (rng.randrange(len(t)), 1, b""),
    "delete-sign": replaced(rb"[^\w\s]", [b""]),
    "swap": swapped,
    "swap-tokens": swapped_tokens,
    "outdent": outdented,
    "indent": indented,
    "tab": inserted([b"\t", b"\t\t", b" \t"]),
    "tab-indent": replaced(rb"(?m)^ +(?=\S)", [b"\t", b"\t\t", b"    \t", b"\t    "]),
    "invalid": inserted(INVALID),
    "invalid-text": inserted(INVALID, rb"\"[^\"\n]*|--[^\n]*|'"),
    "odd": inserted(ODD),
    "number": replaced(rb"(?<![\w.])\d[\w.]*", NUMBERS),
    "escape": inserted(ESCAPES, rb"\"[^\"\\\n]*"),
    "char": replaced(rb"'(\\.|\\u\{\w*\}|[^'\\\n])'", CHARS),
    "char-in": replaced(rb"(?<![\w.])\d[\w.]*|\"[^\"\\\n]*\"", CHARS),
    "sign": inserted([b" " + x + b" " for x in SIGNS] + SIGNS),
    "sign-for": replaced(rb"[^\w\s]+", SIGNS),
    "word": inserted([b" " + x + b" " for x in WORDS], rb"\s"),
    "word-for": replaced(WORD, WORDS + [b""]),
    "name-for": replaced(rb"\b[a-zA-Z]\w*", WORDS + SIGNS),
    "line-out": line_out,
    "join": replaced(rb"\n+ *", [b"", b" "]),
    "split": replaced(rb"(?<=\S) +(?=\S)", [b"\n", b"\n\n", b"\n  ", b""]),
    "declaration": declaration,
    "declaration-last": lambda rng, t: (len(t), 0, b"\n\n" + rng.choice(DECLS).rstrip() + rng.choice([b"", b"\n", b"\n\n-- end"])),
    "header": header,
}


def modes(path):
    """how the compiler may read the file: strictly as Elm, with Ficus syntax, as the overlay, as a package with kernel code"""
    if path.endswith(".fic"): return ["f", "o"]
    return ["e", "f", "k"]


def cases(path, name, changes):
    """the lines of the list for a file: as it is in each mode, and `changes` changes, each in one mode (every other also in a second)"""
    text = open(path, "rb").read(); rng = random.Random(name)
    out = ["m " + path] + ["v %s as-it-is 0 0 -" % m for m in modes(path)]
    kinds = []
    while text and len(kinds) < changes: kinds += rng.sample(sorted(CHANGES), len(CHANGES))
    for n, kind in enumerate(kinds[:changes]):
        c = CHANGES[kind](rng, text)
        if not c or (c[1] == 0 and not c[2]): continue
        if c[2] == SURROGATE: kind = "surrogate"
        ms = modes(path)
        for m in (ms[:2] if n % 2 else [rng.choice(ms)]):
            out.append("v %s %s:%d %d %d %s" % (m, kind, c[0], c[0], c[1], c[2].hex() or "-"))
    return out


def files(corpus):
    """(all modules of the corpus, the .fic files and type cases), without shaders: t5 refuses the GLSL parser until the fixed point"""
    root = presult.workspace(); shaders = 0
    def below(d, ends):
        for b, ds, fs in os.walk(d):
            ds[:] = sorted(x for x in ds if x not in ("elm-stuff", ".git", "node_modules", "dist-newstyle"))
            for f in sorted(fs):
                if f.endswith(ends) and " " not in os.path.join(b, f): yield os.path.join(b, f)
    elm = [f for d in corpus for f in below(os.path.join(root, d), ".elm")]
    fic = [f for x in ("overlay", "core-packages", "ficus-tests") for f in below(os.path.join(pilots.ROOT, x), (".fic", ".elm") if x != "ficus-tests" else ".fic")]
    fic += list(below(os.path.join(root, TYPES), (".fic", ".elm")))
    kept = []
    for fs in (elm, fic):
        good = [f for f in fs if b"[glsl|" not in open(f, "rb").read()]
        shaders += len(fs) - len(good); kept.append(good)
    if shaders: print("note t5 pparser: %d modules with shaders left out (the GLSL parser is refused until the fixed point)" % shaders)
    return kept


PART = 2500


def build(H, t5, compiler, work, packages):
    """(directory of the Haskell program, directory of the C program)"""
    stage = pilots.sources(H, work, CASES)
    H.must("compiling the Haskell cases", pilots.ghc(packages) + ["-rtsopts", "compiler/src/Main.hs", "-o", "want", "+RTS", "-M6g", "-RTS"], stage)
    return stage, pilots.ficus(H, work, stage, t5, compiler, pilots.environment(work), MAIN, "-O2")


def compare(work, stage, project, listed, what="cases"):
    """number of cases that differ; counts what was seen"""
    env = dict(os.environ, T5_PARSE="%s %s" % (what, listed))
    (rc1, _, _, _, err1), (rc2, _, _, _, err2) = [presult.timed(cmd, d, env, os.path.join(work, "lines-" + side)) for side, d, cmd in (("haskell", stage, ["./want"]), ("ficus", project, ["./main"]))]
    if rc1: print("FAIL pparser: the Haskell program: exit %d %s" % (rc1, err1[-300:]))
    if rc2: print("FAIL pparser: exit %d %s" % (rc2, err2.strip()[-300:]))
    n = bad = known = 0; titles = collections.Counter(); module = case = b""; good = 0
    with open(os.path.join(work, "lines-haskell"), "rb") as a, open(os.path.join(work, "lines-ficus"), "rb") as b:
        for w in a:
            g = b.readline(); n += 1
            if w.startswith(b"module /"): module = w
            elif re.match(rb"[efock] [a-z-]+(:\d+)?( |$)", w):
                case = w
                m = re.match(rb"\S+ \S+ error ([^:]*?) \d+:", w)
                if m: titles[m.group(1).decode()] += 1
                else: good += 1
            if w == g: continue
            if what.startswith("js-") and case[2:].startswith(b"surrogate:"): known += 1; continue
            bad += 1
            if bad <= 5:
                i = next((j for j, (x, y) in enumerate(zip(w, g)) if x != y), min(len(w), len(g)))
                print("FAIL pparser line %d at %d: %s%s  haskell %s\n  ficus   %s" % (n, i, module.decode(), case[:200].decode("utf-8", "replace"), w[max(0, i - 80):i + 100], g[max(0, i - 80):i + 100]))
            if bad > 1000: break
        bad += sum(1 for _ in b)
    return bad + (rc1 != 0) + (rc2 != 0), n, good, titles, known


def spread(xs, n):
    return presult.spread(xs, n)


def check(H, t5, compiler, work, packages, chosen, changes, rounds=0, deep=False):
    work = os.path.join(work, "pparser"); os.makedirs(work, exist_ok=True)
    stage, project = build(H, t5, compiler, work, packages)
    listed = os.path.join(work, "list.txt"); parts = []
    with open(listed, "w", encoding="utf-8") as whole:
        for i in range(0, len(chosen), PART):          # in parts: each run of a program has the limit of presult.timed
            parts.append("%s-%d" % (listed, i // PART))
            with open(parts[-1], "w", encoding="utf-8") as f:
                for p in chosen[i:i + PART]:
                    for l in cases(p, os.path.basename(os.path.dirname(p)) + "/" + os.path.basename(p), changes): f.write(l + "\n"); whole.write(l + "\n")
    bad = 0; titles = collections.Counter()
    for what, name in (("cases", "for C"), ("js-cases", "for JavaScript")):
        b = n = good = known = 0; seen = collections.Counter()
        for part in parts:
            x = compare(work, stage, project, part, what); b += x[0]; n += x[1]; good += x[2]; seen += x[3]; known += x[4]
        bad += b; titles |= seen
        print("t5 pparser %s: %d files, %d trees, %d errors of %d titles, %d lines, %d differing%s" % (name, len(chosen), good, sum(seen.values()), len(seen), n, b, ", %d known (a surrogate as a Char)" % known if known else ""))
        sys.stdout.flush()
    with open(os.path.join(work, "titles.txt"), "w") as f:
        for t, c in titles.most_common(): f.write("%7d %s\n" % (c, t))
    if rounds: bad += bench(work, stage, project, listed, rounds)
    if deep:
        import pparser_deep
        bad += pparser_deep.run(work, stage, project)
    return bad


def bench(work, stage, project, listed, rounds):
    """parsing alone, every module of the list: CPU seconds and the most memory; 0 rounds only read the files"""
    bad = 0
    for r in ("0", "p1", "p%d" % rounds, "1", str(rounds)):
        env = dict(os.environ, T5_PARSE="%s %s" % (r, listed))
        h, f = [presult.timed(cmd, d, env, os.path.join(work, "count-" + side)) for side, d, cmd in (("haskell", stage, ["./want"]), ("ficus", project, ["./main"]))]
        same = open(os.path.join(work, "count-haskell")).read() == open(os.path.join(work, "count-ficus")).read()
        print("rounds %s: haskell %.2f s, %d MB; ficus %.2f s, %d MB; %s" % (r, h[1], h[2], f[1], f[2], "same counts" if same and not f[0] and not h[0] else "DIFFERENT")); bad += not same
    return bad


def gate(H, t5, compiler, work, packages):
    """for run.py: a few files of the corpus, the .fic files and the type cases, none of them large"""
    elm, fic = files(CORPUS)
    if not elm: print("note t5 pparser: no corpus in %s (T5_CORPUS_ROOT): only the .fic files" % presult.workspace())
    small = lambda fs: [f for f in fs if os.path.getsize(f) < 40000]
    return check(H, t5, compiler, work, packages, spread(small(elm), GATE) + spread(small(fic), GATE), 2 * len(CHANGES))


def main():
    import run as H
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--t5")
    ap.add_argument("--files", type=int, default=GATE); ap.add_argument("--all", action="store_true")
    ap.add_argument("--changes", type=int, default=len(CHANGES), help="changes of each file")
    ap.add_argument("--bench", type=int, default=0, metavar="ROUNDS"); ap.add_argument("--deep", action="store_true")
    ap.add_argument("--corpus", nargs="*", default=CORPUS)
    ap.add_argument("--work", default=os.path.join(pilots.ROOT, "dist-newstyle", "t5-harness"))
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    n = 0 if a.all else a.files
    chosen = [f for fs in files(a.corpus) for f in spread(fs, n)]
    try: return check(H, H.translator(a.t5), os.path.abspath(a.compiler), work, H.dependencies(work), chosen, a.changes, a.bench, a.deep) != 0
    except H.Failed as e: print("FAIL pparser: %s" % e); return 1


if __name__ == "__main__":
    sys.exit(main())
