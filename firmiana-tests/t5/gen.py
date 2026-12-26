"""gen.py -- design section 5, steps 1 to 4: from the signatures of the exposed functions of a module to
  Driver.hs  the calls on the Haskell originals, printing one canonical line per case
  Cases.fmn  the same cases as Firmiana literals
  Main.fmn   the same calls and the same canonical printer in Firmiana
Values are ('int', n), ('char', c), ('string', s), ('bool', b), ('unit',), ('order', 'LT'), ('list', [v]), ('tup', [v]),
('con', module, constructor, [v]) and, for a function argument, ('fn', kind)."""
import random

from hsread import Unsupported

GENERATOR = 1                     # change when the cases or the printed form change
COUNT = 120                       # cases per function
MIN, MAX = -(2 ** 63), 2 ** 63 - 1
CHARS = ["a", "b", "z", "A", "0", "_", " ", "\t", "\r", "\n", '"', "'", "\\", "é", "€", "😀"]
WORDS = ["case", "of", "if", "let", "type", "alias", "port", "module", "x", "main", "toString"]
TABLE = 7                         # size of the table that a `hash` function picks from


# ---- types

def variables(t, out):
    if t[0] == "var":
        if t[1] not in out: out.append(t[1])
    elif t[0] == "data":
        for a in t[3]: variables(a, out)
    elif t[0] == "tup":
        for a in t[1]: variables(a, out)
    else:
        for a in t[1:]: variables(a, out)
    return out


def substitute(t, env):
    if t[0] == "var": return env[t[1]]
    if t[0] == "data": return ("data", t[1], t[2], [substitute(a, env) for a in t[3]])
    if t[0] == "tup": return ("tup", [substitute(a, env) for a in t[1]])
    return (t[0],) + tuple(substitute(a, env) for a in t[1:])


def arrows(t):
    """(argument types, result type)"""
    args = []
    while t[0] == "fun":
        args.append(t[1]); t = t[2]
    return args, t


def key(t):
    return repr(t)


class Function:
    def __init__(self, name, args, result, derived=None):
        self.name, self.args, self.result = name, args, result
        self.derived = derived    # "compare": the derived member of a type, not a function of the source


class Plan:
    """the functions of one module that can be tested, and why the others cannot"""

    def __init__(self, sources, module):
        self.sources, self.module = sources, sources.module(module)
        self.functions, self.untested = [], []
        self.heights = {}
        m = self.module
        names = m.exports if m.exports is not None else list(m.signatures)
        for n in names:
            try:
                if n not in m.signatures: raise Unsupported("no type signature")
                self.functions.append(self.function(n))
            except Unsupported as e:
                self.untested.append((n, str(e)))
        for name, (vs, cons, derived) in m.datas.items():
            if "Ord" in derived:
                t = ("data", m.name, name, [("int",)] * len(vs))
                try:
                    self.check(t, set())
                    self.functions.append(Function("compare_" + name, [t, t], ("order",), derived="compare"))
                except Unsupported as e:
                    self.untested.append(("compare " + name, str(e)))

    def function(self, name):
        constraints, tokens = self.sources.signature(self.module, name)
        t = self.sources.parse(self.module, tokens, {})
        env = {}
        for i, v in enumerate(variables(t, [])):
            classes = constraints.get(v, [])
            bad = [c for c in classes if c not in ("Eq", "Ord", "Show", "Num", "Integral")]
            if bad: raise Unsupported("constraint " + bad[0])
            number = any(c in ("Ord", "Num", "Integral") for c in classes)
            env[v] = ("int",) if number or i % 2 == 0 else ("string",)
        args, result = arrows(substitute(t, env))
        for a in args:
            if a[0] == "fun":
                inner, out = arrows(a)
                for x in inner + [out]: self.check(x, set())
            else:
                self.check(a, set())
        self.check(result, set())
        return Function(name, args, result)

    def check(self, t, seen):
        """every part of the type can be generated and printed"""
        if t[0] == "fun": raise Unsupported("a function inside a value")
        if t[0] == "list" or t[0] == "maybe": self.check(t[1], seen)
        elif t[0] == "either": self.check(t[1], seen); self.check(t[2], seen)
        elif t[0] == "tup":
            for a in t[1]: self.check(a, seen)
        elif t[0] == "data" and key(t) not in seen:
            seen.add(key(t))
            for _, fields in self.sources.constructors(t):
                for f in fields: self.check(f, seen)
            if self.height(t) >= 99: raise Unsupported("type %s has no finite value" % t[2])

    # ---- values

    def height(self, t, busy=frozenset()):
        """the depth of the smallest value"""
        if t[0] == "tup": return max(self.height(a, busy) for a in t[1])
        if t[0] == "either": return 1 + min(self.height(t[1], busy), self.height(t[2], busy))
        if t[0] != "data": return 0
        k = key(t)
        if k in self.heights: return self.heights[k]
        if k in busy: return 99
        h = min(1 + max([self.height(f, busy | {k}) for f in fields] + [0]) for _, fields in self.sources.constructors(t))
        if not busy: self.heights[k] = h
        return h

    def random(self, t, rng, depth):
        k = t[0]
        if k == "int":
            c = rng.random()
            if c < 0.6: return ("int", rng.randint(-10, 10))
            if c < 0.9: return ("int", rng.randint(-100000, 100000))
            return ("int", rng.randint(MIN, MAX))
        if k == "char": return ("char", rng.choice(CHARS))
        if k == "string":
            if rng.random() < 0.2: return ("string", rng.choice(WORDS))
            return ("string", "".join(rng.choice(CHARS) for _ in range(rng.randint(0, 5))))
        if k == "bool": return ("bool", rng.random() < 0.5)
        if k == "unit": return ("unit",)
        if k == "order": return ("order", rng.choice(["LT", "EQ", "GT"]))
        if k == "list":
            return ("list", [self.random(t[1], rng, depth - 1) for _ in range(rng.randint(0, 6 if depth > 1 else 1))])
        if k == "tup": return ("tup", [self.random(a, rng, depth - 1) for a in t[1]])
        if k in ("maybe", "either", "data"):
            alts = self.alternatives(t)
            if depth <= 0:
                low = min(1 + max([self.height(f) for f in fs] + [0]) for _, _, fs in alts)
                alts = [a for a in alts if 1 + max([self.height(f) for f in a[2]] + [0]) == low]
            home, con, fields = rng.choice(alts)
            return self.value_of(home, con, [self.random(f, rng, depth - 1) for f in fields])
        raise Unsupported("values of " + k)

    def value_of(self, home, con, args):
        names = None if home is None else self.sources.fields(home, con)
        return ("con", home, con, args) + ((tuple(names),) if names else ())

    def alternatives(self, t):
        if t[0] == "maybe": return [(None, "Nothing", []), (None, "Just", [t[1]])]
        if t[0] == "either": return [(None, "Left", [t[1]]), (None, "Right", [t[2]])]
        return [(t[1], c, fs) for c, fs in self.sources.constructors(t)]

    def edges(self, t, depth=3):
        """[(label, value)]: the limits first"""
        rng = random.Random("edges " + key(t))
        small = lambda x: self.random(x, rng, 0)
        k = t[0]
        if k == "int":
            return [(str(n), ("int", n)) for n in (0, 1, -1, MIN, MAX, 2 ** 31 - 1, 2 ** 31, -2 ** 31, 2 ** 32)]
        if k == "char": return [("char %d" % ord(c), ("char", c)) for c in ("a", "\t", "\r", "\n", '"', "\\", "é", "€", "😀")]
        if k == "string":
            return [("empty string" if not s else "string %r" % s, ("string", s))
                    for s in ("", "a", "é€😀", "\r", "\t\n", "case", '"\\\'', "a" * 40)]
        if k == "list":
            es = [v for _, v in self.edges(t[1], depth - 1)] if depth > 0 else [small(t[1])]
            return ([("empty list", ("list", [])), ("one element", ("list", [es[0]])), ("two elements", ("list", [es[-1], es[0]])),
                     ("edge elements", ("list", es[:12])), ("40 elements", ("list", [small(t[1]) for _ in range(40)]))])
        if k == "tup":
            es = [self.edges(a, depth - 1) for a in t[1]]
            return [("edge tuple", ("tup", [e[i % len(e)][1] for e in es])) for i in range(max(len(e) for e in es))]
        if k in ("maybe", "either", "data"):
            out = []
            for home, con, fields in self.alternatives(t):
                if depth <= 0 and any(self.height(f) > 0 for f in fields): continue
                es = [self.edges(f, depth - 1) if depth > 0 else [("", small(f))] for f in fields]
                for i in range(max([len(e) for e in es] + [1]) if len(fields) == 1 else 1):
                    out.append(("constructor " + con, self.value_of(home, con, [e[i % len(e)][1] for e in es])))
                if depth > 0 and len(fields) > 1:
                    for i in range(3):
                        out.append(("constructor " + con, self.value_of(home, con, [e[(i + j + 1) % len(e)][1] for j, e in enumerate(es)])))
            return out or [("smallest", small(t))]
        return [(k, small(t))]

    # ---- function arguments

    def kinds(self, t):
        """the fixed named set of functions of type `t`, written in both languages (both printers know these names)"""
        args, result = arrows(t)
        out = ["hash"]
        if result[0] == "int": out += ["small", "zero"]
        for i, a in enumerate(args):
            if key(a) == key(result):
                out.append("arg%d" % i)
                if a[0] == "int": out.append("negarg%d" % i)
        if result[0] != "int": out.append("const")
        return out

    def cases(self, f):
        """[(label, [value])], edges first, then random with a fixed seed"""
        if not f.args: return [("value", [])]
        rng = random.Random("%s.%s" % (self.module.name, f.name))
        edges = []
        for a in f.args:
            edges.append([("function " + k, ("fn", k)) for k in self.kinds(a)] if a[0] == "fun" else self.edges(a))
        anything = lambda i, depth: rng.choice(edges[i])[1] if f.args[i][0] == "fun" else self.random(f.args[i], rng, depth)
        out, seen = [], set()

        def add(label, values):
            r = repr(values)
            if r not in seen and len(out) < COUNT: seen.add(r); out.append((label, values))

        for i in range(max(len(e) for e in edges)):
            picks = [e[i % len(e)] for e in edges]
            add("edge: " + ", ".join(p[0] for p in picks), [p[1] for p in picks])
        # every edge of one argument with the others random
        for j, es in enumerate(edges):
            if f.args[j][0] == "fun": continue
            for label, v in es[:12]:
                add("edge: argument %d %s" % (j + 1, label), [v if i == j else anything(i, 3) for i in range(len(f.args))])
        for _ in range(COUNT * 4):
            add("random", [anything(i, rng.randint(1, 4)) for i in range(len(f.args))])
        return out


# ---- the printed form, in Python (for failure messages), Haskell and Firmiana

def esc(c):
    if c in "\\\"'": return "\\" + c
    return c if 32 <= ord(c) < 127 else "\\u%d;" % ord(c)


def show(v):
    k = v[0]
    if k == "int": return str(v[1])
    if k == "char": return "'" + esc(v[1]) + "'"
    if k == "string": return '"' + "".join(map(esc, v[1])) + '"'
    if k == "bool": return "True" if v[1] else "False"
    if k == "unit": return "()"
    if k == "order": return v[1]
    if k == "list": return "[" + ",".join(map(show, v[1])) + "]"
    if k == "tup": return "(" + ",".join(map(show, v[1])) + ")"
    if k == "con":
        names = v[4] if len(v) > 4 else None
        if names: return "{" + ",".join("%s=%s" % (n, show(a)) for n, a in sorted(zip(names, v[3]))) + "}"
        return "(" + " ".join([v[2]] + [show(a) for a in v[3]]) + ")" if v[3] else v[2]
    return "<%s>" % v[1]


def hs_string(s):
    out = "".join("\\" + c if c in '\\"' else c if 32 <= ord(c) < 127 else "\\%d\\&" % ord(c) for c in s)
    return '"' + out + '"'


def fmn_string(s):
    out = "".join("\\" + c if c in '\\"' else c if 32 <= ord(c) < 127 else
                  {"\n": "\\n", "\t": "\\t", "\r": "\\r"}.get(c, "\\u{%04X}" % ord(c)) for c in s)
    return '"' + out + '"'


class Emit:
    """one language side of a module: type and value syntax, the printers and the function arguments"""

    def __init__(self, plan, alias, names, records=None):
        self.plan, self.alias, self.names = plan, alias, names   # alias: module -> qualifier; names: (kind, module, name) -> name
        self.records = records or {}   # Firmiana side: (module, constructor) translated to a record alias -> {Haskell field: Firmiana field}
        self.shows, self.tables, self.fns = {}, {}, {}

    # ---- types and values

    def typ(self, t):
        k = t[0]
        if k == "int": return "Int"
        if k == "char": return "Char"
        if k == "string": return "String"
        if k == "bool": return "Bool"
        if k == "unit": return "()"
        if k == "order": return "Order" if self.fmn else "Ordering"
        if k == "list": return "List (%s)" % self.typ(t[1]) if self.fmn else "[%s]" % self.typ(t[1])
        if k == "maybe": return "Maybe (%s)" % self.typ(t[1])
        if k == "either":
            return "Result (%s) (%s)" % (self.typ(t[1]), self.typ(t[2])) if self.fmn else "Either (%s) (%s)" % (self.typ(t[1]), self.typ(t[2]))
        if k == "tup": return "( " + " , ".join(map(self.typ, t[1])) + " )"
        if k == "fun": return "%s -> %s" % ("(%s)" % self.typ(t[1]) if t[1][0] == "fun" else self.typ(t[1]), self.typ(t[2]))
        return " ".join([self.con("type", t[1], t[2])] + ["(%s)" % self.typ(a) for a in t[3]])

    def con(self, kind, home, name):
        if home is None:
            return {"Left": "Err", "Right": "Ok"}.get(name, name) if self.fmn else name
        if self.fmn: name = self.names.get((kind, home, name), name)
        return self.alias[home] + "." + name

    def value(self, v, fns):
        """a literal; a function argument is its index in `fns`"""
        k = v[0]
        if k == "int":
            if v[1] == MIN: return "(-%d - 1)" % MAX            # the smallest Int has no literal
            return "(%d)" % v[1] if v[1] < 0 else str(v[1])
        if k == "char":
            if not self.fmn: return "'\\''" if v[1] == "'" else "'" + hs_string(v[1])[1:-1].replace("\\&", "") + "'"
            return "'\\''" if v[1] == "'" else "'\"'" if v[1] == '"' else "'" + fmn_string(v[1])[1:-1] + "'"
        if k == "string": return fmn_string(v[1]) if self.fmn else hs_string(v[1])
        if k == "bool": return "True" if v[1] else "False"
        if k == "unit": return "()"
        if k == "order": return v[1]
        if k == "list": return "[" + ", ".join(self.value(a, fns) for a in v[1]) + "]"
        if k == "tup": return "(" + ", ".join(self.value(a, fns) for a in v[1]) + ")"
        if k == "con" and (v[1], v[2]) in self.records:
            fields = self.records[(v[1], v[2])]
            return "{ " + ", ".join("%s = %s" % (fields[n], self.value(a, fns)) for n, a in zip(v[4], v[3])) + " }"
        if k == "con":
            head = self.con("con", v[1], v[2])
            return "(" + " ".join([head] + [self.value(a, fns) for a in v[3]]) + ")" if v[3] else head
        return str(fns.index(v[1]))

    # ---- printers

    def shower(self, t):
        """the name of the printer of `t`, emitted on first use"""
        k = key(t)
        if k in self.shows: return self.shows[k][0]
        name = "show%d" % len(self.shows)
        self.shows[k] = [name, None]
        self.shows[k][1] = self.printer(name, t)
        return name

    def printer(self, name, t):
        k, f = t[0], self.fmn
        sig = "%s : %s -> String" % (name, self.typ(t)) if f else "%s :: %s -> String" % (name, self.typ(t))
        join = "String.join" if f else "intercalate"
        mapper = "List.map" if f else "map"
        plus = " ++ "
        if k == "int": body = "String.fromInt x" if f else "show x"
        elif k == "char": body = '"\'" ++ esc x ++ "\'"'
        elif k == "string":
            body = ('"\\"" ++ String.concat (List.map esc (String.toList x)) ++ "\\""' if f else '"\\"" ++ concatMap esc x ++ "\\""')
        elif k == "bool": body = 'if x then "True" else "False"'
        elif k == "unit": body = '"()"'
        elif k in ("order",):
            return self.cases_of(sig, name, [(c, [], '"%s"' % c) for c in ("LT", "EQ", "GT")])
        elif k == "list":
            body = '"[" ++ %s "," (%s %s x) ++ "]"' % (join, mapper, self.shower(t[1]))
        elif k == "tup":
            vs = ["a%d" % i for i in range(len(t[1]))]
            body = '"(" ++ ' + ' ++ "," ++ '.join("%s %s" % (self.shower(a), v) for a, v in zip(t[1], vs)) + ' ++ ")"'
            return self.cases_of(sig, name, [("(%s)" % ", ".join(vs), [], body)])
        else:
            alts = []
            for home, con, fields in self.plan.alternatives(t):
                vs = ["a%d" % i for i in range(len(fields))]
                names = None if home is None else self.plan.sources.fields(home, con)
                if names:                          # a record: its fields sorted by their Haskell names
                    record = self.records.get((home, con))
                    order = sorted(range(len(names)), key=lambda i: names[i])
                    body = '"{%s" ++ "}"' % "".join(
                        '%s%s=" ++ %s %s ++ "' % ("," if j else "", names[i], self.shower(fields[i]),
                                                  "x.%s" % record[names[i]] if record else vs[i]) for j, i in enumerate(order))
                    if record: return "%s\n%s x =\n    %s\n" % (sig, name, body)
                else:
                    body = '"%s"' % con if not fields else '"(%s " ++ ' % con + ' ++ " " ++ '.join(
                        "%s %s" % (self.shower(a), v) for a, v in zip(fields, vs)) + ' ++ ")"'
                alts.append((self.con("con", home, con), vs, body))
            return self.cases_of(sig, name, alts)
        return "%s\n%s x =\n    %s\n" % (sig, name, body)

    def cases_of(self, sig, name, alts):
        lines = ["%s" % sig, "%s x =" % name, "    case x of"]
        for head, vs, body in alts:
            lines += ["        %s ->" % " ".join([head] + vs), "            %s" % body, ""]
        return "\n".join(lines).rstrip() + "\n"

    # ---- function arguments

    def table(self, t):
        k = key(t)
        if k not in self.tables:
            rng = random.Random("table " + k)
            self.tables[k] = ("table%d" % len(self.tables), t, ("list", [self.plan.random(t, rng, 2) for _ in range(TABLE)]))
        return self.tables[k][0]

    def fn(self, t):
        """the name of the selector `Int -> t` over the named functions of type `t`"""
        k = key(t)
        if k in self.fns: return self.fns[k][0]
        name = "fn%d" % len(self.fns)
        self.fns[k] = [name, None]
        args, result = arrows(t)
        vs = ["x%d" % i for i in range(len(args))]
        text = (' ++ "," ++ '.join("%s %s" % (self.shower(a), v) for a, v in zip(args, vs))) or '""'
        alts = []
        for kind in self.plan.kinds(t):
            if kind == "hash":
                h = "hash (%s)" % text
                if result[0] == "int": body = h
                elif result[0] == "string": body = text
                elif result[0] == "bool": body = "%s (%s) == 0" % ("modBy 2" if self.fmn else "(`mod` 2)", h)
                else:
                    table = self.table(result)
                    body = "pick (%s (%s)) %s" % ("modBy %d" % TABLE if self.fmn else "(`mod` %d)" % TABLE, h, table)
            elif kind == "small": body = ("modBy 3 (hash (%s))" % text) if self.fmn else "hash (%s) `mod` 3" % text
            elif kind == "zero": body = "0"
            elif kind == "const": body = "pick 0 " + self.table(result)
            elif kind.startswith("neg"): body = ("negate %s" % vs[int(kind[6:])])
            else: body = vs[int(kind[3:])]
            lam = "\\%s -> %s" % (" ".join(vs), body)
            alts.append(lam)
        sel = ["%s : Int -> %s" % (name, self.typ(t)) if self.fmn else "%s :: Int -> (%s)" % (name, self.typ(t)),
               "%s k =" % name, "    case k of"]
        for i, lam in enumerate(alts):
            sel += ["        %s ->" % (i if i + 1 < len(alts) else "_"), "            %s" % lam, ""]
        self.fns[k][1] = "\n".join(sel).rstrip() + "\n"
        return name


HS_HEAD = """{-# OPTIONS_GHC -w #-}
module Main (main) where

import Control.Exception (SomeException, evaluate, try)
import Data.Char (ord)
import Data.List (foldl', intercalate)
import System.IO
%s

main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  mapM_ one allCases

one :: String -> IO ()
one line = do
  r <- try (evaluate (length line `seq` line))
  putStrLn (either (\\e -> const "CRASH" (e :: SomeException)) id r)

esc :: Char -> String
esc c
  | c == '\\\\' || c == '"' || c == '\\'' = ['\\\\', c]
  | ord c >= 32 && ord c < 127 = [c]
  | otherwise = "\\\\u" ++ show (ord c) ++ ";"

hash :: String -> Int
hash = foldl' (\\h c -> (h * 31 + ord c) `mod` 1000003) 7

pick :: Int -> [a] -> a
pick i xs = xs !! i
"""

FMN_MAIN = """module Main exposing (main)

-- Generated by firmiana-tests/t5: the calls of Cases on the translated module.

import Cases
%s

main : Program (List String) () ()
main =
    Platform.worker
        { init =
            \\args ->
                let
                    start =
                        Maybe.withDefault 0 (Maybe.andThen String.toInt (List.head args))

                    _ =
                        List.foldl step () (List.drop start allCases)
                in
                ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }


step : (() -> String) -> () -> ()
step line done =
    let
        _ =
            Debug.log "T5" (line ())
    in
    done


esc : Char -> String
esc c =
    if c == '\\\\' || c == '"' || c == '\\'' then
        String.fromList [ '\\\\', c ]

    else if Char.toCode c >= 32 && Char.toCode c < 127 then
        String.fromChar c

    else
        "\\\\u" ++ String.fromInt (Char.toCode c) ++ ";"


hash : String -> Int
hash s =
    String.foldl (\\c h -> modBy 1000003 (h * 31 + Char.toCode c)) 7 s


pick : Int -> List a -> a
pick i xs =
    case List.drop i xs of
        x :: _ ->
            x

        [] ->
            Debug.todo "pick"
"""


def emit(plan, functions, hs_alias, fmn_alias, fmn_imports, names, fmn_names, records):
    """(Driver.hs, Cases.fmn, Main.fmn, [(function, label, input text)]) for `functions`; fmn_names: Haskell -> Firmiana value name"""
    hs, fc = Emit(plan, hs_alias, {}), Emit(plan, fmn_alias, names, records)
    hs.fmn, fc.fmn = False, True
    index, hs_top, cases_top, main_top, hs_all, fmn_all = [], [], [], [], [], []
    for n, f in enumerate(functions):
        cases = plan.cases(f)
        kinds = [plan.kinds(a) if a[0] == "fun" else None for a in f.args]
        for side, out in ((hs, hs_top), (fc, main_top)):
            vs = ["a%d" % i for i in range(len(f.args))]
            actual = [("(%s %s)" % (side.fn(a), v) if a[0] == "fun" else v) for a, v in zip(f.args, vs)]
            if f.derived: callee = f.derived
            elif side.fmn: callee = fc.alias[plan.module.name] + "." + fmn_names[f.name]
            else: callee = hs.alias[plan.module.name] + "." + f.name
            call = " ".join([callee] + actual)
            pat = "(%s)" % ", ".join(vs) if len(vs) > 1 else (vs[0] if vs else "_")
            # more than three arguments: nested pairs (Elm has no larger tuple)
            if len(vs) > 3:
                pat = vs[-1]
                for v in reversed(vs[:-1]): pat = "(%s, %s)" % (v, pat)
            shown = "%s (%s)" % (side.shower(f.result), call)
            if side.fmn:
                out.append("run%d c =\n    let\n        %s =\n            c\n    in\n    %s\n" % (n, pat, shown) if vs else
                           "run%d c =\n    %s\n" % (n, shown))
            else:
                out.append("run%d c = let %s = c in %s\n" % (n, pat, shown) if vs else "run%d _ = %s\n" % (n, shown))

        def literal(side, values):
            items = [side.value(v, kinds[i]) for i, v in enumerate(values)]
            if not items: return "()"
            if len(items) == 1: return items[0]
            if len(items) <= 3: return "( " + ", ".join(items) + " )"
            out = items[-1]
            for x in reversed(items[:-1]): out = "( %s, %s )" % (x, out)
            return out

        for side, out in ((hs, hs_top), (fc, cases_top)):
            chunk = 20
            parts = [cases[i:i + chunk] for i in range(0, len(cases), chunk)]
            for j, part in enumerate(parts):
                body = "\n    [ " + "\n    , ".join(literal(side, v) for _, v in part) + "\n    ]\n"
                out.append("cases%d_%d%s =%s" % (n, j, "", body))
            out.append("cases%d =\n    %s\n" % (n, " ++ ".join("cases%d_%d" % (n, j) for j in range(len(parts)))))
        hs_all.append("map (\\c -> run%d c) cases%d" % (n, n))
        fmn_all.append("List.map (\\c -> \\_ -> run%d c) Cases.cases%d" % (n, n))
        for k, (label, values) in enumerate(cases):
            index.append((f, k + 1, len(cases), label, " ".join(show(v) if v[0] != "fn" else "<%s>" % v[1] for v in values)))

    # printers and functions are known now; tables last, they are values of types that have printers
    hs_tables = ["%s :: [%s]\n%s = %s\n" % (name, hs.typ(t), name, hs.value(v, [])) for name, t, v in hs.tables.values()]
    fmn_tables = ["%s : List (%s)\n%s =\n    %s\n" % (name, fc.typ(t), name, fc.value(v, [])) for name, t, v in fc.tables.values()]

    imports = "".join("import qualified %s as %s\n" % (m, a) for m, a in sorted(hs.alias.items()))
    driver = HS_HEAD % imports + "\n" + "\n".join(
        hs_top + [s for _, s in hs.shows.values()] + [s for _, s in hs.fns.values()] + hs_tables
        + ["allCases :: [String]\nallCases = concat\n  [ " + "\n  , ".join(hs_all) + "\n  ]\n"])
    cases_fmn = ("module Cases exposing (..)\n\n-- Generated by firmiana-tests/t5: the inputs of every function.\n\n"
                 + fmn_imports + "\n\nnone : ()\nnone =\n    ()\n\n\n" + "\n\n".join(cases_top))
    main_fmn = FMN_MAIN % fmn_imports + "\n\n" + "\n\n".join(
        main_top + [s for _, s in fc.shows.values()] + [s for _, s in fc.fns.values()] + fmn_tables
        + ["allCases : List (() -> String)\nallCases =\n    List.concat\n        [ " + "\n        , ".join(fmn_all) + "\n        ]\n"])
    return driver, cases_fmn, main_fmn, index
