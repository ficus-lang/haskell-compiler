"""gen.py -- random Elm programs for run.py (DESTRUCT-poly): let patterns that bind functions, records, lists and numbers with polymorphic
types, used directly, in local functions (also recursive ones), on the right hand side of other let patterns, and at one to three types.
Plain Elm, so Elm's own output is the reference.

  python3 gen.py SEED > Main.elm

`snippet` gives one such let as an expression of a given type, for the generators of erase1 and liftconst."""
import random, sys

PRELUDE = """

type Box a
    = Box a Int


type One a
    = One a


type alias Ops a =
    { add : a -> a -> a, zero : a }


ops : Ops number
ops =
    { add = \\a b -> a + b, zero = 0 }


app : (a -> b) -> a -> b
app f a =
    f a
"""

# values by type; `n` is an Int parameter of every function
VALS = {"Int": ["n", "(n + 1)", "(n * 3)", "(String.length s)"], "Float": ["0.5", "2.25", "(toFloat n / 4)", "(-1.5)"], "String": ["s", '"b"', '(s ++ "q")'],
        "List": ["[ n ]", "[ n, 7 ]", "[]"], "Rec": ['{ a = n, b = "r" }', '{ a = 2, b = s }'], "Tup": ["( n, 0.5 )", "( 4, 1.25 )"], "Bool": ["(n > 1)", "True"],
        "Char": ["'c'"], "Strs": ["[ s ]", '[ "u", s ]'], "Box": ["(Box n 1)"], "One": ["(One 1.5)", "(One 0.25)"], "Unit": ["()"]}
ANY = list(VALS); NUM = ["Int", "Float"]; COMP = ["Int", "Float", "String", "Char", "Tup", "Strs"]; APP = ["String", "List", "Strs"]; EQ = [t for t in ANY]

# atoms: (kind of the type variable, right hand side, uses as functions of the name and of one or two values). K: a small whole number
ATOMS = {
    "ident": (ANY, ["\\x -> x", "\\x -> app (\\y -> y) x"], ["{f} {a}", "{f} ({f} {a})", "( {f} {a}, {f} {b} )"]),
    "single": (ANY, ["\\x -> [ x ]", "\\x -> x :: []"], ["{f} {a}", "{f} {a} ++ {f} {b}"]),
    "pair": (ANY, ["\\x y -> ( x, y )"], ["{f} {a} {b}", "{f} {a} K", "Tuple.first ({f} {a} 'k')"]),
    "first": (ANY, ["\\( x, _ ) -> x"], ["{f} ( {a}, K )", "{f} ( {a}, {b} )"]),
    "second": (ANY, ["\\( _, y ) -> y", "Tuple.second"], ["{f} ( 'z', {a} )", "{f} ( 0.5, {a} )"]),
    "cons": (ANY, ["\\x xs -> x :: xs", "(::)"], ["{f} {a} []", "{f} {a} [ {b} ]", "List.foldl {f} [] [ {a}, {b} ]"]),
    "empty": (ANY, ["[]", "List.take 0 []"], ["{a} :: {f}", "List.length ({a} :: {f})"]),
    "none": (ANY, ["Nothing"], ["Maybe.withDefault {a} {f}"]),
    "get": (ANY, [".v", "\\r -> r.v"], ["{f} {{ v = {a}, w = K }}", "{f} {{ u = 0.5, v = {a} }}", "{f} {{ v = {a} }}"]),
    "put": (ANY, ["\\x r -> { r | v = x }"], ["{f} {a} {{ v = {b}, w = 'w' }}", "({f} {a} {{ u = 0.5, v = {b} }}).v"]),
    "unbox": (ANY, ["\\(Box x _) -> x", "\\(Box x k) -> app (\\_ -> x) k"], ["{f} (Box {a} K)"]),
    "box": (ANY, ["\\x -> Box x K", "\\x -> Box x (K + K)"], ["{f} {a}", "case {f} {a} of Box q _ -> [ q, {b} ]"]),
    "inc": (NUM, ["\\x -> x + K", "\\x -> K - x", "\\x -> x * K + 1", "negate"], ["{f} {a}", "{f} ({f} {a})", "List.map {f} [ {a}, {b} ]"]),
    "sum": (NUM, ["\\xs -> List.sum xs + K", "List.foldl (\\x y -> x + y) K"], ["{f} [ {a}, {b} ]"]),
    "add": (NUM, ["\\x y -> x + y", "(+)"], ["{f} {a} {b}", "{f} K {a}", "List.foldl {f} K [ {a}, {b} ]"]),
    "incV": (NUM, ["\\{ v } -> v + K", "\\r -> r.v * K"], ["{f} {{ v = {a}, w = 'w' }}", "{f} {{ u = [ 1 ], v = {a} }}"]),
    "num": (NUM, ["K", "K * K", "2 ^ 3 + K"], ["{f} + {a}", "( {f} * {a}, {b} )", "[ {a}, {f} ]"]),
    "nums": (NUM, ["[ 1, K ]", "List.map (\\x -> x + 1) [ K, K ]"], ["{a} :: {f}", "List.map (\\x -> x * {a}) {f}", "List.sum {f} + {a}"]),
    "numRec": (NUM, ["{ lo = 1, hi = K }"], ["{f}.hi + {a}", "( {f}.lo * {a}, [ {f}.hi, {b} ] )"]),
    "numBox": (NUM, ["Box K 1", "Box (K + 1) 2"], ["(case {f} of Box q _ -> q + {a})"]),
    "ops": (NUM, ["ops", "{ add = \\a b -> a + b, zero = K }"], ["{f}.add {a} {f}.zero", "List.foldl {f}.add {f}.zero [ {a}, {b} ]"]),
    "big": (COMP, ["\\x y -> if x < y then y else x", "max"], ["{f} {a} {b}", "{f} {b} {a}"]),
    "sort": (COMP, ["List.sort", "\\xs -> List.sort (List.reverse xs)"], ["{f} [ {a}, {b} ]"]),
    "cat": (APP, ["\\x y -> x ++ y", "(++)"], ["{f} {a} {b}", "{f} ({f} {a} {b}) {a}"]),
    "same": (EQ, ["\\x y -> x == y", "\\x y -> not (x /= y)"], ["{f} {a} {b}", "{f} {a} {a}"]),
    "shown": (EQ, ["\\x -> Debug.toString x", "Debug.toString"], ["{f} {a}", "{f} [ {a}, {b} ]"]),
}
FUNS = [a for a in ATOMS if a not in ("empty", "none", "num", "nums", "numRec", "numBox", "ops")]


class G:
    def __init__(self, seed):
        self.r = random.Random(seed); self.n = 0

    def ch(self, xs): return self.r.choice(xs)

    def fresh(self, p):
        self.n += 1; return "%s%d" % (p, self.n)

    def k(self, text):
        while "K" in text: text = text.replace("K", str(self.r.randint(2, 9)), 1)
        return text

    # one use of the name `f` of an atom at the type t
    def use(self, atom, f, t):
        v = VALS[t]
        return self.k(self.ch(ATOMS[atom][2]).format(f=f, a=self.ch(v), b=self.ch(v)))

    # a let pattern over atoms: (pattern, expression, [(name, atom)])
    def pattern(self, atoms, depth=2):
        r = self.r
        if len(atoms) > 1 or depth and r.random() < .5:
            cut = r.randint(1, len(atoms)) if len(atoms) > 1 else 1
            left, right = atoms[:cut], atoms[cut:]
            lp, le, ln = self.pattern(left, depth - 1) if len(left) > 1 and cut < len(atoms) or len(left) == 1 else self.pair(left, depth)
            if right: rp, re, rn = self.pattern(right, depth - 1)
            else: rp, re, rn = self.ch([("_", "n"), ("_", "[]"), ("_", "'x'"), ("()", "()")]) + ([],)
            form = r.random()
            if form < .5 or not rn and form < .6: p, e = "( %s, %s )" % (lp, rp), "( %s, %s )" % (le, re)
            elif form < .75: p, e = "( %s, _, %s )" % (lp, rp), "( %s, n, %s )" % (le, re)
            else:
                p, e = "( One %s, %s )" % (lp, rp), "( One %s, %s )" % (self.paren(le), re)
            names = ln + rn
            if r.random() < .2:
                w = self.fresh("w"); return "(%s as %s)" % (p, w), e, names      # (bound, not used)
            return p, e, names
        x = self.fresh("p"); atom = atoms[0]; e = self.k(self.ch(ATOMS[atom][1]))
        if r.random() < .3: return "{ %s }" % x, "{ %s = %s%s }" % (x, e, self.ch(["", ", z = n", ", a0 = []"])), [(x, atom)]
        if r.random() < .2: return "(Box %s _)" % x, "Box %s 3" % self.paren(e), [(x, atom)]
        return x, e, [(x, atom)]

    def pair(self, atoms, depth):
        (p, e, n), (q, f, m) = self.pattern(atoms[:1], 0), self.pattern(atoms[1:], depth - 1)
        return "( %s, %s )" % (p, q), "( %s, %s )" % (e, f), n + m

    def paren(self, e): return e if e.isalnum() else "(%s)" % e

    # the right hand side behind a case, a let with a local function, or another let pattern
    def wrap(self, e, names):
        x = self.r.random()
        if x < .6: return e
        if x < .7: return "(case %d of\n                c ->\n                    (\\_ -> %s) c\n            )" % (self.r.randint(1, 9), e)
        if x < .85:
            f, k, c = self.fresh("big"), self.fresh("i"), self.fresh("c")
            return ("(case { m = %d, q = [] } of\n                %s ->\n                    let\n                        %s %s =\n                            if %s <= 0 then\n"
                    "                                %s.m > 2\n\n                            else\n                                %s (%s - 1)\n                    in\n                    if %s n then\n"
                    "                        %s\n\n                    else\n                        %s\n            )") % (self.r.randint(1, 5), c, f, k, k, c, f, k, f, e, e)
        y = self.fresh("y")
        return "(let\n                ( %s, _ ) =\n                    ( %s, n )\n             in\n             %s\n            )" % (y, e, y)

    def function(self, i):
        r = self.r; lets, uses = [], []
        names = []
        for _ in range(r.randint(1, 3)):
            p, e, ns = self.pattern([self.ch(list(ATOMS)) for _ in range(r.randint(1, 3))])
            if len(ns) == 1 and p == ns[0][0]: p, e = "( %s, _ )" % p, "( %s, n )" % e
            lets.append("%s =\n            %s" % (p, self.wrap(e, ns))); names += ns
        # another let pattern over a name of the first ones
        for _ in range(r.choice([0, 0, 1, 2])):
            x, atom = self.ch(names); y = self.fresh("q")
            p, e = self.ch([("( %s, _ )" % y, "( %s, n )" % x), ("{ %s }" % y, "{ %s = %s }" % (y, x)), ("(One %s)" % y, "One %s" % x), ("( _, %s )" % y, "( s, %s )" % x)])
            lets.append("%s =\n            %s" % (p, e)); names.append((y, atom))
        for x, atom in names:
            if r.random() < .15: continue          # a name without a use
            types = r.sample(ATOMS[atom][0], min(len(ATOMS[atom][0]), r.randint(1, 3)))
            if r.random() < .45: uses += [self.use(atom, x, t) for t in types]
            if r.random() < .65: uses += self.local(x, atom, types, lets)
        if not uses: uses.append(self.use(names[0][1], names[0][0], self.ch(ATOMS[names[0][1]][0])))
        return "f%d : Int -> String -> List String\nf%d n s =\n    let\n        %s\n    in\n    [ %s\n    ]" % (
            i, i, "\n\n        ".join(lets), "\n    , ".join("Debug.toString (%s)" % u for u in uses))

    # a local function that uses the name, and its uses
    def local(self, x, atom, types, lets):
        r = self.r; g = self.fresh("g"); a, b, i = self.fresh("a"), self.fresh("b"), self.fresh("i")
        body = self.k(self.ch(ATOMS[atom][2]).format(f=x, a=a, b=b))
        val = lambda t: self.ch(VALS[t])
        form = r.random()
        if form < .35 and atom in ("ident", "inc"):
            lets.append("%s %s %s =\n            if %s <= 0 then\n                %s\n\n            else\n                %s (%s - 1) (%s %s)" % (g, i, a, i, a, g, i, x, a))
            return ["%s 3 %s" % (g, val(t)) for t in types]
        if form < .5:
            h = self.fresh("h")
            lets.append("%s %s %s =\n            [ %s ]" % (g, a, b, body)); lets.append("%s %s =\n            ( %s %s %s, %s )" % (h, a + "0", g, a + "0", a + "0", a + "0"))
            return ["%s %s" % (h, val(t)) for t in types]
        if form < .65:
            lets.append("%s %s =\n            List.map (\\%s -> %s)" % (g, a, b, body)); return ["%s %s [ %s ]" % (g, val(t), val(t)) for t in types]
        if b not in body: b = "_"
        lets.append("%s %s %s =\n            %s" % (g, a, b, body)); return ["%s %s %s" % (g, val(t), val(t)) for t in types]

    def program(self):
        n = self.r.randint(3, 6)
        return ("module Main exposing (main)" + PRELUDE + "\n\n" + "\n\n\n".join(self.function(i) for i in range(n)) + "\n\n\nout : List String\nout =\n    List.concat\n        [ "
                + "\n        , ".join("f%d %d %s" % (i, k, s) for i in range(n) for k, s in ((1, '"a"'), (4, '""')))
                + "\n        ]\n\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init = \\_ -> let _ = List.map (Debug.log \"out\") out in ( (), Cmd.none )\n"
                "        , update = \\_ m -> ( m, Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")


def program(seed): return G(seed).program()


def snippet(r, fresh, x, y, other):
    """an expression of the type of the expressions x and y: a let pattern with polymorphic names, a local function that uses them, and a
    use at the type of `other` (any expression of another type) beside it. r: random.Random; fresh: a new name"""
    f, g, h, a, b, k = [fresh() for _ in range(6)]; c = r.randint(2, 9)
    lets, use = r.choice([
        (["( %s, %s ) = ( \\%s -> %s, %d )" % (f, k, a, a, c), "%s %s = %s (%s %s)" % (g, b, f, f, b)], "{0} {1}"),
        (["( %s, %s ) = ( \\( %s, _ ) -> %s, \\( _, %s ) -> %s )" % (f, h, a, a, b, b), "%s %s = ( %s %s, %s %s )" % (g, k, h, k, f, k)], None),
        (["( %s, %s ) = ( [], \\%s %s -> %s :: %s )" % (f, h, a, b, a, b), "%s %s = %s %s %s" % (g, k, h, k, f)], "list"),
        (["{ %s, %s } = { %s = .v, %s = \\%s %s -> { %s | v = %s } }" % (f, h, f, h, a, b, b, a), "%s %s %s = %s (%s %s %s)" % (g, k, k + "r", f, h, k, k + "r")], "rec"),
        (["( ( %s, _ ), %s ) = ( ( \\%s %s -> if %s > 2 then %s else %s, 0 ), %d )" % (f, h, a, b, "List.length [ %s ]" % a, a, b, c), "%s %s = %s %s" % (g, k, f, k)], "two"),
    ])
    if use is None: e = "(if List.isEmpty [ %s ( %s, %s ) ] then %s else %s (%s ( %s, %s )))" % (g, other, x, y, f, g, other, x)
    elif use == "list": e = "(case ( %s %s, %s %s ) of\n            ( %s :: _, _ :: _ ) -> %s\n            _ -> %s)" % (g, x, g, other, a + "q", a + "q", y)
    elif use == "rec": e = "(if List.isEmpty [ %s %s { v = %s, u = 1 } ] then %s else %s %s { v = %s, w = 'w' })" % (g, other, other, y, g, x, y)
    elif use == "two": e = "(if List.isEmpty [ %s %s %s ] then %s else %s %s %s)" % (g, other, other, x, g, y, x)
    else: e = "(if List.isEmpty [ %s %s ] then %s else %s %s)" % (g, other, y, g, x)
    return lets, e


if __name__ == "__main__": sys.stdout.write(program(int(sys.argv[1])))
