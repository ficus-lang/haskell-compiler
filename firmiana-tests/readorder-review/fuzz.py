#!/usr/bin/env python3
"""REV-2: random programs of updates of nested records, records in vectors, and reads next to (or after) the use that consumes the value.

  python3 firmiana-tests/readorder-review/fuzz.py --elm B --elm-ref bin/elm0193 --elm-home H --seeds 1-20 [--minutes 10] [--wasm] [--refuse] [--keep DIR]

Each seed is one module: random record types (nested, with vectors, closures, strings, lists, Maybe), functions over them and loops. Every
function gets a value that nothing else holds, and one that is printed again afterwards. The reference is Elm 0.19.3 under node with
firmiana-tests/vecshim (loops call themselves through `identity`: Elm's own share the variables of closures between the steps). The C with the passes must print the
same with ASan + UBSan (clang -O0), FMN_DROP_ALL and FMN_CHECK (TinyC), every fourth seed also gcc -O2, clang -O2 or WASM, with 0 objects live; so must the C with one off switch, or all of them (by the seed). A program refused by finding 1 or 2 of the note
(a moved read in another; not the program that was given) is tried again with the body of the refused function replaced by one of its parameters or a constant: `known`. `note`: more objects are copied than with the switch.
Run it inside one memory-limited scope. Last line: `readorder-fuzz: N ok, M failures, K skipped ..`."""
import argparse, concurrent.futures as cf, os, random, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
SW = ["NO_READORDER", "NO_NESTREAD", "NO_LETREAD", "NO_RECCOPY", "NO_COLD_STORE", "NO_TAKE", "NO_LEAFSPLIT", "ALL"]
CC = ["-std=gnu99", "-w", "-ffp-contract=off", "-DFMN_STATS"]
SAN = ["-O0", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL"]
CASES = 12

NAMES = ["a", "b", "n", "p", "q", "bag", "pos", "items", "turns", "zlen", "inner", "o", "names", "xs", "ws", "more", "count", "tag"]
PRELUDE = '''

type Term
    = Term (Vector Int) Int
    | Pair Term Term
    | Leaf String


log : String -> a -> a
log =
    Debug.log


tap : Int -> Int -> Int
tap k n =
    log ("t" ++ String.fromInt k) n


low : Int -> Int
low n =
    modBy 1009 n


boom : Int -> Int
boom n =
    if n > 100000 then
        boom (n + 1)

    else
        Debug.todo "boom"


at : Int -> Vector Int -> Int
at i v =
    case Vector.get i v of
        Just x ->
            x

        Nothing ->
            -1


sumV : Vector Int -> Int
sumV v =
    Vector.foldl (+) 0 v


add : Int -> Vector Int -> Vector Int
add x v =
    if Vector.length v > 7 then
        Vector.set (modBy 7 x) x v

    else
        Vector.push x v


addS : Int -> Vector Int -> ( Vector Int, Int )
addS x v =
    ( Vector.push x v, Vector.length v + x )


flip : Term -> Term
flip t =
    case t of
        Pair a b ->
            Pair (flip b) (flip a)

        Term v n ->
            Term (add n v) (n + Vector.length v)

        Leaf s ->
            Leaf (String.left 9 (s ++ "."))


size : Term -> Int
size t =
    case t of
        Pair a b ->
            size a + size b

        Term v n ->
            Vector.length v + n

        Leaf s ->
            String.length s


cut : List a -> List a
cut xs =
    List.take 6 xs
'''


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed); self.n = 0; self.funs = []; self.shows = {}; self.out = []; self.taps = 0; self.recs = []; self.bodies = {}

    def name(self, p="x"): self.n += 1; return "%s%d" % (p, self.n)

    # TYPES: I F S C B V(t) L(t) M(t) T(a,b) R(k) G (Int -> Int) X (Term)
    def ty(self, t, top=True):
        if t[0] == "R": return "R%d" % t[1]
        s = {"I": "Int", "F": "Float", "S": "String", "C": "Char", "B": "Bool", "X": "Term"}.get(t[0])
        if s: return s
        s = {"V": "Vector ", "L": "List ", "M": "Maybe "}.get(t[0])
        if s: s += self.ty(t[1], False)
        elif t[0] == "T": return "( %s, %s )" % (self.ty(t[1]), self.ty(t[2]))
        else: s = "Int -> Int"
        return s if top else "(" + s + ")"

    def scalar(self): return (self.r.choice("IIIFSCB"),)

    def small(self):
        r = self.r; x = r.random()
        if x < 0.35: return self.scalar()
        if x < 0.62: return ("V", ("I",))
        if x < 0.70: return ("V", self.scalar())
        if x < 0.75: return ("L", ("I",))
        if x < 0.80: return ("M", ("V", ("I",)))
        if x < 0.85: return ("G",)
        if x < 0.92: return ("X",)
        return ("T", ("V", ("I",)), ("I",))

    def field(self, k):
        r = self.r; x = r.random()
        if k and x < 0.38: return ("R", r.randrange(k))
        if k and x < 0.58: return ("V", ("R", r.randrange(k)))
        return self.small()

    def records(self):
        r = self.r
        for k in range(r.randint(3, 5)):
            names = r.sample(NAMES, r.choice([1, 2, 2, 3, 3, 3, 4, 5, 7]))
            fs = [(n, self.field(k)) for n in names]
            if not any(self.heavy(t) for _, t in fs) and r.random() < 0.7: fs[0] = (fs[0][0], ("V", ("I",)))
            self.recs.append(fs)
            self.out.append("type alias R%d =\n    { %s }\n" % (k, ", ".join("%s : %s" % (n, self.ty(t)) for n, t in fs)))

    def heavy(self, t): return t[0] in "VLXRMTG"

    def data(self):
        r = self.r; x = r.random()
        if x < 0.5: return ("R", r.randrange(len(self.recs)))
        if x < 0.75: return ("V", ("R", r.randrange(len(self.recs))))
        return self.small()

    def eqable(self, t):
        if t[0] == "G": return False
        if t[0] == "R": return all(self.eqable(u) for _, u in self.recs[t[1]])
        return all(self.eqable(u) for u in t[1:] if isinstance(u, tuple))

    # the paths of a variable
    def paths(self, n, t, d=3):
        ps = [(n, t)]
        if t[0] == "R" and d:
            for f, u in self.recs[t[1]]: ps += self.paths(n + "." + f, u, d - 1)
        return ps

    def bind(self, sc, *vs): return sc + [p for n, t in vs for p in self.paths(n, t)]

    def leaf(self, t):
        r = self.r; k = t[0]
        if k == "I": return str(r.randint(0, 9))
        if k == "F": return r.choice(["0.5", "2.25", "1.0e-3", "7.0"])
        if k == "S": return '"%s"' % r.choice(["", "a", "bc", "xyz"])
        if k == "C": return "'%s'" % r.choice("abz")
        if k == "B": return r.choice(["True", "False"])
        if k == "G": return "(\\%s -> %s + %d)" % ((self.name("g"),) + ("g%d" % self.n, r.randint(0, 9)))
        if k == "X": return "(Term (Vector.fromList [ %d ]) %d)" % (r.randint(0, 9), r.randint(0, 9)) if r.random() < 0.6 else '(Leaf "l")'
        if k == "V": return "(Vector.fromList [ %s ])" % ", ".join(self.leaf(t[1]) for _ in range(r.randint(1, 3)))
        if k == "L": return "[ %s ]" % ", ".join(self.leaf(t[1]) for _ in range(r.randint(1, 3)))
        if k == "M": return "(Just %s)" % self.leaf(t[1]) if r.random() < 0.7 else "Nothing"
        if k == "T": return "( %s, %s )" % (self.leaf(t[1]), self.leaf(t[2]))
        return "{ %s }" % ", ".join("%s = %s" % (f, self.leaf(u)) for f, u in self.recs[t[1]])

    def some(self, t, sc):
        vs = [n for n, u in sc if u == t]
        return self.r.choice(vs[-14:]) if vs else None

    # the scope with the paths of the variable of `v` again at the end, where `some` looks first
    def near(self, v, sc):
        root = v.split(".")[0] if v else None
        return sc + [p for p in sc if p[0].split(".")[0] == root] * 2

    # an expression; `d`: depth
    def e(self, t, d, sc):
        r = self.r; v = self.some(t, sc)
        if v and (d <= 0 or r.random() < 0.28): return v
        if d <= 0: return self.leaf(t)
        opts = [self.build] * 6 + [self.iff, self.let, self.let, self.callf, self.callf, self.match, self.match]
        for _ in range(5):
            x = r.choice(opts)(t, d, sc)
            if x: return x
        return self.build(t, d, sc)

    def build(self, t, d, sc):
        r = self.r; k = t[0]; e = lambda u: self.e(u, d - 1, sc); v = self.some(t, sc)
        if k == "I": return self.int(d, sc)
        if k == "F": return r.choice(["(%s + 0.5)" % e(t), "(toFloat %s)" % e(("I",)), "(%s * 0.5)" % e(t)])
        if k == "S": return r.choice(["(String.left 9 (%s ++ %s))" % (e(t), e(t)), "(String.fromInt %s)" % e(("I",))])
        if k == "C": return "(if %s then %s else %s)" % (self.cond(d, sc), e(t), e(t))
        if k == "B": return "(" + self.cond(d, sc) + ")"
        if k == "G": return "(\\%s -> low (%s + %s))" % ((self.name("g"),) + ("g%d" % self.n, self.e(("I",), 1, sc)))
        if k == "X": return r.choice(["(flip %s)" % e(t), "(Pair %s %s)" % (e(t), e(t)), "(Term %s %s)" % (e(("V", ("I",))), e(("I",)))])
        if k == "L": return r.choice(["(cut (%s :: %s))" % (e(t[1]), e(t)), "(cut (Vector.toList %s))" % e(("V", t[1]))])
        if k == "M": return "(Just %s)" % e(t[1])
        if k == "T":
            if t == ("T", ("V", ("I",)), ("I",)) and r.random() < 0.5: return "(addS %s %s)" % (e(("I",)), e(("V", ("I",))))
            near = self.near(v or self.some(t[1], sc), sc)
            return "( %s, %s )" % (self.build(t[1], d - 1, near) if t[1][0] in "VR" else e(t[1]), self.e(t[2], d - 1, near))
        if k == "V":
            u = t[1]; a = v or e(t); x = r.random()
            if x < 0.45: return "(Vector.push %s %s)" % (e(u), a)
            if x < 0.65: return "(Vector.set %s %s %s)" % (self.index(sc), e(u), a)
            if x < 0.80:
                n = self.name("u"); return "(Vector.update %s (\\%s -> %s) %s)" % (self.index(sc), n, self.e(u, d - 1, self.bind(sc, (n, u), (n, u))), a)
            if x < 0.86: return "(Vector.swap %s %s %s)" % (self.index(sc), self.index(sc), a)
            if u == ("I",): return "(add %s %s)" % (e(u), a)
            if x < 0.93: n = self.name("m"); return "(Vector.map (\\%s -> %s) %s)" % (n, self.e(u, 1, self.bind(sc, (n, u))), a)
            return "(Vector.slice 0 5 %s)" % a
        # a record: an update of a variable (often of a path in one), or a new one
        fs = self.recs[t[1]]
        if r.random() < 0.8:
            o = v or e(t); pre = ""
            if not re.fullmatch(r"[a-z]\w*", o): n = self.name("o"); pre = "let %s = %s in " % (n, o); o = n; sc = self.bind(sc, (o, t))
            own = self.bind([], (o, t))
            some = r.sample(fs, r.randint(1, len(fs)))
            return "(%s{ %s | %s })" % (pre, o, ", ".join("%s = %s" % (f, self.e(u, d - 1, sc + own + own)) for f, u in some))
        return "{ %s }" % ", ".join("%s = %s" % (f, e(u)) for f, u in fs)

    def index(self, sc): r = self.r; return r.choice(["0", "0", "1", "2", "-1", "7", self.some(("I",), sc) or "0"])

    def vec(self, sc):
        vs = [n for n, u in sc if u[0] == "V"]
        return self.r.choice(vs[-14:]) if vs else None

    def int(self, d, sc):
        r = self.r; e = lambda u: self.e(u, d - 1, sc); x = r.random(); v = self.vec(sc)
        if v and x < 0.35: return "(Vector.length %s)" % v
        if x < 0.45: return "(at %s %s)" % (self.index(sc), e(("V", ("I",))))
        if x < 0.55: self.taps += 1; return "(tap %d %s)" % (self.taps, e(("I",)))
        if x < 0.62: c = self.cond(d, sc); return "(if %s then low %s else if %s then %s else boom 1)" % (c, e(("I",)), "not (%s)" % c, e(("I",)))
        if x < 0.68: a = e(("I",)); return "(modBy (%s * %s + 1) %s)" % (a, a, e(("I",)))
        if x < 0.72: return "(size %s)" % e(("X",))
        if x < 0.76: return "(String.length %s)" % e(("S",))
        if x < 0.80: return "(%s %s)" % (e(("G",)), e(("I",)))
        if x < 0.84: return "(sumV %s)" % e(("V", ("I",)))
        return "(low (%s %s %s))" % (e(("I",)), r.choice("+-*"), e(("I",)))

    def cond(self, d, sc):
        r = self.r; x = r.random(); v = self.vec(sc)
        if v and x < 0.4: return "Vector.length %s > %d" % (v, r.randint(0, 3))
        if x < 0.5 and d > 1: return "(%s) %s (%s)" % (self.cond(d - 1, sc), r.choice(["&&", "||"]), self.cond(d - 1, sc))
        if x < 0.58:
            ts = [u for n, u in sc if self.eqable(u)]
            if ts: t = r.choice(ts); return "%s == %s" % (self.e(t, d - 1, sc), self.e(t, 0, sc))
        return "%s %s %d" % (self.e(("I",), d - 1, sc), r.choice(["<", ">", "=="]), r.randint(0, 9))

    def iff(self, t, d, sc): return "(if %s then %s else %s)" % (self.cond(d, sc), self.e(t, d - 1, sc), self.e(t, d - 1, sc))

    def let(self, t, d, sc):
        r = self.r; ps = [p for p in sc if self.heavy(p[1])]
        u = r.choice(ps)[1] if ps and r.random() < 0.7 else self.data()
        n = self.name("w"); near = self.near(self.some(u, sc), sc)
        return "(let %s = %s in %s)" % (n, self.build(u, d - 1, near) if u[0] in "VR" else self.e(u, d - 1, near), self.e(t, d - 1, self.bind(near, (n, u))))

    def match(self, t, d, sc):
        r = self.r; x = r.random(); g = lambda *vs: self.e(t, d - 1, self.bind(sc, *vs))
        # get, then set of the element at the same index (or not)
        vs = [(n, u) for n, u in sc if u[0] == "V" and self.heavy(u[1])]
        if x < 0.6 and (t[0] == "V" or r.random() < 0.5):
            own = [p for p in vs if p[1] == t]
            if own or vs:
                n, u = r.choice(own or vs); i = self.index(sc); a = self.name("e"); sc2 = self.bind(sc, (a, u[1]), (a, u[1]))
                if u == t:
                    s = lambda: "(Vector.set %s %s %s)" % (i if r.random() < 0.85 else self.index(sc), self.e(u[1], d - 1, sc2), n)
                    just = s() if r.random() < 0.6 else "(if %s then %s else %s)" % (self.cond(d - 1, sc2), s(), r.choice([s, s, lambda: self.leaf(t), lambda: n])())
                    if r.random() < 0.2: w = self.name("w"); just = "(let %s = %s in %s)" % (w, self.e(u[1], d - 1, sc2), "Vector.set %s %s %s" % (i, w, n))
                else: just = self.e(t, d - 1, sc2)
                return "(case Vector.get %s %s of\n\x01Just %s -> %s\n\x01Nothing -> %s)" % (i, n, a, just, n if u == t else self.e(t, d - 1, sc))
        if x < 0.75: a, b, c = self.name("v"), self.name("n"), self.name("l"); return "(case %s of\n\x01Term %s %s -> %s\n\x01Pair %s _ -> %s\n\x01Leaf %s -> %s)" % (self.e(("X",), d - 1, sc), a, b, g((a, ("V", ("I",))), (b, ("I",))), a + "t", g((a + "t", ("X",))), c, g((c, ("S",))))
        if x < 0.84: a, b = self.name("v"), self.name("n"); u = self.data(); return "(let ( %s, %s ) = %s in %s)" % (a, b, self.e(("T", u, ("I",)), d - 1, sc), g((a, u), (b, ("I",))))
        rs = [(n, u) for n, u in sc if u[0] == "R"]; roots = {n.split(".")[0] for n, _ in sc}
        if rs and x < 0.96:       # a record pattern: its variables have the names of the fields, also in an inlined copy
            n, u = r.choice(rs); fs = [f for f in self.recs[u[1]] if f[0] not in roots]
            if fs: return "(let { %s } = %s in %s)" % (", ".join(f for f, _ in fs), self.e(u, d - 1, sc) if r.random() < 0.5 else n, g(*(fs + fs)))
        ms = [(n, u) for n, u in sc if u[0] == "M"]
        if not ms: return None
        n, u = r.choice(ms); a = self.name("j"); return "(case %s of\n\x01Just %s -> %s\n\x01Nothing -> %s)" % (n, a, g((a, u[1])), g())

    def callf(self, t, d, sc):
        fs = [f for f in self.funs if f[2] == t]
        if not fs: return None
        f, ps, _ = self.r.choice(fs)
        return "(%s %s)" % (f, " ".join(self.e(u, d - 1, sc) for u in ps))

    def show(self, t):
        k = t[0]
        if k in "IFSCB": return {"I": "String.fromInt", "F": "String.fromFloat", "S": "identity", "C": "String.fromChar", "B": "showB"}[k]
        if k == "G": return "showG"
        if k == "X": return "showX"
        if t in self.shows: return self.shows[t]
        n = "show%d" % len(self.shows); self.shows[t] = n
        if k == "V": b = '"V" ++ String.join "," (List.map %s (Vector.toList x)) ++ ";"' % self.show(t[1])
        elif k == "L": b = '"[" ++ String.join "," (List.map %s x) ++ "]"' % self.show(t[1])
        elif k == "M": b = 'case x of\n        Just y -> "J(" ++ %s y ++ ")"\n        Nothing -> "N"' % self.show(t[1])
        elif k == "T": b = '"(" ++ %s (Tuple.first x) ++ "," ++ %s (Tuple.second x) ++ ")"' % (self.show(t[1]), self.show(t[2]))
        else: b = '"{" ++ ' + ' ++ "," ++ '.join("%s x.%s" % (self.show(u), f) for f, u in self.recs[t[1]]) + ' ++ "}"'
        self.out.append("%s : %s -> String\n%s x =\n    %s\n" % (n, self.ty(t), n, b)); return n

    def define(self, name, ps, t, body):
        self.bodies[name] = next((n for n, u in ps if u == t), None) or self.leaf(t)
        self.out.append("%s : %s\n%s %s =\n    \x02%s\x03%s\x04\n" % (name, " -> ".join([self.ty(u, False) for _, u in ps] + [self.ty(t)]), name, " ".join(n for n, _ in ps), name, body))

    def function(self):
        r = self.r; f = self.name("fn")
        ps = [(self.name("a"), self.data()) for _ in range(r.randint(1, 3))]
        t = r.choice(ps)[1] if r.random() < 0.65 else ("T", r.choice(ps)[1], ("I",)) if r.random() < 0.6 else self.data()
        sc = self.bind([], *ps)
        self.define(f, ps, t, self.e(t, r.choice([1, 2, 2, 3, 3, 4]), sc)); self.funs.append((f, [u for _, u in ps], t))

    def loop(self):
        r = self.r; f = self.name("lp"); i = self.name("i")
        ps = [(i, ("I",))] + [(self.name("a"), self.data()) for _ in range(r.randint(1, 2))]
        t = r.choice(ps[1:])[1]; sc = self.bind([], *ps)
        call = lambda s: "TAIL(%s (%s - 1) %s)" % (f, i, " ".join(self.e(u, 2, s) for _, u in ps[1:]))
        lets, s = [], sc
        for _ in range(r.randint(0, 2)): u = r.choice(ps[1:])[1]; n = self.name("w"); lets.append("            %s = %s" % (n, self.e(u, 2, s))); s = self.bind(s, (n, u))
        step = call(s) if r.random() < 0.6 else "(if %s then %s else %s)" % (self.cond(1, s), call(s), call(s))
        self.define(f, ps, t, "if %s <= 0 then\n        %s\n\n    else\n        %s%s" % (i, self.e(t, 1, sc), "let\n" + "\n".join(lets) + "\n        in\n        " if lets else "", step))
        return f, ps, t

    def program(self):
        r = self.r; self.records(); shown = []
        self.out.append('showB : Bool -> String\nshowB b =\n    if b then "T" else "F"\n'); self.out.append("showG : (Int -> Int) -> String\nshowG g =\n    String.fromInt (g 3)\n")
        self.out.append('showX : Term -> String\nshowX t =\n    case t of\n        Term v n -> "X" ++ String.join "," (List.map String.fromInt (Vector.toList v)) ++ ":" ++ String.fromInt n\n        Pair a b -> "<" ++ showX a ++ "," ++ showX b ++ ">"\n        Leaf s -> s\n')
        for _ in range(CASES):
            if r.random() < 0.3: f, ps, t = self.loop(); ps = [("i", ("N",))] + ps[1:]
            else: self.function(); f, us, t = self.funs[-1]; ps = [("", u) for u in us]
            arg = lambda u: str(r.randint(0, 4)) if u == ("N",) else self.leaf(u) if u[0] in "IFSCBG" or r.random() < 0.5 else self.e(u, 1, [])
            shown.append("_ = log \"%s\" (%s (%s %s))" % (f, self.show(t), f, " ".join(arg(u) for _, u in ps)))
            ks = [self.name("k") for _ in ps]
            for k, (_, u) in zip(ks, ps): shown.append("%s = %s" % (k, arg(u)))
            shown.append("_ = log \"%s\" (%s (%s %s))" % (f, self.show(t), f, " ".join(ks)))
            for k, (_, u) in zip(ks, ps):
                if u != ("N",) and self.heavy(u): shown.append("_ = log \"kept\" (%s %s)" % (self.show(u), k))
        main = "\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init = \\_ -> ( run (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n"
        run = "\n\nrun : () -> ()\nrun _ =\n    let\n" + "\n".join("        " + s for s in shown) + "\n    in\n    ()\n"
        return "\n\n".join(self.out) + run + main


def finish(text, g, without=()):
    """the program; the functions in `without` get a trivial body"""
    text = re.sub("\x02(\\w+)\x03(.*?)\x04", lambda m: g.bodies[m[1]] if m[1] in without else m[2], text, flags=re.S)
    return "module Main exposing (main)\n\nimport Vector exposing (Vector)\n" + PRELUDE + "\n\n" + layout(text)


def layout(text):
    """alternatives (marked by \\x01) go on lines of their own, indented by the column of their `case`"""
    out, col, i, depth, cases = [], 0, 0, 0, []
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
        out.append(c); col = 0 if c == "\n" else col + 1; i += 1
    return "".join(out)


def sh(cmd, limit=300, **kw):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=limit, **kw)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired: return 999, "", "timeout"


def reference(a, env, proj, text):
    open(proj + "/ref/src/Main.elm", "w").write(text.replace("TAIL(", "identity ("))
    rc, so, se = sh([a.elm_ref, "make", "src/Main.elm", "--output=m.js"], cwd=proj + "/ref", env=env)
    if rc: return None, "Elm does not take it: " + (so + se)[:900]
    rc, so, se = sh(["node", "--stack-size=900", "-e", "require('./m.js').Elm.Main.init()"], 20, cwd=proj + "/ref")
    if rc: return None, "the reference run: exit %d %s" % (rc, se[:200])
    return "".join(l for l in so.splitlines(True) if not l.startswith("Compiled in DEV mode")), None


def one(a, env, tmp, seed):
    if a.minutes and time.time() - a.t0 > 60 * a.minutes: return [("late", "")]
    proj = os.path.join(tmp, "s%d" % seed); os.makedirs(proj + "/src"); os.makedirs(proj + "/ref/src")
    for d in (proj, proj + "/ref"): shutil.copy(HERE + "/elm.json", d)
    shutil.copy(os.path.join(HERE, "..", "vecshim", "Vector.elm"), proj + "/ref/src")
    g = Gen(seed); raw = g.program(); out = []; without = []; copies = {}
    text = finish(raw, g); want, why = reference(a, env, proj, text)
    if want is None: return [("skip", "seed %d: %s" % (seed, why))]
    sw = SW[seed % len(SW)]
    drop = ("dropall", "tcc", ["-DFMN_DROP_ALL"]); every = [("asan", "clang", SAN), drop, ("check", "tcc", ["-DFMN_CHECK"])]
    if seed % 4 == 0: every.append([("clangO2", "clang", ["-O2"]), ("gccO2", "gcc", ["-O2"]), ("dropO1", "gcc", ["-O1", "-DFMN_DROP_ALL"]), ("wasm", "wasm", ["-O2"])][seed // 4 % (4 if a.wasm else 3)])
    for tag in ["on"] if a.refuse else ["on", sw]:
        more = {"FIRMIANA_" + s: "1" for s in (SW[:-1] if tag == "ALL" else [tag] if tag != "on" else [])}
        for _ in range(8):
            open(proj + "/src/Main.fmn", "w").write(text.replace("TAIL(", "("))
            rc, so, se = sh([a.elm, "make", "src/Main.fmn", "--output=%s.c" % tag, "--rc"], cwd=proj, env=dict(env, **more))
            m = re.search(r"rc check: \S*Main\.(\w+?)(?:[~$.]\S*)?: read order: (\S+ has another moved read in it|with the reads put back)", so + se) if rc else None
            if not m: break
            out.append(("known", "seed %d %s: finding %d in %s" % (seed, tag, 1 if "another" in m[2] else 2, m[1])))
            if m[1] in without or m[1] not in g.bodies: break
            without.append(m[1]); text = finish(raw, g, without); want, why = reference(a, env, proj, text)
            if want is None: return out + [("skip", "seed %d: %s" % (seed, why))]
        if m: continue
        if rc: out.append(("bad", "seed %d %s does not compile: %s" % (seed, tag, re.sub(r"(Verifying|Compiling)[^\n]*", "", so + se)[-900:]))); continue
        if a.refuse: out.append(("ok", "")); continue
        for what, cc, fl in (every if tag == "on" else [drop]):
            exe = "./" + tag + what
            if cc == "wasm": rc, so, se = sh([os.environ["WASI_SDK_PATH"] + "/bin/clang", "--target=wasm32-wasip1"] + CC + fl + [tag + ".c", "-o", exe, "-lm", "-Wl,-z,stack-size=8388608"], cwd=proj)
            else: rc, so, se = sh([cc] + CC + fl + [tag + ".c", "-o", exe, "-lm", "-lpthread"], cwd=proj)
            if rc: out.append(("bad", "seed %d %s %s: C compiler: %s" % (seed, tag, what, se[:500]))); continue
            rc, so, se = sh(["wasmtime", exe] if cc == "wasm" else [exe], 60, cwd=proj, env=env)
            live = re.search(r"0 bad, 0 live after the free", se) if "-DFMN_DROP_ALL" in fl else " live 0 " in se
            if rc or so != want or not live:
                d = next((i for i, (x, y) in enumerate(zip(so.splitlines(), want.splitlines())) if x != y), -1)
                out.append(("bad", "seed %d %s %s: exit %d, line %d of %d, %s" % (seed, tag, what, rc, d, want.count("\n"), se[-600:])))
            else: out.append(("ok", ""))
            m = re.search(r"copied (\d+) pap", se)
            if what == "dropall" and m: copies[tag] = (int(m[1]), len(without))
    if copies.get("on") and copies.get(sw) and copies["on"][1] == copies[sw][1] and copies["on"][0] > copies[sw][0]: out.append(("note", "seed %d: %d objects copied, %d with %s" % (seed, copies["on"][0], copies[sw][0], sw)))
    if not any(k in ("bad", "note") for k, _ in out): shutil.rmtree(proj)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--seeds", default="1-20"); ap.add_argument("--keep"); ap.add_argument("--minutes", type=float); ap.add_argument("-j", type=int, default=2); ap.add_argument("--wasm", action="store_true"); ap.add_argument("--refuse", action="store_true", help="only: does the compiler take the program?"); ap.add_argument("--print", action="store_true")
    a = ap.parse_args(); a.elm = os.path.abspath(a.elm); a.elm_ref = os.path.abspath(a.elm_ref); a.t0 = time.time()
    lo, hi = map(int, a.seeds.split("-"))
    if a.print: g = Gen(lo); print(finish(g.program(), g).replace("TAIL(", "(")); return 0
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env["ELM_HOME"] = os.path.abspath(a.elm_home); env["ASAN_OPTIONS"] = "detect_leaks=1"
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="ro-fuzz-", dir=a.keep or os.environ.get("TMPDIR"))
    n = dict.fromkeys(["ok", "bad", "skip", "known", "late", "note"], 0); ran = 0
    with cf.ThreadPoolExecutor(a.j) as ex:
        for rs in ex.map(lambda s: one(a, env, tmp, s), range(lo, hi + 1)):
            ran += all(k != "late" for k, _ in rs)
            for k, m in rs:
                n[k] += 1
                if k not in ("ok", "late"): print(k.upper() + " " + m.replace("\n", " | "), flush=True)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("readorder-fuzz: %d ok, %d failures, %d skipped, %d known findings, %d with more copies than without a pass; %d seeds in %d s" % (n["ok"], n["bad"], n["skip"], n["known"], n["note"], ran, time.time() - a.t0))
    return 1 if n["bad"] else 0


if __name__ == "__main__": sys.exit(main())
