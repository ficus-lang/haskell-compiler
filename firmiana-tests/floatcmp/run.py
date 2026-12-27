#!/usr/bin/env python3
"""SMALL-2 (docs/notes/SMALL-2.md): random Boolean expressions and if chains over Float comparisons, against Elm 0.19.3.

gcc 16.2.1 (-O1 and up) orders a NaN wrongly when a function holds several comparisons of the same values, so the generated modules are full
of them: < <= > >= == /= compare isNaN on three Floats and on literals, `==` inside records, tuples, custom types, Maybe and List, `compare`
on tuples and lists, `==` of Vectors (a List in Elm) and the comparisons of Float32 (a Float in Elm; all values are exact in 32 bits).
Every function is called on all triples of NaN, 0, -0, 1, -1, 0.5, Infinity and -Infinity, and prints one hash. A program holds
--per modules; its C is built with every --cc and its output must equal that of Elm (node). A wrong function is printed with its text.

usage: run.py --elm-ref ELM0193 --bin FIRMIANA --elm-home DIR [--modules 20] [--per 5] [--seed 0] [--jobs 2] [--cc "gcc -O2" --cc ...] [--keep DIR]
"""
import argparse, concurrent.futures, os, random, re, shutil, subprocess, sys, tempfile

FLAGS = ["-std=c99", "-ffp-contract=off", "-fno-math-errno", "-w"]
ELM_JSON = """{"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
  "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
  "test-dependencies": {"direct": {}, "indirect": {}}}
"""
FUNCTIONS = 8          # of a module
CMP = ["<", "<=", ">", ">="]
ZERO = "0.0"          # with == and /=: Elm writes `x == 0` as `!x`, which is True for a NaN (not with 0.0); Firmiana gives False for both


class Gen:
    """one module; every text is a pair (Elm, Firmiana)"""
    def __init__(self, seed):
        self.r = random.Random(seed)

    def var(self): return self.r.choice(["a", "b", "a", "b", "c"])

    def two(self):
        x = self.var(); y = self.var()
        while y == x and self.r.random() < .9: y = self.var()
        return x, y

    def atom(self):
        r, k = self.r, self.r.random()
        x, y = self.two()
        same = lambda s: (s, s)
        if k < .40: return same("%s %s %s" % (x, r.choice(CMP), y))
        if k < .55: return same("%s %s %s" % (x, r.choice(["==", "/="]), y))
        if k < .62: return same("compare %s %s %s %s" % (x, y, r.choice(["==", "/="]), r.choice(["LT", "EQ", "GT"])))
        if k < .78:
            o = r.choice(CMP + ["==", "/="])
            l = r.choice([ZERO if o in ("==", "/=") else "0", "1", "0.5", "(-1)"])
            return same("%s %s %s" % ((x, o, l) if r.random() < .7 else (l, o, x)))
        if k < .81: return same("isNaN %s" % x)
        z, w = self.two(); q = r.choice(["==", "/="])
        if k < .84: return same("{ p = %s, q = %s } %s { p = %s, q = %s }" % (x, z, q, y, w))
        if k < .87: return same("( %s, %s ) %s ( %s, %s )" % (x, z, r.choice([q] + CMP), y, w))
        if k < .89: return same("P %s %s %s P %s %s" % (x, z, q, y, w))
        if k < .91: return same("Just %s %s Just %s" % (x, q, y))
        if k < .94: return same("[ %s, %s ] %s [ %s, %s ]" % (x, z, r.choice([q] + CMP), y, w))
        if k < .96: return ("[ %s, %s ] %s [ %s, %s ]" % (x, z, q, y, w), "Vector.fromList [ %s, %s ] %s Vector.fromList [ %s, %s ]" % (x, z, q, y, w))
        o = r.choice(CMP + ["==", "/="])
        return ("%s %s %s" % (x, o, y), "Float32.fromFloat %s %s Float32.fromFloat %s" % (x, o, y))

    def both(self, f, *parts): return (f % tuple(p[0] for p in parts), f % tuple(p[1] for p in parts))

    def bool(self, d):
        k = self.r.random()
        if d == 0 or k < .25: return self.both("(%s)", self.atom())
        if k < .52: return self.both("(%s || %s)", self.bool(d - 1), self.bool(d - 1))
        if k < .74: return self.both("(%s && %s)", self.bool(d - 1), self.bool(d - 1))
        if k < .90: return self.both("(not %s)", self.bool(d - 1))
        return self.both("(%s " + self.r.choice(["==", "/="]) + " %s)", self.bool(d - 1), self.bool(d - 1))

    def int(self, d):
        r = self.r
        if d == 0: return (str(r.randrange(9)),) * 2
        if r.random() < .15:
            x, y = self.two()
            return self.both("(case compare " + x + " " + y + " of\n        LT -> %s\n        EQ -> %s\n        GT -> %s\n    )", *[self.int(0) for _ in range(3)])
        return self.both("(if %s then %s else %s)", self.bool(1), self.int(d - 1) if r.random() < .4 else self.int(0), self.int(d - 1))

    def function(self, i):
        r = self.r; n = r.randrange(2, 5); lets = []
        for j in range(n):
            e = self.bool(2) if r.random() < .5 else self.int(r.randrange(1, 4))
            is_int = e[0].startswith("(if") or e[0].startswith("(case")
            lets.append(self.both("        v%d =\n            " % j + ("%s" if is_int else "if %s then 1 else 0"), (e[0].replace("\n", "\n        "), e[1].replace("\n", "\n        "))))
        total = " + ".join("%d * v%d" % (10 ** j, j) for j in range(n))
        return self.both("f%d : Float -> Float -> Float -> Int\nf%d a b c =\n    let\n" % (i, i) + "\n\n".join(["%s"] * n) + "\n    in\n    " + total, *lets)

    def module(self, name):
        fs = [self.function(i) for i in range(FUNCTIONS)]
        head = "module %s exposing (row)\n\n%s\n\ntype P\n    = P Float Float\n\n\nrow : Float -> Float -> Float -> List Int\nrow a b c =\n    [ " + ", ".join("f%d a b c" % i for i in range(FUNCTIONS)) + " ]\n\n\n"
        return [head % (name, imp) + "\n\n\n".join(f[k] for f in fs) + "\n" for k, imp in ((0, ""), (1, "import Float32\nimport Vector\n"))], fs


def main_module(names):
    return "module App exposing (main)\n\n" + "".join("import %s\n" % n for n in names) + """

nums : List Float
nums =
    (0 / 0) :: List.filterMap String.toFloat [ "0", "-0", "1", "-1", "0.5" ] ++ [ 1 / 0, -1 / 0 ]


hashes : (Float -> Float -> Float -> List Int) -> List Int
hashes row =
    List.foldl
        (\\a h1 -> List.foldl (\\b h2 -> List.foldl (\\c h3 -> List.map2 (\\h r -> modBy 1000003 (h * 31 + r)) h3 (row a b c)) h2 nums) h1 nums)
        (List.repeat %d 7)
        nums


main : Program () () ()
main =
    Platform.worker
        { init =
            \\_ ->
                let
%s
                in
                ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
""" % (FUNCTIONS, "\n\n".join("                    _ =\n                        Debug.log \"%s\" (hashes %s.row)" % (n, n) for n in names))


def sh(cmd, cwd, env=None, timeout=300):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def parse(out): return dict((m, [int(x) for x in v.split(",")]) for m, v in re.findall(r"^(M\d+): \[([-\d, ]+)\]", out, re.M))


def program(a, base, p, seeds):
    d = os.path.join(base, "p%d" % p); names = ["M%d" % s for s in seeds]; texts = {}
    for k, ext in ((0, "elm"), (1, "fmn")):
        os.makedirs(os.path.join(d, ext, "src")); open(os.path.join(d, ext, "elm.json"), "w").write(ELM_JSON)
        open(os.path.join(d, ext, "src", "App." + ext), "w").write(main_module(names))
    for s, n in zip(seeds, names):
        m, texts[n] = Gen(s).module(n)
        for k, ext in ((0, "elm"), (1, "fmn")): open(os.path.join(d, ext, "src", n + "." + ext), "w").write(m[k])
    env = {k: v for k, v in os.environ.items() if k not in ("ELM_HOME", "FIRMIANA_HOME")}
    home = os.path.join(d, "home"); shutil.copytree(a.elm_home, home); env["ELM_HOME"] = env["FIRMIANA_HOME"] = home
    lines = []
    rc, o, e = sh([a.elm_ref, "make", "src/App.elm", "--output=app.js"], os.path.join(d, "elm"), {k: v for k, v in env.items() if k != "FIRMIANA_HOME"})
    if rc: return ["FAIL p%d: Elm: %s" % (p, (o + e)[-1500:])], 0
    rc, o, e = sh(["node", "-e", "require('./app.js').Elm.App.init()"], os.path.join(d, "elm")); want = parse(o)
    if rc or sorted(want) != sorted(names): return ["FAIL p%d: node: %s" % (p, (o + e)[-800:])], 0
    f = os.path.join(d, "fmn")
    rc, o, e = sh([a.bin, "make", "src/App.fmn", "--output=app.c"], f, env)
    if rc: return ["FAIL p%d: firmiana: %s" % (p, (o + e)[-1500:])], 0
    checks = 0
    for i, cc in enumerate(a.cc):
        rc, o, e = sh(cc.split() + FLAGS + ["app.c", "-o", "app%d" % i, "-lm", "-lpthread"], f)
        if rc: lines.append("FAIL p%d: %s: %s" % (p, cc, e[-500:])); continue
        rc, o, e = sh([os.path.join(f, "app%d" % i)], f); got = parse(o + e)
        for n in names:
            checks += 1
            w = [j for j in range(FUNCTIONS) if got.get(n, [None] * FUNCTIONS)[j] != want[n][j]]
            if w: lines.append("FAIL %s with %s: %d of %d functions differ from Elm: %s\n%s" % (n, cc, len(w), FUNCTIONS, " ".join("f%d" % j for j in w), texts[n][w[0]][1] if a.show else ""))
    if not a.keep and not lines: shutil.rmtree(d)
    return lines, checks


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm-ref", required=True); ap.add_argument("--bin", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--modules", type=int, default=20); ap.add_argument("--per", type=int, default=5); ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--jobs", type=int, default=2); ap.add_argument("--cc", action="append"); ap.add_argument("--keep"); ap.add_argument("--show", action="store_true")
    a = ap.parse_args(); a.cc = a.cc or ["gcc -O2", "gcc -O3", "clang -O2"]
    a.elm_ref, a.bin, a.elm_home = map(os.path.abspath, (a.elm_ref, a.bin, a.elm_home))
    base = a.keep or tempfile.mkdtemp(prefix="floatcmp."); os.makedirs(base, exist_ok=True)
    seeds = list(range(a.seed, a.seed + a.modules)); failed = checks = 0
    try:
        with concurrent.futures.ThreadPoolExecutor(a.jobs) as ex:
            for lines, n in ex.map(lambda q: program(a, base, *q), enumerate(seeds[i:i + a.per] for i in range(0, len(seeds), a.per))):
                checks += n; failed += len(lines)
                for l in lines: print(l, flush=True)
    finally:
        if not a.keep: shutil.rmtree(base, ignore_errors=True)
    print("floatcmp: %d modules, %d checks, %d failed" % (len(seeds), checks, failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
