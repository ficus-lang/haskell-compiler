#!/usr/bin/env python3
"""UTF8 (docs/notes/UTF8.md): the module Utf8 (overlay/Utf8.fmn, runtime/fmn_utf8.h and .js, Firmiana.Mono.Utf8). Gate step `utf8`.

src/Utf8Test.fmn prints one line per case; the expected lines are built here with Python's strict decoder (the value, and the offset of
the first bad sequence) and its encoder: fixed cases, seeded random bytes and texts, long ASCII runs with a bad sequence around the
steps of 8 and 16 bytes, half characters (from slices and Char.fromCode), views, constants, large texts. Legs, each output equal to the expected: --rc
to C with gcc and clang -O2 -Wall -Wextra -pedantic (no diagnostics), gcc with ASan/UBSan and -DFMN_STATS (0 live objects), without --rc
with gcc; TinyC with and without --rc; --target=wasm with and without --rc under wasmtime (--no-wasm: none); JavaScript, dev and
--optimize, under node. The JavaScript walk of Io.InvalidUtf8 (runtime/fmn_fs.js) gives the same offsets on the same cases. Then: a .elm
module cannot import Utf8 (as Cli), a module Utf8 of the project wins (from .fmn and from .elm), a program without Utf8 has none of its
runtime. Programs run in a 4 GB cgroup, one at a time.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm] [--seed N]
"""
import argparse, json, os, random, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
WS = os.path.abspath(os.path.join(REPO, ".."))
RT = os.path.join(REPO, "targets", "c")
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized", "-DFMN_STATS"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "120"]

# halves of src/Utf8Test.fmn, as UTF-16 code units (hi and lo are the two of the emoji)
HI, LO = 0xD83D, 0xDE00
HALVES = [[HI], [LO], [HI], [LO], [LO, 97], [97, 98, HI], [120, HI, 121], [0xD800], [0xDFFF], [0xDC00, 97, 98], [97, 0xD800, 98],
          [97, 98, HI] * 30 + [99, 100]]

FIXED = """
 00 7f 61 68656c6c6f c2a9 c280 dfbf e0a080 e282ac ed9fbf ee8080 efbbbf efbbbf61 efbfbd efbfbf f0908080 f09f9880 f48fbfbf
 80 bf c0 c1 c080 c0af c1bf c2 c27f c2c0 c341 e0 e080 e08080 e09fbf e0a0 e282 e28261 eda080 edafbf edb080 edbfbf eda0bdedb880
 f0 f08080 f0808080 f08fbfbf f09f98 f09f9841 f4908080 f4bfbfbf f5808080 f7bfbfbf f8 fb fc fd fe ff
 61ff 6162e282 c3a9ff c3a9c0af e282acf09f98 f09f9880eda080 6120c3a92062 0000 610062
""".split()


def py_decode(b):
    try:
        return b.decode("utf-8"), None
    except UnicodeDecodeError as e:
        return None, e.start


def py_encode_units(units):
    """the UTF-8 of UTF-16 code units: pairs are one character, a lone half is U+FFFD"""
    raw = b"".join(u.to_bytes(2, "little") for u in units)
    return raw.decode("utf-16-le", "replace").encode("utf-8")


def units_of(s):
    return len(s.encode("utf-16-le")) // 2


def codes(s):
    return ".".join(str(ord(c)) for c in s)


def result(b):
    s, at = py_decode(b)
    return "err %d" % at if s is None else "ok %s %d" % (codes(s), units_of(s))


def random_char(r):
    k = r.random()
    if k < 0.4: return r.randrange(0, 0x80)
    if k < 0.6: return r.randrange(0x80, 0x800)
    if k < 0.8:
        c = r.randrange(0x800, 0x10000 - 0x800)
        return c + 0x800 if c >= 0xD800 else c
    if k < 0.9: return r.choice([0x7F, 0x80, 0x7FF, 0x800, 0xD7FF, 0xE000, 0xFEFF, 0xFFFD, 0xFFFF, 0x10000, 0x10FFFF])
    return r.randrange(0x10000, 0x110000)


def random_bytes(r):
    kind = r.random()
    if kind < 0.3:          # lead and continuation bytes at random
        pool = [0x00, 0x41, 0x7F, 0x80, 0x8F, 0x90, 0x9F, 0xA0, 0xBF, 0xC0, 0xC1, 0xC2, 0xDF, 0xE0, 0xE1, 0xED, 0xEE, 0xEF,
                0xF0, 0xF1, 0xF4, 0xF5, 0xFF]
        return bytes(r.choice(pool) for _ in range(r.randrange(0, 12)))
    if kind < 0.35:
        return bytes(r.randrange(256) for _ in range(r.randrange(0, 40)))
    text = "".join(chr(random_char(r)) for _ in range(r.randrange(0, 14))).encode("utf-8")
    b = bytearray(text)
    if kind < 0.65 and b:   # one change to a valid text
        i = r.randrange(len(b))
        how = r.randrange(4)
        if how == 0: b[i] = r.randrange(256)
        elif how == 1: del b[i]
        elif how == 2: b.insert(i, r.choice([0x80, 0xC0, 0xE2, 0xF0, 0xFF, 0x41]))
        else: del b[i:]
    return bytes(b)


def cases(seed):
    r = random.Random(seed)
    byte_cases = [b""] + [bytes.fromhex(h) for h in FIXED] + [random_bytes(r) for _ in range(2500)]
    text_cases = ["", "a", "hello", "h\u00e9", "\u20ac", "\U0001F600", "\ufeffx", "a\u0000b", "\u007f\u0080\u07ff\u0800\ud7ff\ue000\uffff\U00010000\U0010ffff"]
    text_cases += ["".join(chr(random_char(r)) for _ in range(r.randrange(0, 30))) for _ in range(600)]
    long_cases = [(n, h) for n in (0, 1, 7, 8, 9, 15, 16, 17, 23, 31, 32, 33, 4095, 70000)
                  for h in ("", "ff", "c3a9", "e282ac6263", "c3", "eda0806161616161616161616161616161616161", "f09f988061c0")]
    return byte_cases, text_cases, long_cases


def cases_module(byte_cases, text_cases, long_cases):
    """the lists in pieces of 100, so that no one definition is large"""
    out = ["module Cases exposing (byteCases, textCases, longCases)", ""]

    def listing(name, ty, items):
        parts = [items[i:i + 100] for i in range(0, len(items), 100)]
        out.extend(["", "%s : List %s" % (name, ty), "%s =" % name, "    List.concat [ %s ]" % ", ".join("%s%d" % (name, i) for i in range(len(parts)))])
        for i, p in enumerate(parts):
            out.extend(["", "%s%d : List %s" % (name, i, ty), "%s%d =" % (name, i), "    [ " + "\n    , ".join(p), "    ]"])

    listing("byteCases", "String", ['"%s"' % b.hex() for b in byte_cases])
    listing("textCases", "String", ['"%s"' % codes(s) for s in text_cases])
    listing("longCases", "( Int, String )", ['( %d, "%s" )' % c for c in long_cases])
    return "\n".join(out) + "\n"


def expected(byte_cases, text_cases, long_cases):
    out = []
    for b in byte_cases:
        s, _ = py_decode(b)
        out.append(result(b) + ("" if s is None else " " + s.encode("utf-8").hex()) + " | " + b.hex())
    for s in text_cases:
        out.append("%s same %d %s" % (s.encode("utf-8").hex(), units_of(s), codes(s)))
    for n, h in long_cases:
        s, at = py_decode(b"a" * n + bytes.fromhex(h))
        out.append("err %d" % at if s is None else "ok %d %d" % (units_of(s), len(s.encode("utf-8"))))
    for units in HALVES + HALVES:
        e = py_encode_units(units)
        out.append("%s %s %d" % (e.hex(), result(e), len(units)))
    long = "x\u00e9" + "abc\u20ac\U0001F600 " * 40
    old, new = b"abc", b"\xffbc"
    sliced = "a\u00e9\u20acb".encode()[1:7]
    constant = "h\u00e9 \u20ac \U0001F600".encode()

    def big(piece, n):
        t = piece * n
        return "%d %d same" % (len(t.encode()), units_of(t))

    # dropLeft counts UTF-16 units
    def drop(t, k):
        return t.encode("utf-16-le")[2 * k:].decode("utf-16-le")

    out += ["view " + drop(long, 1).encode().hex(), "view2 " + result(drop(long, 200).encode()),
            "old %s new %s %s %s" % (result(old), result(new), old.hex(), new.hex()), "slice %s %s" % (sliced.hex(), result(sliced)),
            "any " + result(b"AA"), "constant %s %s" % (constant.hex(), result(constant)), "constant again " + constant.hex(),
            "empty 0 " + result(b""), "big ascii " + big("abcdefgh ijklmnopqrstuvwxyz\n", 40000), "big mixed " + big("a\u00e9\u20ac\U0001F600 word ", 80000)]
    return out


class Run:
    def __init__(self): self.ok = self.bad = 0
    def fail(self, msg): print("FAIL " + msg); self.bad += 1
    def good(self, msg): print("ok   " + msg); self.ok += 1
    def test(self, cond, msg, why=""):
        if cond: self.good(msg)
        else: self.fail(msg + (": " + why if why else ""))


def stat(text, name):
    m = re.search(r"FMN_STATS:.* %s (\d+)" % name, text)
    return int(m.group(1)) if m else None


def first_difference(got, want):
    for i, (g, w) in enumerate(zip(got, want)):
        if g != w: return "line %d: got %r, want %r" % (i, g[:200], w[:200])
    return "%d lines, want %d" % (len(got), len(want))


def project(d, files):
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    for name, text in files.items():
        with open(os.path.join(d, "src", name), "w") as f: f.write(text)


def io_offsets(t, d, env, byte_cases):
    """runtime/fmn_fs.js's walk (Io.InvalidUtf8) against Python's offsets"""
    text = open(os.path.join(REPO, "runtime", "fmn_fs.js")).read()
    m = re.search(r"^function _FmnFs_badUtf8\(b\)\n\{.*?^\}\n", text, re.M | re.S)
    if not m:
        t.fail("Io's walk: _FmnFs_badUtf8 not found in runtime/fmn_fs.js"); return
    script = os.path.join(d, "io_walk.js")
    with open(script, "w") as f:
        f.write(m.group(0) + "var c = JSON.parse(require('fs').readFileSync(0, 'utf8'));\n"
                "console.log(JSON.stringify(c.map(function(h) { return _FmnFs_badUtf8(Buffer.from(h, 'hex')); })));\n")
    r = subprocess.run(["node", script], input=json.dumps([b.hex() for b in byte_cases]), capture_output=True, text=True, env=env)
    want = [-1 if py_decode(b)[1] is None else py_decode(b)[1] for b in byte_cases]
    t.test(r.returncode == 0 and json.loads(r.stdout) == want, "Io.InvalidUtf8's offsets are the ones expected of decode (%d cases)" % len(want), r.stderr[-300:])


OWN = """module Utf8 exposing (encode)


encode : Int -> Int
encode n =
    n * 3
"""
USE_OWN = """module Main exposing (main)

import Utf8


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( Debug.log "own" (Utf8.encode 14) |> always (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""
IMPORTS = """module Main exposing (main)

import %s


main : Program () () ()
main =
    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm); a.safe = os.path.abspath(a.safe)
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    tmp = tempfile.mkdtemp(prefix="utf8-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    t = Run()

    def make(d, src, out, flags=()):
        p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def run(cmd, d):
        return subprocess.run(CAP + cmd, capture_output=True, text=True, env=env, cwd=d)

    d = os.path.join(tmp, "p")
    byte_cases, text_cases, long_cases = cases(a.seed)
    sources = {n: open(os.path.join(HERE, "src", n)).read() for n in ("Utf8Test.fmn",)}
    sources["Cases.fmn"] = cases_module(byte_cases, text_cases, long_cases)
    project(d, sources)
    want = expected(byte_cases, text_cases, long_cases)
    print("     %d byte cases (%d not UTF-8), %d texts, %d long cases, seed %d"
          % (len(byte_cases), sum(py_decode(b)[0] is None for b in byte_cases), len(text_cases), len(long_cases), a.seed))
    io_offsets(t, d, env, byte_cases)

    outs = [("rc.c", ["--rc"]), ("norc.c", []), ("x.js", []), ("opt.js", ["--optimize"])]
    if not a.no_wasm: outs += [("rc.wasm", ["--rc", "--target=wasm"]), ("norc.wasm", ["--target=wasm"])]
    built = set()
    for out, flags in outs:
        rc, text = make(d, "src/Utf8Test.fmn", out, flags)
        if rc: t.fail("Utf8Test %s: compiler %s" % (out, text[-1500:]))
        else: built.add(out)

    runs = []
    tcc = shutil.which("tcc")
    legs = [("rc.c", "gcc", WARN, False), ("rc.c", "clang", WARN, False), ("rc.c", "gcc", WARN + SAN, True), ("norc.c", "gcc", WARN, False)]
    if tcc: legs += [("rc.c", "tcc", ["-std=c99", "-ffp-contract=off", "-O2"], False), ("norc.c", "tcc", ["-std=c99", "-ffp-contract=off", "-O2"], False)]
    else: print("skip tcc (not found)")
    for c, cc, flags, stats in legs:
        if c not in built: continue
        exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_san" if stats else ""))
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
        tag = "Utf8Test %s %s%s" % (c, cc, " ASan+UBSan" if stats else "")
        if b.returncode or (b.stderr and cc != "tcc"): t.fail("%s: %s" % (tag, b.stderr[-900:]))
        else: runs.append((tag, [exe], stats))
    for w in ("rc.wasm", "norc.wasm"):
        if w in built: runs.append(("Utf8Test %s wasmtime" % w, [os.environ.get("WASMTIME", "wasmtime"), "run", os.path.join(d, w)], False))
    for js in ("x.js", "opt.js"):
        if js in built:
            with open(os.path.join(d, "run_" + js), "w") as f: f.write("require('./%s').Elm.Utf8Test.init();\n" % js)
            runs.append(("Utf8Test %s node" % js, ["node", os.path.join(d, "run_" + js)], False))
    for tag, cmd, stats in runs:
        r = run(cmd, d)
        got = [l for l in r.stdout.split("\n") if not l.startswith("Compiled in DEV mode")]
        if got and got[-1] == "": got.pop()
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-900:]))
        elif got != want: t.fail("%s: output differs: %s" % (tag, first_difference(got, want)))
        elif stats and stat(r.stderr, "live") != 0: t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)

    # an .elm module cannot import it: the same report as for Cli
    reports = {}
    for m in ("Utf8", "Cli"):
        project(os.path.join(tmp, "e" + m), {"Main.elm": IMPORTS % m})
        rc, text = make(os.path.join(tmp, "e" + m), "src/Main.elm", "x.js")
        reports[m] = (rc, "MODULE NOT FOUND" in text)
    t.test(reports["Utf8"] == reports["Cli"] == (1, True), "a .elm module: `import Utf8` is MODULE NOT FOUND, as `import Cli`", repr(reports))

    # a module Utf8 of the project wins
    for own, user in (("Utf8.fmn", "Main.fmn"), ("Utf8.elm", "Main.elm"), ("Utf8.elm", "Main.fmn")):
        o = os.path.join(tmp, "own")
        project(o, {own: OWN, user: USE_OWN})
        for out in ("x.c", "x.js"):
            tag = "a module %s of the project wins (from %s, %s)" % (own, user, out)
            rc, text = make(o, "src/" + user, out)
            if rc: t.fail(tag + ": " + text[-600:]); continue
            if out == "x.c":
                b = subprocess.run(["gcc", "-std=c99", "-O1", "-I", RT, "x.c", "-o", "x", "-lm"], cwd=o, capture_output=True, text=True, env=env)
                if b.returncode: t.fail(tag + ": " + b.stderr[-600:]); continue
                r = run([os.path.join(o, "x")], o)
            else:
                with open(os.path.join(o, "run.js"), "w") as f: f.write("require('./x.js').Elm.Main.init();\n")
                r = run(["node", "run.js"], o)
            text = open(os.path.join(o, out)).read()
            t.test("own: 42" in r.stdout + r.stderr and "fmn_utf_" not in text and "_FmnU8_" not in text, tag, r.stdout + r.stderr[-300:])

    # a program without Utf8 has nothing of it
    o = os.path.join(tmp, "none")
    project(o, {"Main.fmn": IMPORTS % "Vector"})
    for out in ("x.c", "x.js", "x.mono"):
        rc, text = make(o, "src/Main.fmn", out)
        made = "" if rc else open(os.path.join(o, out)).read()
        t.test(not rc and not any(s in made for s in ("fmn_utf_", "_FmnU8_", "author/project:Utf8.")), "without the import: nothing of Utf8 in %s" % out, text[-300:])

    if t.bad == 0: shutil.rmtree(tmp, ignore_errors=True)
    else: print("kept " + tmp)
    print("utf8: %d ok, %d failures" % (t.ok, t.bad))
    sys.exit(1 if t.bad else 0)


if __name__ == "__main__":
    main()
