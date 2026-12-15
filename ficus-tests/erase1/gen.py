"""gen.py -- random Elm programs for run.py: types with one constructor of one argument over fields of every class (also nested, with
parameters, recursive through List and Maybe, in records, tuples and other types), functions that take them apart, rebuild, compare, map
and loop over them, and the results printed. Plain Elm, so Elm's own output is the reference.

  python3 gen.py SEED > Main.elm"""
import os, random, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "destruct")); import letgen  # noqa: E402  (DESTRUCT-poly)

INT, FLOAT, STR, CHAR, BOOL, UNIT = [(n,) for n in ("Int", "Float", "String", "Char", "Bool", "()")]
SCALARS = [INT, FLOAT, STR, CHAR, BOOL, UNIT]
VAR = ("Var",)
PRELUDE = """

type Id a
    = Id a


get : Id a -> a
get (Id a) =
    a


mapId : (a -> b) -> Id a -> Id b
mapId f (Id a) =
    Id (f a)


same : a -> a
same a =
    a


first : a -> b -> a
first a _ =
    a


pipe : (a -> b) -> (b -> c) -> a -> c
pipe f g =
    f >> g
"""


def subst(t, a):
    if t == VAR: return a
    if t[0] == "Rec": return ("Rec", tuple((f, subst(x, a)) for f, x in t[1]))
    return (t[0],) + tuple(subst(x, a) if isinstance(x, tuple) else x for x in t[1:])


class G:
    def __init__(self, seed):
        self.r = random.Random(seed); self.n = 0
        self.types = {"Id": (True, [("Id", [VAR])])}     # name: (has a parameter, constructors with their fields)
        self.order = ["Id"]; self.funs = []; self.text = []

    def ch(self, *xs): return self.r.choice(xs)

    def fresh(self):
        self.n += 1; return "v%d" % self.n

    # types

    def show(self, t, atom=False):
        k = t[0]
        if k == "Var": return "a"
        if t in SCALARS: return k
        if k in ("List", "Maybe"): s = "%s %s" % (k, self.show(t[1], True))
        elif k == "Tup": return "( %s )" % ", ".join(self.show(x) for x in t[1:])
        elif k == "Rec": return "{ %s }" % ", ".join("%s : %s" % (f, self.show(x)) for f, x in t[1])
        elif k == "Fun": s = "%s -> %s" % (self.show(t[1], True), self.show(t[2], False))
        else:
            if len(t) == 2: return t[1]
            s = "%s %s" % (t[1], self.show(t[2], True))
        return "(%s)" % s if atom else s

    def type(self, d, var=False):
        if var and self.r.random() < .4: return VAR
        x = self.r.random()
        if d <= 0 or x < .25: return self.ch(*SCALARS)
        if x < .62 and self.order:
            n = self.ch(*self.order)
            return ("U", n, self.type(d - 1, var)) if self.types[n][0] else ("U", n)
        k = self.ch("List", "Maybe", "Tup", "Tup3", "Rec", "Fun")
        if k in ("List", "Maybe"): return (k, self.type(d - 1, var))
        if k == "Tup": return ("Tup", self.type(d - 1, var), self.type(d - 1, var))
        if k == "Tup3": return ("Tup", self.type(d - 1, var), self.type(d - 1, var), self.type(d - 1, var))
        if k == "Rec": return ("Rec", tuple((f, self.type(d - 1, var)) for f in ("p", "q", "r")[:self.ch(1, 2, 3)]))
        return ("Fun", INT, self.type(d - 1, var))

    def declare(self, i):
        x = self.r.random(); var = self.r.random() < .35; n = "T%d" % i
        if x < .72:       # one constructor, one argument
            f = self.type(2, var)
            if self.r.random() < .2:     # recursive
                me = ("U", n, VAR) if var else ("U", n)
                f = self.ch(("List", me), ("Maybe", ("Tup", f, me)), ("Rec", (("p", f), ("q", ("Maybe", me)))), ("Tup", f, ("List", me)))
            cs = [(n, [f])]
        else: cs = [(n + c, [self.type(1, var) for _ in range(self.ch(0, 1, 2))]) for c in ("A", "B", "C")[:self.ch(1, 2, 3)]]
        self.types[n] = (var, cs); self.order.append(n)
        self.text.append("type %s%s\n    = %s" % (n, " a" if var else "", "\n    | ".join(" ".join([c] + [self.show(f, True) for f in fs]) for c, fs in cs)))

    def ctors(self, t): return [(c, [subst(f, t[2]) if len(t) > 2 else f for f in fs]) for c, fs in self.types[t[1]][1]]

    def has_fun(self, t, seen=()):
        if t[0] == "Fun": return True
        if t[0] == "Rec": return any(self.has_fun(x, seen) for _, x in t[1])
        if t[0] == "U":
            if t[1] in seen: return len(t) > 2 and self.has_fun(t[2], seen)
            return any(self.has_fun(f, seen + (t[1],)) for _, fs in self.ctors(t) for f in fs)
        return any(self.has_fun(x, seen) for x in t[1:] if isinstance(x, tuple))

    # patterns that always match: (text, bindings)

    def pattern(self, t, d=3):
        x = self.r.random()
        if d > 0 and x < .75:
            if t[0] == "Tup":
                ps = [self.pattern(s, d - 1) for s in t[1:]]; return "( %s )" % ", ".join(p for p, _ in ps), sum((b for _, b in ps), [])
            if t[0] == "U" and len(self.ctors(t)) == 1:
                c, fs = self.ctors(t)[0]; return self.ctor_pattern(c, fs, d, t)
        if t == UNIT and x < .5: return "()", []
        if x > .95: return "_", []
        v = self.fresh(); return v, [(v, t)]

    def ctor_pattern(self, c, fs, d, whole):
        ps = [self.pattern(f, d - 1) for f in fs]; b = sum((b for _, b in ps), [])
        s = "(%s)" % " ".join([c] + [p for p, _ in ps]) if fs else c
        if self.r.random() < .2:
            v = self.fresh(); return "(%s as %s)" % (s, v), b + [(v, whole)]
        return s, b

    # expressions of type t, in parentheses where they need them

    def lit(self, t, env, d, ind):
        k = t[0]; e = lambda x: self.expr(x, env, d - 1, ind)
        if t == INT: return str(self.r.randint(0, 99)) if self.r.random() < .7 else "(-%d)" % self.r.randint(1, 9)
        if t == FLOAT: return self.ch("0.5", "1.25", "3", "3.0", "100.75", "(-2.5)")      # (`3` in a let pattern: cases/C17LetNumber.elm, DESTRUCT-poly)
        if t == STR: return self.ch('""', '"a"', '"xy z"', '"q\\"t"', '"é"')
        if t == CHAR: return self.ch("'a'", "'Z'", "'é'")
        if t == BOOL: return self.ch("True", "False")
        if t == UNIT: return "()"
        if d <= 0 and k in ("List", "Maybe") and t[1] in SCALARS and self.r.random() < .6:
            return "[ %s ]" % ", ".join(e(t[1]) for _ in range(self.ch(1, 2, 3))) if k == "List" else "(Just %s)" % e(t[1])
        if k == "List": return "[ %s ]" % ", ".join(e(t[1]) for _ in range(self.ch(1, 1, 2, 3))) if d > 0 and self.r.random() < .85 else "[]"
        if k == "Maybe": return "(Just %s)" % e(t[1]) if d > 0 and self.r.random() < .8 else "Nothing"
        if k == "Tup": return "( %s )" % ", ".join(e(x) for x in t[1:])
        if k == "Rec": return "{ %s }" % ", ".join("%s = %s" % (f, e(x)) for f, x in t[1])
        if k == "Fun":
            v = self.fresh(); return "(\\%s -> %s)" % (v, self.expr(t[2], env + [(v, t[1])], d - 1, ind))
        cs = self.ctors(t)
        if d <= 0: cs = [c for c in cs if len(c[1]) == min(len(x[1]) for x in cs)]
        c, fs = self.ch(*cs)
        if not fs: return c
        x = self.r.random()
        if len(fs) == 1 and x < .12: return "(%s <| %s)" % (c, e(fs[0]))
        if len(fs) == 1 and x < .2: return "(%s |> %s)" % (e(fs[0]), c)
        if len(fs) == 1 and x < .28: return "(pipe same %s %s)" % (c, e(fs[0]))
        return "(%s %s)" % (c, " ".join(e(f) for f in fs))

    def expr(self, t, env, d, ind):
        mine = [v for v, s in env if s == t]
        if mine and (d <= 0 or self.r.random() < .4): return self.ch(*mine)
        if d <= 0: return self.lit(t, env, 0, ind)
        e = lambda x, more=[]: self.expr(x, env + more, d - 1, ind + 8)
        sp = " " * ind; x = self.r.random()
        if x < .1: return "(if %s then %s else %s)" % (e(BOOL), e(t), e(t))
        if .1 <= x < .115:      # DESTRUCT-poly: functions, records and lists in a let pattern, used in a local function at two types
            other = self.type(1); ls, b = letgen.snippet(self.r, self.fresh, e(t), e(t), e(other))
            return "(\n%slet\n%s\n%sin\n%s%s)" % (sp, "\n\n".join("%s    %s" % (sp, l) for l in ls), sp, sp, b)
        if x < .22 and env:
            v, s = self.ch(*env)
            if s[0] in ("U", "Tup", "Maybe", "List") and s != t or s[0] == "U": return self.case(t, v, s, env, d, ind)
        if x < .3:
            s = self.type(2); p, b = self.pattern(s)
            if b or p.startswith("( ") or p.startswith("(T"): return "(\n%slet\n%s    %s =\n%s        %s\n%sin\n%s%s)" % (sp, sp, p, sp, e(s), sp, sp, e(t, b))
        if x < .4:
            fs = [f for f in self.funs if f[2] == t]
            if fs:
                n, ps, _ = self.ch(*fs); return "(%s %s)" % (n, " ".join(e(p) for p in ps))
        if x < .45: return "(get %s)" % e(("U", "Id", t))
        if x < .5:
            s = self.type(1); p, b = self.pattern(s); return "((\\%s -> %s) %s)" % (p, e(t, b), e(s))
        if x < .58:
            recs = [(v, f) for v, s in env if s[0] == "Rec" for f, u in s[1] if u == t]
            if recs: return "%s.%s" % self.ch(*recs)
        if x < .64 and t[0] == "Rec":
            rs = [v for v, s in env if s == t]
            if rs:
                f, u = self.ch(*t[1]); return "{ %s | %s = %s }" % (self.ch(*rs), f, e(u))
        if x < .7:
            fs = [v for v, s in env if s == ("Fun", INT, t)]
            if fs: return "(%s %s)" % (self.ch(*fs), e(INT))
        if x < .8 and t[0] == "List":
            s = self.type(1); p, b = self.pattern(s); return "(List.map (\\%s -> %s) %s)" % (p, e(t[1], b), e(("List", s)))
        if x < .8 and t[0] == "U" and t[1] == "Id":
            s = self.type(1); p, b = self.pattern(s); return "(mapId (\\%s -> %s) %s)" % (p, e(t[2], b), e(("U", "Id", s)))
        if x < .86:
            s = self.type(1); p, b = self.pattern(s); v = self.fresh()
            return "(List.foldl (\\%s %s -> %s) %s %s)" % (p, v, e(t, b + [(v, t)]), e(t), e(("List", s)))
        if x < .95:
            if t == INT: return self.ch("(%s + %s)" % (e(INT), e(INT)), "(modBy 1000 (%s * %s))" % (e(INT), e(INT)), "(String.length %s)" % e(STR),
                                        "(round %s)" % e(FLOAT), "(List.length %s)" % e(("List", self.type(1))))
            if t == FLOAT: return self.ch("(%s + %s)" % (e(FLOAT), e(FLOAT)), "(%s * 0.5)" % e(FLOAT), "(toFloat %s)" % e(INT))
            if t == STR: return self.ch("(String.left 30 (%s ++ %s))" % (e(STR), e(STR)), "(String.fromInt %s)" % e(INT), "(String.left 60 (Debug.toString %s))" % e(self.type(2)))
            if t == BOOL:
                s = self.type(2)
                if not self.has_fun(s): return "(%s %s %s)" % (e(s), self.ch("==", "/="), e(s))
                return "(%s < %s)" % (e(INT), e(INT))
            if t[0] == "Maybe":
                s = self.type(1); p, b = self.pattern(s); return "(Maybe.map (\\%s -> %s) %s)" % (p, e(t[1], b), e(("Maybe", s)))
        return self.lit(t, env, d, ind)

    def case(self, t, v, s, env, d, ind):
        sp = " " * ind; arms = []
        if s[0] == "U":
            for c, fs in self.ctors(s):
                p, b = self.ctor_pattern(c, fs, 2, s) if self.r.random() < .5 else (None, None)
                if p is None:
                    vs = [self.fresh() for _ in fs]; p, b = " ".join([c] + vs), list(zip(vs, fs))
                if p.startswith("(") and p.endswith(")") and " as " not in p: p = p[1:-1]
                arms.append((p, b))
            if len(arms) == 1 and arms[0][1] and self.r.random() < .5:      # a literal first
                c, fs = self.ctors(s)[0]
                if fs == [INT]: arms.insert(0, ("%s %d" % (c, self.r.randint(0, 5)), []))
                elif fs == [STR]: arms.insert(0, ('%s "a"' % c, []))
                elif fs and fs[0][0] == "Maybe": arms.insert(0, (" ".join([c, "Nothing"] + ["_"] * (len(fs) - 1)), []))
                elif fs and fs[0][0] == "List": arms.insert(0, (" ".join([c, "[]"] + ["_"] * (len(fs) - 1)), []))
        elif s[0] == "Tup": arms = [self.pattern(s)]
        elif s[0] == "Maybe":
            p, b = self.pattern(s[1]); arms = [("Nothing", []), ("Just " + p, b)]
        else:
            p, b = self.pattern(s[1]); w = self.fresh(); arms = [("[]", []), ("%s :: %s" % (p, w), b + [(w, s)])]
        return "(case %s of\n%s)" % (v, "\n\n".join("%s%s ->\n%s    %s" % (sp, p, sp, self.expr(t, env + b, d - 1, ind + 8)) for p, b in arms))

    def function(self, i):
        ps = [self.type(2) for _ in range(self.ch(1, 1, 2, 3))]; n = "f%d" % i
        t = ps[0] if self.r.random() < .4 else self.type(2)
        pats = [self.pattern(p) for p in ps]
        body = self.expr(t, sum((b for _, b in pats), []), 4, 8)
        self.text.append("%s : %s\n%s %s =\n    %s" % (n, " -> ".join(self.show(p, p[0] == "Fun") for p in ps + [t]), n, " ".join(p for p, _ in pats), body))
        self.funs.append((n, ps, t))
        if len(ps) == 1 and ps[0] == t:       # a loop over it
            self.text.append("loop%d : Int -> %s -> %s\nloop%d n x =\n    if n <= 0 then\n        x\n\n    else\n        loop%d (n - 1) (%s x)" % (i, self.show(t, t[0] == "Fun"), self.show(t), i, i, n))
            self.funs.append(("loop%d (modBy 4 3)" % i, ps, t))

    def program(self):
        for i in range(self.r.randint(4, 8)): self.declare(i)
        for i in range(self.r.randint(5, 9)): self.function(i)
        out = []
        for n, ps, t in self.funs:
            for _ in range(2):
                call = "(%s %s)" % (n, " ".join(self.expr(p, [], 3, 16) for p in ps))
                out.append("Debug.toString %s" % call)
            if not self.has_fun(t): out.append("Debug.toString (%s == %s)" % (call, self.expr(t, [], 2, 16)))
        return ("module Main exposing (main)" + PRELUDE + "\n\n" + "\n\n\n".join(self.text) + "\n\n\nout : List String\nout =\n    [ "
                + "\n    , ".join(out) + "\n    ]\n\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init = \\_ -> let _ = List.map (Debug.log \"out\") out in ( (), Cmd.none )\n"
                "        , update = \\_ m -> ( m, Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")


def program(seed): return G(seed).program()


if __name__ == "__main__": sys.stdout.write(program(int(sys.argv[1])))
