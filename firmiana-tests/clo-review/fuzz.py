#!/usr/bin/env python3
"""REV-1: random programs of closures, results that are taken apart, small matching functions and loops that carry closures.

  python3 firmiana-tests/clo-review/fuzz.py --elm B --elm-ref bin/elm0193 --elm-home H --seeds 1-20 [--keep DIR]

Each seed is one module of CASES cases. The reference is Elm 0.19.3 under node (there Vector is Array, and the loops call themselves through
`identity`, because Elm's own tail loops share the variables of closures between the steps). The C with the passes must print the same: gcc
ASan + UBSan and clang -O2, 0 objects live; so must the C with one off switch (by the seed) and that with all. The vector copies of
the C with the passes are compared with those of each switch (printed when there are more). Run it inside one memory-limited scope.
Last line: `clo-fuzz: N ok, M failures, K skipped`."""
import argparse, concurrent.futures as cf, os, random, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SW = ["NO_CLORET", "NO_CLOSLOTS", "NO_UNBOXC", "NO_INLINEMATCH", "NO_KNOWN_CAPS"]
CC = ["-std=gnu99", "-w", "-ffp-contract=off", "-DFMN_STATS"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_UNBOX_CHECK"]
CASES = 14

PRELUDE = '''

type Step a
    = Done a
    | Loop Int a
    | Two a a
    | Stop


log : String -> a -> a
log =
    Debug.log


tap : Int -> Int -> Int
tap k n =
    log ("t" ++ String.fromInt k) n


apply : (a -> b) -> a -> b
apply f x =
    f x


andThenM : (a -> Maybe b) -> Maybe a -> Maybe b
andThenM f m =
    case m of
        Just x -> f x
        Nothing -> Nothing


mapM : (a -> b) -> Maybe a -> Maybe b
mapM f m =
    case m of
        Just x -> Just (f x)
        Nothing -> Nothing


orM : Maybe a -> a -> a
orM m d =
    case m of
        Just x -> x
        Nothing -> d


mapS : (a -> b) -> Step a -> Step b
mapS f s =
    case s of
        Done x -> Done (f x)
        Loop n x -> Loop n (f x)
        Two x y -> Two (f x) (f y)
        Stop -> Stop


thenS : (a -> Step b) -> Step a -> Step b
thenS f s =
    case s of
        Done x -> f x
        Loop _ x -> f x
        Two _ y -> f y
        Stop -> Stop


runS : (a -> Step b) -> a -> b -> b
runS f a d =
    case f a of
        Done x -> x
        Loop _ x -> x
        Two _ y -> y
        Stop -> d


foundS : (a -> Step b) -> (a -> Step b) -> a -> Step b
foundS f g a =
    case f a of
        Stop -> g a
        found -> found


pick : Int -> List a -> a -> a
pick n xs d =
    case xs of
        [] -> d
        x :: r -> if n <= 0 then x else pick (n - 1) r d


setV : Int -> Int -> Vec -> Vec
setV i x v =
    Vector.set (modBy 5 i) x v


sumV : Vec -> Int
sumV v =
    Vector.foldl (+) 0 v


cut : List Int -> List Int
cut xs =
    List.take 6 xs


low : Int -> Int
low n =
    modBy 1009 n
'''


def ty(t, top=True):
    if t == "I": return "Int"
    if t == "S": return "String"
    if t == "L": return "List Int" if top else "(List Int)"
    if t == "V": return "Vec"
    k = t[0]
    if k == "M": r = "Maybe " + ty(t[1], False)
    elif k == "P": r = "Step " + ty(t[1], False)
    elif k == "T": return "( %s, %s )" % (ty(t[1]), ty(t[2]))
    elif k == "R": return "{ a : %s, b : %s }" % (ty(t[1]), ty(t[2]))
    elif k == "F": r = " -> ".join(ty(x, x[0] != "F") for x in t[1:])
    return r if top else "(" + r + ")"


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed); self.n = 0; self.funs = []; self.shows = {}; self.out = []; self.taps = 0

    def name(self, p="x"): self.n += 1; return "%s%d" % (p, self.n)

    def data(self, d=2):
        r = self.r
        if d <= 0 or r.random() < 0.45: return r.choice(["I", "I", "S", "L", "V", "V"])
        k = r.choice("MMPPTR")
        return (k, self.data(d - 1)) if k in "MP" else (k, self.data(d - 1), self.data(d - 1))

    def res(self):      # results that the passes care about
        r = self.r; x = r.random()
        if x < 0.35: return ("M", self.data(1))
        if x < 0.7: return ("P", self.data(1))
        if x < 0.85: return (r.choice("TR"), self.data(1), self.data(1))
        return self.data(1)

    def fun(self):
        r = self.r
        return ("F", self.data(1), self.res()) if r.random() < 0.8 else ("F", self.data(0), self.data(0), self.res())

    # an expression, always in parentheses where it needs them
    def e(self, t, d, sc):
        r = self.r
        vs = [n for n, u in sc if u == t]
        if vs and (d <= 0 or r.random() < 0.3): return r.choice(vs[-6:])
        if d <= 0: return self.leaf(t, sc)
        opts = [self.build] * 4 + [self.match] * 3 + [self.let, self.iff, self.callv, self.callv, self.callv, self.callf, self.callf, self.helper, self.helper]
        for _ in range(4):
            x = r.choice(opts)(t, d, sc)
            if x: return x
        return self.build(t, d, sc)

    def leaf(self, t, sc):
        r = self.r
        if t == "I": return str(r.randint(0, 9))
        if t == "S": return '"%s"' % r.choice(["", "a", "bc", "xyz"])
        if t == "L": return "[ %s ]" % ", ".join(str(r.randint(0, 9)) for _ in range(r.randint(1, 3)))
        if t == "V": return "(Vector.fromList [ %s ])" % ", ".join(str(r.randint(0, 9)) for _ in range(5))
        if t[0] == "M": return "Nothing" if r.random() < 0.3 else "(Just %s)" % self.leaf(t[1], sc)
        if t[0] == "P": return "Stop" if r.random() < 0.3 else "(Done %s)" % self.leaf(t[1], sc)
        if t[0] == "T": return "( %s, %s )" % (self.leaf(t[1], sc), self.leaf(t[2], sc))
        if t[0] == "R": return "{ a = %s, b = %s }" % (self.leaf(t[1], sc), self.leaf(t[2], sc))
        ps = [(self.name(), u) for u in t[1:-1]]
        return "(\\%s -> %s)" % (" ".join(n for n, _ in ps), self.e(t[-1], 0, sc + ps))

    def build(self, t, d, sc):
        r = self.r; e = lambda u: self.e(u, d - 1, sc)
        if t == "I":
            k = r.randint(0, 6)
            if k == 0: self.taps += 1; return "(tap %d %s)" % (self.taps, e("I"))
            return ["", "(low (%s + %s))" % (e("I"), e("I")), "(sumV %s)" % e("V"), "(List.sum %s)" % e("L"), "(String.length %s)" % e("S"), "(low (%s * 3))" % e("I"), "(modBy 7 %s)" % e("I")][k]
        if t == "S": return r.choice(["(String.left 12 (%s ++ %s))" % (e("S"), e("S")), "(String.fromInt %s)" % e("I")])
        if t == "L": return r.choice(["(cut (%s :: %s))" % (e("I"), e("L")), "(List.map (\\q%d -> low (q%d + 1)) %s)" % (self.n, self.n, e("L")), "(cut (Vector.toList %s))" % e("V")])
        if t == "V": return r.choice(["(setV %s %s %s)" % (e("I"), e("I"), e("V"))] * 4 + ["(Vector.map (\\q%d -> low (q%d + 2)) %s)" % (self.n, self.n, e("V"))])
        if t[0] == "M": return "(Just %s)" % e(t[1]) if r.random() < 0.8 else "Nothing"
        if t[0] == "P": return r.choice(["(Done %s)" % e(t[1]), "(Loop %s %s)" % (e("I"), e(t[1])), "(Two %s %s)" % (e(t[1]), e(t[1])), "Stop"])
        if t[0] == "T": return "( %s, %s )" % (e(t[1]), e(t[2]))
        if t[0] == "R":
            vs = [n for n, u in sc if u == t]
            if vs and r.random() < 0.5: return "{ %s | b = %s }" % (r.choice(vs), e(t[2]))
            return "{ a = %s, b = %s }" % (e(t[1]), e(t[2]))
        ps = [(self.name(), u) for u in t[1:-1]]
        if len(ps) == 1:
            two = [(n, u) for n, u in sc + [(f, ("F",) + tuple(a) + (b,)) for f, a, b in self.funs] if u[0] == "F" and len(u) == 4 and u[2:] == t[1:]]
            if two and r.random() < 0.4: n, u = r.choice(two); return "(%s %s)" % (n, e(u[1]))
        return "(\\%s -> %s)" % (" ".join(n for n, _ in ps), self.e(t[-1], d - 1, sc + ps))

    def match(self, t, d, sc):
        r = self.r
        # a type that something in scope gives, else any
        rs = [u[-1] for n, u in sc if u[0] == "F" and u[-1][0] in "MPTR"] + [u for n, u in sc if u[0] in "MPTR"]
        s = r.choice(rs) if rs and r.random() < 0.8 else self.res()
        if s[0] not in "MPTR": return None
        x = self.e(s, d - 1, sc)
        a, b, c = self.name("p"), self.name("p"), self.name("p")
        g = lambda more: self.e(t, d - 1, sc + more)
        kept = []
        pre = ""
        if r.random() < 0.3: k = self.name("k"); pre = "let %s = %s in " % (k, x); x = k; kept = [(k, s)]
        if s[0] == "M": alts = ["Just %s -> %s" % (a, g(kept + [(a, s[1])])), "Nothing -> %s" % g(kept)]
        elif s[0] == "P":
            if r.random() < 0.3: w = self.name("w"); alts = ["Done %s -> %s" % (a, g(kept + [(a, s[1])])), "%s -> %s" % (w, g(kept + [(w, s)]))]
            else: alts = ["Done %s -> %s" % (a, g(kept + [(a, s[1])])), "Loop %s %s -> %s" % (b, c, g(kept + [(b, "I"), (c, s[1])])), "Two %s _ -> %s" % (b + "t", g(kept + [(b + "t", s[1])])), "Stop -> %s" % g(kept)]
        elif s[0] == "T": return "(%slet ( %s, %s ) = %s in %s)" % (pre, a, b, x, g(kept + [(a, s[1]), (b, s[2])]))
        else: return "(%slet %s = %s in %s)" % (pre, a, x, g(kept + [(a, s), (a + ".a", s[1]), (a + ".b", s[2])]))
        return "(%scase %s of\n%s)" % (pre, x, "\n".join("\x01" + y for y in alts)) + ""

    def let(self, t, d, sc):
        u = self.fun() if self.r.random() < 0.6 else self.data()
        n = self.name("f" if u[0] == "F" else "v")
        return "(let %s = %s in %s)" % (n, self.e(u, d - 1, sc), self.e(t, d - 1, sc + [(n, u), (n, u)]))

    def cond(self, d, sc): return "%s %s %d" % (self.e("I", d - 1, sc), self.r.choice(["<", ">", "=="]), self.r.randint(0, 9))

    def iff(self, t, d, sc): return "(if %s then %s else %s)" % (self.cond(d, sc), self.e(t, d - 1, sc), self.e(t, d - 1, sc))

    def callv(self, t, d, sc):
        fs = [(n, u) for n, u in sc if u[0] == "F" and u[-1] == t]
        if not fs: return None
        n, u = self.r.choice(fs[-4:])
        return "(%s %s)" % (n, " ".join(self.e(a, d - 1, sc) for a in u[1:-1]))

    def callf(self, t, d, sc):
        fs = [f for f in self.funs if f[2] == t]
        if not fs: return None
        f, ps, _ = self.r.choice(fs)
        return "(%s %s)" % (f, " ".join(self.e(a, d - 1, sc) for a in ps))

    def helper(self, t, d, sc):
        r = self.r; e = lambda u: self.e(u, d - 1, sc); u = self.data(1); o = []
        if t[0] == "M": o = ["(%s |> andThenM %s)" % (e(("M", u)), e(("F", u, t))), "(mapM %s %s)" % (e(("F", u, t[1])), e(("M", u)))]
        elif t[0] == "P": o = ["(%s |> thenS %s)" % (e(("P", u)), e(("F", u, t))), "(mapS %s %s)" % (e(("F", u, t[1])), e(("P", u))), "(foundS %s %s %s)" % (e(("F", u, t)), e(("F", u, t)), e(u))]
        o += ["(orM %s %s)" % (e(("M", t)), e(t)), "(runS %s %s %s)" % (e(("F", u, ("P", t))), e(u), e(t))] if t[0] != "F" else ["(pick %s [ %s, %s ] %s)" % (e("I"), e(t), e(t), e(t))]
        if t[0] != "F": o.append("(apply %s %s)" % (e(("F", u, t)), e(u)))
        return r.choice(o)

    def show(self, t):
        if t in self.shows: return self.shows[t]
        if t == "I": return "String.fromInt"
        if t == "S": return "identity"
        if t == "L": return "Debug.toString"
        n = "show%d" % len(self.shows); self.shows[t] = n
        if t == "V": b = "Debug.toString (Vector.toList x)"
        elif t[0] == "M": b = 'case x of\n        Just y -> "J(" ++ %s y ++ ")"\n        Nothing -> "N"' % self.show(t[1])
        elif t[0] == "P": s = self.show(t[1]); b = 'case x of\n        Done y -> "D(" ++ %s y ++ ")"\n        Loop k y -> "L" ++ String.fromInt k ++ "(" ++ %s y ++ ")"\n        Two y z -> "T(" ++ %s y ++ "," ++ %s z ++ ")"\n        Stop -> "S"' % (s, s, s, s)
        elif t[0] == "T": b = 'let ( y, z ) = x in "(" ++ %s y ++ "," ++ %s z ++ ")"' % (self.show(t[1]), self.show(t[2]))
        elif t[0] == "R": b = '"{" ++ %s x.a ++ "," ++ %s x.b ++ "}"' % (self.show(t[1]), self.show(t[2]))
        self.out.append("%s : %s -> String\n%s x =\n    %s\n" % (n, ty(t, t[0] != "F"), n, b))
        return n

    def define(self, name, ps, t, body):
        self.out.append("%s : %s\n%s %s =\n    %s\n" % (name, " -> ".join([ty(u, u[0] != "F") for _, u in ps] + [ty(t)]), name, " ".join(n for n, _ in ps), body))

    def function(self):
        r = self.r; f = self.name("fn"); t = self.res()
        ps = [(self.name("a"), self.fun() if r.random() < 0.5 else self.data(1)) for _ in range(r.randint(1, 3))]
        self.define(f, ps, t, self.e(t, r.randint(2, 4), ps)); self.funs.append((f, [u for _, u in ps], t))

    def loop(self):
        r = self.r; f = self.name("lp"); t = self.res()
        us = [self.fun() if r.random() < 0.7 else self.data(1) for _ in range(r.randint(1, 3))]
        ps = [("i%d" % self.n, "I")] + [(self.name("a"), u) for u in us]; i = ps[0][0]
        sc = list(ps); pre = []
        for _ in range(r.randint(1, 3)):
            u = r.choice(["V", "V", "L", self.data(1), self.fun()]); n = self.name("w"); pre.append("            %s = %s" % (n, self.e(u, 2, sc))); sc += [(n, u), (n, u)]
        call = lambda: "TAIL(%s (%s - 1) %s)" % (f, i, " ".join(self.e(u, 2, sc) for u in us))
        rec = call() if r.random() < 0.6 else "(if %s then %s else %s)" % (self.cond(1, sc), call(), call())
        self.define(f, ps, t, "if %s <= 0 then\n        %s\n\n    else\n        let\n%s\n        in\n        %s" % (i, self.e(t, 2, ps), "\n".join(pre), rec))
        self.funs.append((f, ["N"] + us, t))

    def program(self):
        shown = []
        for _ in range(CASES):
            (self.loop if self.r.random() < 0.55 else self.function)()
            f, ps, t = self.funs[-1]
            if ps[0] == "N": self.funs.pop()
            for k in range(2): shown.append("_ = log \"%s\" (%s (%s %s))" % (f, self.show(t), f, " ".join(str(self.r.randint(0, 4)) if u == "N" else self.e(u, 2, []) for u in ps)))
        body = "\n\n".join(self.out)
        main = "\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init = \\_ -> ( run (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n"
        run = "\n\nrun : () -> ()\nrun _ =\n    let\n" + "\n".join("        " + s for s in shown) + "\n    in\n    ()\n"
        return PRELUDE + "\n\n" + layout(body) + layout(run) + main


def layout(text):
    """alternatives (marked by \\x01) go on lines of their own, indented by the column of their `case`"""
    out, stack, col = [], [], 0
    i = 0
    depth = 0; cases = []
    while i < len(text):
        c = text[i]
        if text.startswith("case ", i) and i and text[i - 1] in " (": cases.append((depth, col))
        if c == "\n" and i + 1 < len(text) and text[i + 1] == "\x01":
            while cases and cases[-1][0] > depth: cases.pop()
            pad = cases[-1][1] + 4 if cases else 8
            out.append("\n" + " " * pad); col = pad; i += 2; continue
        if c in "([{": depth += 1
        if c in ")]}":
            depth -= 1
            while cases and cases[-1][0] > depth: cases.pop()
        out.append(c); col = 0 if c == "\n" else col + 1
        i += 1
    return "".join(out)


def sh(cmd, limit=300, **kw):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=limit, **kw)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired: return 999, "", "timeout"


def one(a, env, tmp, seed):
    proj = os.path.join(tmp, "s%d" % seed); os.makedirs(proj + "/src"); os.makedirs(proj + "/ref"); shutil.copy(HERE + "/elm.json", proj)
    text = Gen(seed).program(); out = []
    open(proj + "/src/Main.fmn", "w").write("module Main exposing (main)\n\nimport Vector\n\n\ntype alias Vec =\n    Vector.Vector Int\n" + text.replace("TAIL(", "("))
    open(proj + "/ref/elm.json", "w").write(open(HERE + "/elm.json").read()); os.makedirs(proj + "/ref/src")
    open(proj + "/ref/src/Main.elm", "w").write("module Main exposing (main)\n\nimport Array as Vector\n\n\ntype alias Vec =\n    Vector.Array Int\n" + text.replace("TAIL(", "identity ("))
    rc, so, se = sh([a.elm_ref, "make", "src/Main.elm", "--output=m.js"], cwd=proj + "/ref", env=env)
    if rc: return [("skip", "seed %d: Elm does not take it: %s" % (seed, (so + se)[:700]))]
    rc, so, se = sh(["node", "--stack-size=900", "-e", "require('./m.js').Elm.Main.init()"], 20, cwd=proj + "/ref")
    if rc: return [("skip", "seed %d: the reference run: exit %d %s" % (seed, rc, se[:200]))]
    want = "".join(l for l in so.splitlines(True) if not l.startswith("Compiled in DEV mode"))
    copies = {}
    for tag in ["on", SW[seed % 5], "ALL"]:
        more = {"FIRMIANA_" + s: "1" for s in ([tag] if tag in SW else SW if tag == "ALL" else [])}
        rc, so, se = sh([a.elm, "make", "src/Main.fmn", "--output=%s.c" % tag, "--rc"], cwd=proj, env=dict(env, **more))
        if rc and "returns slots of another type" in so + se:          # finding 1 of the note: go on without LiftConst
            out.append(("known", "seed %d %s: finding 1 (a lifted slots call)" % (seed, tag)))
            rc, so, se = sh([a.elm, "make", "src/Main.fmn", "--output=%s.c" % tag, "--rc"], cwd=proj, env=dict(env, FIRMIANA_NO_LIFT="1", **more))
        if rc and tag in ("NO_INLINEMATCH", "ALL") and "reference pattern variable of a struct field" in so + se: out.append(("known", "seed %d %s: finding 3 (the switch)" % (seed, tag))); continue
        if rc: out.append(("bad", "seed %d %s does not compile: %s" % (seed, tag, (so + se)[-900:]))); continue
        for what, cc, fl in ([("asan", "gcc", SAN), ("clang", "clang", ["-O2"])] if tag == "on" else [("gcc", "gcc", ["-O1"])]):
            rc, so, se = sh([cc] + CC + fl + [tag + ".c", "-o", tag + what, "-lm", "-lpthread"], cwd=proj)
            if rc: out.append(("bad", "seed %d %s %s: C compiler: %s" % (seed, tag, what, se[:500]))); continue
            rc, so, se = sh(["./" + tag + what], 60, cwd=proj, env=env)
            if rc or so != want or " live 0 " not in se:
                d = next((i for i, (x, y) in enumerate(zip(so.splitlines(), want.splitlines())) if x != y), -1)
                out.append(("bad", "seed %d %s %s: exit %d, line %d of %d, %s" % (seed, tag, what, rc, d, want.count("\n"), se[-500:])))
            else: out.append(("ok", ""))
            m = re.search(r"allocs.* vec_copy (\d+)", se); copies[tag] = int(m.group(1)) if m else None
    if copies.get("on") is not None:
        for t, c in copies.items():
            if c is not None and copies["on"] > c: out.append(("note", "seed %d: %d vector copies, %d with %s" % (seed, copies["on"], c, t)))
    if not a.keep: shutil.rmtree(proj)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--seeds", default="1-20"); ap.add_argument("--keep")
    a = ap.parse_args(); a.elm = os.path.abspath(a.elm); a.elm_ref = os.path.abspath(a.elm_ref)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env["ELM_HOME"] = os.path.abspath(a.elm_home); env["ASAN_OPTIONS"] = "detect_leaks=1"
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="clo-fuzz-", dir=a.keep or os.environ.get("TMPDIR"))
    lo, hi = map(int, a.seeds.split("-")); n = {"ok": 0, "bad": 0, "skip": 0, "note": 0, "known": 0}
    with cf.ThreadPoolExecutor(2) as ex:
        for rs in ex.map(lambda s: one(a, env, tmp, s), range(lo, hi + 1)):
            for k, m in rs:
                n[k] += 1
                if k != "ok": print(k.upper() + " " + m.replace("\n", " | "), flush=True)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("clo-fuzz: %(ok)d ok, %(bad)d failures, %(skip)d skipped, %(note)d with more copies, %(known)d known findings" % n)
    return 1 if n["bad"] else 0


if __name__ == "__main__": sys.exit(main())
