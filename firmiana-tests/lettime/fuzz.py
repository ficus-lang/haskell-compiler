#!/usr/bin/env python3
"""fuzz.py -- LET-TIME: random `let` programs, compared between two compilers (run by hand when Firmiana.JsElab changes).

Modules with nested and consecutive `let` definitions that are polymorphic and use `==`, `<`, `compare`, `+` and attached functions at
their own variables, at those of enclosing definitions and at custom types (with `eq`, with `compare` written or derived, with `add`).
The object files (.elmo: what JavaScript is made from, refusals and facts included), the interfaces (.elmi) and the error texts of
every module must be byte-identical. Small programs: the older compiler doubles its time with every definition.

  python3 firmiana-tests/lettime/fuzz.py --ref OLD --elm NEW --elm-home DIR [--seed 1] [--batches 20] [--modules 40] [--depth 2] [--work DIR]
"""
import argparse, json, os, random, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}}, "test-dependencies": {"direct": {}, "indirect": {}}}

TYPES = """
type Money
    = Money Int
    where
        zero : Money
        zero =
            Money 0

        add : Money -> Money -> Money
        add (Money a) (Money b) =
            Money (a + b)

        sub : Money -> Money -> Money
        sub (Money a) (Money b) =
            Money (a - b)

        mul : Money -> Money -> Money
        mul (Money a) (Money b) =
            Money (a * b)

        pow : Money -> Money -> Money
        pow (Money a) (Money b) =
            Money (a ^ b)

        neg : Money -> Money
        neg (Money a) =
            Money (100 - a)

        abs : Money -> Money
        abs (Money a) =
            Money (Basics.abs a)

        fromInt : Int -> Money
        fromInt n =
            Money n

        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a


type Name
    = Name String
    where
        eq : Name -> Name -> Bool
        eq (Name a) (Name b) =
            String.toLower a == String.toLower b


type Id
    = Id Int
    where
        derive compare


same : a -> a -> Bool
same x y =
    x == y


less : comparable -> comparable -> Bool
less x y =
    x < y


plus : a -> a -> a
    where
        a has add : a -> a -> a
plus x y =
    add x y
"""
# what each type can do
CAN = {"Int": {"eq", "cmp", "add", "num"}, "String": {"eq", "cmp"}, "Money": {"eq", "cmp", "add", "num"}, "Name": {"eq"}, "Id": {"eq", "cmp"}}


class Var:
    """a type variable of a function being written, and what its uses need"""
    def __init__(self): self.needs = set()


class Gen:
    def __init__(self, rnd, depth=2): self.r, self.n, self.depth = rnd, 0, depth

    def name(self, stem):
        self.n += 1
        return "%s%d" % (stem, self.n)

    def can(self, t, what):
        if isinstance(t, Var): t.needs.add(what); return True
        return what in CAN[t]

    def literal(self, t):
        k = self.r.randint(0, 9)
        return {"Int": str(k), "String": '"s%d"' % k, "Money": "(Money %d)" % k, "Name": '(Name "n%d")' % k, "Id": "(Id %d)" % k}[t]

    def value(self, env, t, depth):
        """an atom of the type t"""
        r, names = self.r, [n for n, k in env if k == ("value", t)]
        options = []
        if names: options += [lambda: r.choice(names)] * 3
        if not isinstance(t, Var): options.append(lambda: self.literal(t))
        if depth > 0:
            options.append(lambda: "(if %s then %s else %s)" % (self.bool(env, depth - 1), self.value(env, t, depth - 1), self.value(env, t, depth - 1)))
            same = [(n, v) for n, k in env if k[0] == "same" for v in [k[1]]]
            if same:
                def call():
                    n, v = r.choice(same)
                    if not self.fits(t, v): return self.value(env, t, depth - 1)
                    return "(%s %s)" % (n, self.value(env, t, depth - 1))
                options.append(call)
            if isinstance(t, Var) and r.random() < .6 or t in ("Money", "Int"):
                def plus():
                    op = r.choice(["add", "add", "plus", "+"]) if not isinstance(t, Var) else r.choice(["add"] * 6 + ["plus"] * 3 + ["+"])
                    self.can(t, "num" if op == "+" else "add")
                    a, b = self.value(env, t, depth - 1), self.value(env, t, depth - 1)
                    if not isinstance(t, Var) and t == "Int" and op == "add": op = "plus"
                    return "(%s + %s)" % (a, b) if op == "+" else "(%s %s %s)" % (op, a, b)
                options.append(plus)
        return r.choice(options)()

    def fits(self, t, v):
        """can a function over the variable v be used at t?"""
        needs = v.needs
        if isinstance(t, Var): t.needs |= needs; return True
        return needs <= CAN[t]

    def some_type(self, env):
        here = [k[1] for _, k in env if k[0] == "value" and isinstance(k[1], Var)]
        return self.r.choice(here * 2 + ["Int", "String", "Money", "Name", "Id", "Money", "Money", "Int"])

    def bool(self, env, depth):
        r = self.r
        t = self.some_type(env)
        tests = [(n, k[1]) for n, k in env if k[0] == "test"]
        if tests and r.random() < .6:
            n, v = r.choice(tests)
            if self.fits(t, v):
                return "%s %s %s" % (n, self.value(env, t, depth), self.value(env, t, depth))
        if depth > 0 and r.random() < .2:
            return "(%s && %s)" % ("(" + self.bool(env, depth - 1) + ")", "(" + self.bool(env, depth - 1) + ")")
        if depth > 0 and r.random() < .15:
            return "(let %s in %s)" % self.inline(env, depth - 1)
        a, b = self.value(env, t, depth), self.value(env, t, depth)
        ops = ["(%s == %s)", "(%s /= %s)", "same %s %s", "([ %s ] == [ %s ])"]
        if isinstance(t, Var) and r.random() < .1 or not isinstance(t, Var) and "cmp" in CAN[t]:
            self.can(t, "cmp")
            ops += ["(%s < %s)", "less %s %s", "(max %s %s == %s)" % ("%s", "%s", a), "(compare %s %s == LT)"]
        return r.choice(ops) % (a, b)

    def inline(self, env, depth):
        x = self.name("i")
        t = self.some_type(env)
        return "%s = %s" % (x, self.value(env, t, depth)), self.bool(env + [(x, ("value", t))], depth)

    def definition(self, env, depth, indent):
        """(lines, what it adds to the environment)"""
        r, pad = self.r, "    " * indent
        kind = r.choice(["test", "test", "same", "value", "value", "bool", "unused", "rec", "tuple"])
        if kind == "value":
            x, t = self.name("x"), self.some_type(env)
            return [pad + x + " ="] + self.body(env, depth, indent + 1, lambda e: self.value(e, t, 1)), [(x, ("value", t))]
        if kind == "unused":
            x = self.name("u")
            return [pad + x + " =", pad + "    " + r.choice(["[]", "Nothing", "identity"])], []
        if kind == "tuple":
            x, y, t, u = self.name("p"), self.name("q"), self.some_type(env), self.some_type(env)
            return ["%s( %s, %s ) =" % (pad, x, y), "%s    ( %s, %s )" % (pad, self.value(env, t, 1), self.value(env, u, 1))], [(x, ("value", t)), (y, ("value", u))]
        if kind == "bool":
            x = self.name("b")
            return [pad + x + " ="] + self.body(env, depth, indent + 1, lambda e: self.bool(e, 1)), [(x, ("bool", None))]
        f, a, b, v = self.name("f"), self.name("a"), self.name("b"), Var()
        inner = env + [(a, ("value", v))]
        if kind == "same":
            return ["%s%s %s =" % (pad, f, a)] + self.body(inner, depth, indent + 1, lambda e: self.value(e, v, 2)), [(f, ("same", v))]
        inner = inner + [(b, ("value", v))]
        if kind == "rec":
            lines = self.body(inner, depth, indent + 1, lambda e: self.bool(e, 1))
            return ["%s%s %s %s =" % (pad, f, a, b), "%s    if %s == %s then" % (pad, a, b), "%s        True" % pad, "%s    else if False then" % pad,
                    "%s        %s %s %s" % (pad, f, b, a), "%s    else" % pad] + ["    " + x for x in lines], [(f, ("test", self.eq(v)))]
        return ["%s%s %s %s =" % (pad, f, a, b)] + self.body(inner, depth, indent + 1, lambda e: self.bool(e, 2)), [(f, ("test", v))]

    def eq(self, v):
        v.needs.add("eq")
        return v

    def body(self, env, depth, indent, result):
        pad = "    " * indent
        if depth <= 0 or self.r.random() < .45:
            return [pad + result(env)]
        return self.let(env, depth - 1, indent, result)

    def let(self, env, depth, indent, result):
        pad, lines = "    " * indent, []
        for _ in range(self.r.randint(1, 3)):
            more, new = self.definition(env, depth, indent + 1)
            lines += more + [""]
            env = env + new
        return [pad + "let"] + lines[:-1] + [pad + "in", pad + result(env)]

    def module(self, name):
        out = []
        for i in range(2):
            env, args, where = [], "", ""
            if self.r.random() < .4:
                env, args = [("top%d" % i, ("value", Var()))], " top%d" % i
            out.append("r%d%s =\n%s" % (i, args, "\n".join(self.let(env, self.depth, 1, lambda e: "( %s, %s )" % (self.bool(e, 2), self.bool(e, 2))))))
        # uses of the first at types, so that inferred requirements are passed
        return "module %s exposing (..)\n\n\n%s\n\n%s\n" % (name, TYPES.strip("\n"), "\n\n\n".join(out))


def project(work, tag, modules):
    d = os.path.join(work, tag)
    shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src"))
    for n, text in modules:
        with open(os.path.join(d, "src", n + ".fmn"), "w") as fh: fh.write(text)
    with open(os.path.join(d, "elm.json"), "w") as fh: json.dump(ELM_JSON, fh)
    return d


def objects(d):
    out = {}
    for base, _, files in os.walk(os.path.join(d, "elm-stuff")):
        for f in files:
            if f.endswith((".elmo", ".elmi")):
                with open(os.path.join(base, f), "rb") as fh: out[f] = fh.read()
    return out


def compile_(elm, home, d, names, seconds):
    env = dict(os.environ, ELM_HOME=home, SAFE_TIMEOUT=str(seconds)); env.pop("FIRMIANA_HOME", None)
    p = subprocess.run([SAFE, elm, "make", "--output=/dev/null", "--report=json"] + ["src/%s.fmn" % n for n in names], cwd=d, env=env, capture_output=True, text=True)
    try: errors = {os.path.basename(e["path"]): json.dumps(e["problems"]) for e in json.loads(p.stderr[p.stderr.index('{"type"'):])["errors"]}
    except (ValueError, KeyError): errors = {}
    if p.returncode and not errors: errors = {"run": (p.stdout + p.stderr)[-600:]}
    return errors, objects(d)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", required=True); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--seed", type=int, default=1); ap.add_argument("--batches", type=int, default=20); ap.add_argument("--modules", type=int, default=40)
    ap.add_argument("--work"); ap.add_argument("--depth", type=int, default=2, help="nesting of the let definitions")
    a = ap.parse_args()
    work = a.work or tempfile.mkdtemp(prefix="letfuzz-")
    total = rejected = copied = refused = differ = 0
    for batch in range(a.seed, a.seed + a.batches):
        names = ["L%dx%d" % (batch, i) for i in range(a.modules)]
        modules = [(n, Gen(random.Random("%d/%d" % (batch, i)), a.depth).module(n)) for i, n in enumerate(names)]
        results = [compile_(os.path.abspath(elm), os.path.abspath(a.elm_home), project(work, tag, modules), names, 120) for elm, tag in ((a.ref, "old"), (a.elm, "new"))]
        (e1, o1), (e2, o2) = results
        for n in names:
            total += 1
            rejected += n + ".fmn" in e1
            obj = o1.get(n + ".elmo", b"")
            copied += b"$jsd" in obj; refused += b"$jsRefuse" in obj or b"$customOperators" in obj
            if e1.get(n + ".fmn") != e2.get(n + ".fmn") or any(o1.get(n + x) != o2.get(n + x) for x in (".elmo", ".elmi")):
                differ += 1
                print("DIFF %s (seed %d): %s" % (n, batch, os.path.join(work, "new", "src", n + ".fmn")))
        if "run" in e1 or "run" in e2: print("batch %d: %s | %s" % (batch, e1.get("run"), e2.get("run")))
    print("lettime fuzz: %d modules (%d rejected by the type checker, %d with copies, %d with a refusal), %d differ" % (total, rejected, copied, refused, differ))
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
