"""gen.py -- random Elm programs for run.py: functions whose bodies mix constant sub-expressions (lists, records, constructors, tuples,
appended strings, calls of builders with constant arguments, top level values) with expressions of their parameters, in lets, cases,
ifs and lambdas; also what must be refused (recursion, kernels, Debug.log); the results are taken apart and rebuilt (reuse of cells
must not touch a shared constant) and printed. Plain Elm, so Elm's own output is the reference.

  python3 gen.py SEED > Main.elm"""
import os, random, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "destruct")); import letgen  # noqa: E402  (DESTRUCT-poly)

PRELUDE = '''

type T
    = A
    | B Int
    | C String (List Int)
    | D { x : Int, ys : List String }


type alias R =
    { a : Int, s : List String }


rec : Int -> List Int
rec n =
    if n <= 0 then
        []

    else
        n :: rec (n - 1)


bump : T -> T
bump t =
    case t of
        A ->
            B 0

        B n ->
            B (n + 1)

        C s l ->
            C (s ++ "!") (List.map (\\v -> v + 1) l)

        D r ->
            D { r | x = r.x + 1 }


tsize : T -> Int
tsize t =
    case t of
        A ->
            0

        B n ->
            n

        C s l ->
            String.length s + List.length l

        D r ->
            r.x + List.length r.ys


grow : R -> R
grow r =
    { r | a = r.a + 1, s = "g" :: r.s }
'''

TYPES = ["Int", "String", "LI", "LS", "T", "R", "P"]
SHOW = {"LI": "List Int", "LS": "List String", "P": "( List Int, String )"}


class G:
    def __init__(self, seed):
        self.r = random.Random(seed); self.n = 0
        self.builders = []      # (name, result type)
        self.values = []        # (name, type)
        self.funs = []
        self.text = []

    def ch(self, *xs): return self.r.choice(xs)

    def fresh(self, p="v"):
        self.n += 1; return "%s%d" % (p, self.n)

    def show(self, t): return SHOW.get(t, t)

    def lit(self, t):
        r = self.r
        if t == "Int": return str(r.randint(0, 9))
        if t == "String": return '"%s"' % self.ch("a", "bb", "", "z", "hello")
        return None

    # expressions: env is a list of (name, type); closed=True: use no local
    def expr(self, t, env, d, closed=False, inlam=False):
        r = self.r
        locs = [] if closed else [n for n, ty in env if ty == t]
        if d <= 0 or r.random() < 0.15:
            if locs and r.random() < 0.6: return self.ch(*locs)
            vals = [n for n, ty in self.values if ty == t]
            if vals and r.random() < 0.3: return self.ch(*vals)
            return self.leaf(t, env, closed)
        # sub-expressions closed now and then, so that constants appear inside open expressions
        sub = lambda ty: self.paren(self.expr(ty, env, d - 1, closed or r.random() < 0.35, inlam))
        k = r.random()
        bs = [n for n, ty in self.builders if ty == t]
        if bs and k < 0.15: return "(%s %s %s)" % (self.ch(*bs), sub("Int"), sub("String"))
        if k < 0.22 and t != "R":
            return "(if %s > 3 then %s else %s)" % (sub("Int"), sub(t), sub(t))
        if .22 <= k < .25:      # DESTRUCT-poly: functions, records and lists in a let pattern, used in a local function at two types
            ls, b = letgen.snippet(r, self.fresh, sub(t), sub(t), sub(self.ch(*[ty for ty in TYPES if ty != t])))
            more = lambda x: x.replace("\n", "\n        ")      # a let inside this one stands further right
            return "(\n%slet\n%s\n%sin\n%s%s)" % (" " * 24, "\n\n".join(" " * 28 + more(l) for l in ls), " " * 24, " " * 24, more(b))
        if t == "Int":
            return self.ch("(%s + %s)" % (sub("Int"), sub("Int")), "List.length %s" % sub("LI"), "String.length %s" % sub("String"),
                           "tsize %s" % sub("T"), "(%s).a" % sub("R"), "List.sum %s" % sub("LI"))
        if t == "String":
            return self.ch("(%s ++ %s)" % (sub("String"), sub("String")), "String.fromInt %s" % sub("Int"), "(Tuple.second %s)" % sub("P"))
        if t == "LI":
            v = self.fresh()
            return self.ch("[ %s, %s ]" % (sub("Int"), sub("Int")), "(%s :: %s)" % (sub("Int"), sub("LI")),
                           "List.map (\\%s -> %s * 2 + List.length %s) %s" % (v, v, self.paren(self.expr("LI", env, d - 1, True, True)), sub("LI")),
                           "rec %s" % sub("Int"), "List.reverse %s" % sub("LI"), "(Tuple.first %s)" % sub("P"),
                           "(%s ++ %s)" % (sub("LI"), sub("LI")),
                           'Debug.log "log%d" %s' % (self.n, sub("LI")) if r.random() < 0.15 else "[ %s ]" % sub("Int"))
        if t == "LS":
            v = self.fresh()
            return self.ch("[ %s ]" % sub("String"), "(%s :: %s)" % (sub("String"), sub("LS")), "(%s).s" % sub("R"),
                           "List.map (\\%s -> %s ++ %s) %s" % (v, v, self.paren(self.expr("String", env, d - 1, True, True)), sub("LS")))
        if t == "T":
            return self.ch("B %s" % sub("Int"), "C %s %s" % (sub("String"), sub("LI")), "D { x = %s, ys = %s }" % (sub("Int"), sub("LS")),
                           "bump %s" % sub("T"), "A")
        if t == "R":
            rs = locs + [n for n, ty in self.values if ty == "R"]
            if rs and r.random() < 0.4: return "{ %s | a = %s }" % (self.ch(*rs), sub("Int"))
            return self.ch("{ a = %s, s = %s }" % (sub("Int"), sub("LS")), "grow %s" % sub("R"))
        if t == "P":
            return "( %s, %s )" % (sub("LI"), sub("String"))
        raise ValueError(t)

    def paren(self, x): return "(%s)" % x if " " in x else x

    def leaf(self, t, env, closed):
        if t in ("Int", "String"): return self.lit(t)
        if t == "LI": return self.ch("[]", "[ 1, 2, 3 ]", "[ %s ]" % self.lit("Int"))
        if t == "LS": return self.ch("[]", '[ "x", "y" ]')
        if t == "T": return self.ch("A", "B 7", 'C "c" [ 1 ]', 'D { x = 1, ys = [ "q" ] }')
        if t == "R": return '{ a = 1, s = [ "r" ] }'
        if t == "P": return '( [ 5 ], "p" )'

    def cases(self, t, env):
        """a case over a T at the top of a body: the arms bind pattern variables"""
        a, c1, c2 = self.fresh("p"), self.fresh("p"), self.fresh("p")
        arms = [("A", env), ("B " + a, env + [(a, "Int")]), ("C %s %s" % (c1, c2), env + [(c1, "String"), (c2, "LI")]), ("D _", env)]
        return "case %s of\n%s" % (self.paren(self.expr("T", env, 2)), "\n\n".join("        %s ->\n            %s" % (p, self.expr(t, e, 3)) for p, e in arms))

    def builder(self, i):
        t = self.ch(*TYPES); n = "b%d" % i
        env = [("i%d" % i, "Int"), ("s%d" % i, "String")]
        body = self.cases(t, env) if self.r.random() < 0.3 else self.expr(t, env, 3)
        self.text.append("%s : Int -> String -> %s\n%s i%d s%d =\n    %s" % (n, self.show(t), n, i, i, body))
        self.builders.append((n, t))

    def value(self, i):
        t = self.ch(*TYPES); n = "w%d" % i
        self.text.append("%s : %s\n%s =\n    %s" % (n, self.show(t), n, self.expr(t, [], 3)))
        self.values.append((n, t))

    def function(self, i):
        t = self.ch(*TYPES); n = "f%d" % i
        env = [("k%d" % i, "Int"), ("q%d" % i, "String")]
        lets = []
        for _ in range(self.r.randint(0, 3)):
            ty = self.ch(*TYPES); x = self.fresh("x")
            lets.append("%s =\n            %s" % (x, self.expr(ty, env, 3, self.r.random() < 0.4)))
            env.append((x, ty))
        body = self.cases(t, env).replace("\n", "\n    ") if self.r.random() < 0.3 else self.expr(t, env, 4)
        if lets: body = "let\n        %s\n    in\n    %s" % ("\n\n        ".join(lets), body)
        self.text.append("%s : Int -> String -> %s\n%s k%d q%d =\n    %s" % (n, self.show(t), n, i, i, body))
        self.funs.append((n, t))

    def program(self):
        for i in range(self.r.randint(2, 5)): self.builder(i)
        for i in range(self.r.randint(1, 4)): self.value(i)
        for i in range(self.r.randint(4, 7)): self.function(i)
        out = []
        for n, t in self.funs:
            out.append('Debug.toString (List.map (\\i -> %s i "q") [ 0, 2, 5 ])' % n)
            if t == "T": out.append('Debug.toString (let t = %s 1 "a" in ( bump t, bump (bump t), t ))' % n)
            if t == "R": out.append('Debug.toString (let r = %s 1 "a" in ( grow r, { r | a = 9 }, r ))' % n)
            if t == "LI": out.append('Debug.toString (let l = %s 4 "b" in ( List.map (\\z -> z + 1) l, List.reverse l, l ))' % n)
            out.append('Debug.toString (%s 3 "c")' % n)
        loop = " + ".join('String.length (Debug.toString (%s j "l"))' % n for n, _ in self.funs)
        return ("module Main exposing (main)" + PRELUDE + "\n\n" + "\n\n\n".join(self.text)
                + "\n\n\nrepeat : Int -> Int -> Int\nrepeat j acc =\n    if j <= 0 then\n        acc\n\n    else\n        repeat (j - 1) (acc + %s)\n" % loop
                + "\n\nout : List String\nout =\n    [ " + "\n    , ".join(out) + "\n    , String.fromInt (repeat 30 0)\n    ]\n\n\n"
                "main : Program () () ()\nmain =\n    Platform.worker\n        { init = \\_ -> let _ = List.map (Debug.log \"out\") out in ( (), Cmd.none )\n"
                "        , update = \\_ m -> ( m, Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")


def program(seed): return G(seed).program()


if __name__ == "__main__": sys.stdout.write(program(int(sys.argv[1])))
