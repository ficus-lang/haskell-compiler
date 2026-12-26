"""hsread.py -- what the harness needs to know of a Haskell module: its imports, export list, data declarations and type
signatures. Read from the Haskell source, not from the translation under test.

A type is a tuple: ('int',) ('char',) ('string',) ('bool',) ('order',) ('unit',) ('list', t) ('maybe', t) ('either', a, b)
('tup', [t]) ('fun', a, b) ('data', module, name, [t]) ('var', name). Anything else raises Unsupported."""
import os, re


class Unsupported(Exception):
    pass


DIRS = ["compiler/src", "builder/src", "src/utils", "src/sequential", "terminal/impl", "terminal/src"]

TOKEN = re.compile(r"""\{-.*?-\}|--+(?![-!#$%&*+./<=>?@\\^|~:])[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.[^']*|[^'\\\n])'
                    |(?:[A-Z][\w']*\.)*[A-Za-z_][\w']*\#?|\d+|::|->|=>|\.\.|[-!#$%&*+./<=>?@\\^|~:]+|[(),\[\]{};`]|\n|[^\S\n]+""",
                   re.S | re.X)


def chunks(source):
    """the top level declarations as token lists: a token at column 0 starts one"""
    out, column = [], 0
    for m in TOKEN.finditer(source):
        t = m.group(0)
        if t == "\n": column = 0; continue
        if not (t.isspace() or t.startswith("{-") or re.match(r"--+(?![-!#$%&*+./<=>?@\\^|~:])", t)):
            if column == 0 and not t.startswith("#"): out.append([])
            if out: out[-1].append(t)
        column = column + len(t) if "\n" not in t else len(t) - t.rindex("\n") - 1
    return out


def split(ts, sep):
    """split at `sep` outside brackets"""
    out, depth = [[]], 0
    for t in ts:
        if t in ("(", "[", "{"): depth += 1
        elif t in (")", "]", "}"): depth -= 1
        if depth == 0 and t == sep: out.append([])
        else: out[-1].append(t)
    return out


def find(source_root, module):
    for d in DIRS:
        p = os.path.join(d, module.replace(".", "/") + ".hs")
        if os.path.exists(os.path.join(source_root, p)): return p
    return None


def without_exports(source):
    """the source with the export list of the module header removed, so that the driver and the generated cases can use
    every constructor"""
    end = None
    depth, seen = 0, False
    for m in TOKEN.finditer(source):
        t = m.group(0)
        if t == "module" and not seen: seen = True; continue
        if not seen or t.isspace() or t.startswith("--") or t.startswith("{-"): continue
        if t == "(":
            if depth == 0: begin = m.start()
            depth += 1
        elif t == ")":
            depth -= 1
            if depth == 0: end = m.end()
        elif t == "where" and depth == 0:
            return source if end is None else source[:begin] + source[end:]
    return source


class Module:
    def __init__(self, root, path, name):
        self.name, self.path = name, path
        self.source = open(os.path.join(root, path), encoding="utf8").read()
        self.imports = []          # (module, qualifier or None, qualified only)
        self.exports = None        # names, or None: everything
        self.datas = {}            # name -> (vars, [(constructor, [type tokens], [field] or None)] or None, derived)
        self.synonyms = {}         # name -> (vars, type tokens)
        self.signatures = {}       # name -> type tokens
        for c in chunks(self.source):
            if c[0] == "module": self._header(c)
            elif c[0] == "import": self._import(c)
            elif c[0] in ("data", "newtype"): self._data(c)
            elif c[0] == "type" and c[1] not in ("family", "instance") and "=" in c:     # not a kind signature
                lhs, rhs = split(c[1:], "=")[0], c[c.index("=") + 1:]
                self.synonyms[lhs[0]] = (lhs[1:], rhs)
            elif "::" in c:
                names = c[:c.index("::")]
                if all(n == "," for n in names[1::2]):
                    for n in names[::2]: self.signatures[n] = c[c.index("::") + 1:]
            # the header of a module may be followed by imports on the same chunk only when indented: not done here

    def _header(self, c):
        if len(c) > 2 and c[2] == "(":
            depth, i = 0, 2
            while True:
                depth += c[i] == "("
                depth -= c[i] == ")"
                if depth == 0: break
                i += 1
            self.exports = [e[0] for e in split(c[3:i], ",") if e and re.match(r"[a-z_]", e[0])]

    def _import(self, c):
        rest = [t for t in c[1:] if t not in ("qualified", "safe")]
        qualified = "qualified" in c
        alias = rest[rest.index("as") + 1] if "as" in rest[:3] else None
        self.imports.append((rest[0], alias or (rest[0] if qualified else None), qualified))

    def _data(self, c):
        derived = []
        if "deriving" in c:
            i = c.index("deriving")
            derived = [t for t in c[i + 1:] if t[0].isupper()]
            c = c[:i]
        if "=" not in c: return
        lhs, rhs = c[1:c.index("=")], c[c.index("=") + 1:]
        if "=>" in lhs: return
        cons = []
        for alt in split(rhs, "|"):
            if not alt or not alt[0][0].isupper() or "forall" in alt or "=>" in alt:
                cons = None; break           # existentials and operators: not supported
            if alt[1:2] == ["{"]:
                names, fields, pending = [], [], []
                for part in split(alt[2:-1], ","):
                    if "::" not in part: pending += part; continue
                    for name in pending + part[:part.index("::")]:
                        names.append(name); fields.append(part[part.index("::") + 1:])
                    pending = []
                cons.append((alt[0], fields, names))
                continue
            fields, i = [], 1
            while i < len(alt):
                if alt[i] == "!": i += 1
                j = i + 1
                if alt[i] in ("(", "["):
                    depth = 1
                    while depth:
                        depth += alt[j] in ("(", "[")
                        depth -= alt[j] in (")", "]")
                        j += 1
                fields.append(alt[i:j]); i = j
            cons.append((alt[0], fields, None))
        self.datas[lhs[0]] = (lhs[1:], cons, derived)


class Sources:
    def __init__(self, root):
        self.root, self.modules = root, {}

    def module(self, name):
        if name not in self.modules:
            path = find(self.root, name)
            self.modules[name] = None if path is None else Module(self.root, path, name)
        return self.modules[name]

    def closure(self, names):
        """the modules of the compiler reachable from `names`"""
        seen, todo = {}, list(names)
        while todo:
            n = todo.pop()
            if n in seen: continue
            m = self.module(n)
            if m is None:
                continue
            seen[n] = m
            todo += [i[0] for i in m.imports]
        return seen

    # ---- types

    BUILTIN = {"Int": ("int",), "Char": ("char",), "String": ("string",), "Bool": ("bool",), "Ordering": ("order",)}

    def parse(self, mod, tokens, env, depth=0):
        """a type written in module `mod`, its variables replaced by `env` where it has them"""
        if depth > 40: raise Unsupported("type synonyms nest too deeply")
        parts = split(tokens, "->")
        if len(parts) > 1:
            t = self.parse(mod, parts[-1], env, depth)
            for p in reversed(parts[:-1]): t = ("fun", self.parse(mod, p, env, depth), t)
            return t
        atoms, i = [], 0
        while i < len(tokens):
            if tokens[i] == "!": i += 1; continue
            if tokens[i] in ("(", "["):
                d, j = 1, i + 1
                while d:
                    d += tokens[j] in ("(", "[")
                    d -= tokens[j] in (")", "]")
                    j += 1
                atoms.append(tokens[i:j]); i = j
            else:
                atoms.append([tokens[i]]); i += 1
        if not atoms: raise Unsupported("empty type")
        head, args = atoms[0], atoms[1:]
        if head[0] in ("(", "["):
            if args: raise Unsupported("application of " + " ".join(head))
            inner = head[1:-1]
            if head[0] == "[": return ("list", self.parse(mod, inner, env, depth))
            if not inner: return ("unit",)
            items = split(inner, ",")
            if len(items) == 1: return self.parse(mod, inner, env, depth)
            if len(items) > 3: raise Unsupported("tuple of %d" % len(items))
            return ("tup", [self.parse(mod, x, env, depth) for x in items])
        name = head[0]
        if re.match(r"[a-z_]", name):
            if args: raise Unsupported("type variable %s applied to a type" % name)
            return env.get(name, ("var", name))
        args = [self.parse(mod, a, env, depth) for a in args]
        found = self.lookup(mod, name)
        if found:
            home, base, kind = found
            h = self.module(home)
            if kind == "synonym":
                vs, rhs = h.synonyms[base]
                if len(args) < len(vs): raise Unsupported("synonym %s partly applied" % base)
                t = self.parse(h, rhs, dict(zip(vs, args)), depth + 1)
                if args[len(vs):]: raise Unsupported("synonym %s over applied" % base)
                return t
            return ("data", home, base, args)
        if name in self.BUILTIN and not args: return self.BUILTIN[name]
        if name == "Maybe" and len(args) == 1: return ("maybe", args[0])
        if name == "Either" and len(args) == 2: return ("either", args[0], args[1])
        raise Unsupported("type " + name)

    def lookup(self, mod, name):
        """(home module, name, 'data' or 'synonym') of a type name used in `mod`, if a compiler module defines it"""
        qual, base = name.rsplit(".", 1) if "." in name else (None, name)
        if qual is None:
            homes = [mod.name] + [m for m, _, qualified in mod.imports if not qualified]
        else:
            homes = [m for m, q, _ in mod.imports if q == qual]
        for h in homes:
            m = self.module(h)
            if m is None: continue
            if base in m.datas: return h, base, "data"
            if base in m.synonyms: return h, base, "synonym"
        return None

    def constructors(self, t):
        """[(constructor, [type])] of a ('data', ...) type"""
        _, home, name, args = t
        m = self.module(home)
        vs, cons, _ = m.datas[name]
        if cons is None: raise Unsupported("data %s is an existential type" % name)
        env = dict(zip(vs, args))
        return [(c, [self.parse(m, f, env) for f in fields]) for c, fields, _ in cons]

    def fields(self, home, con):
        """the field names of a record constructor, or None"""
        for _, cons, _ in self.module(home).datas.values():
            for c, _, names in cons or []:
                if c == con: return names
        return None

    def signature(self, m, name):
        """(constraints {variable: [classes]}, type tokens) of a top level value"""
        ts = m.signatures[name]
        if ts[0] == "forall": ts = ts[ts.index(".") + 1:]
        parts = split(ts, "=>")
        constraints = {}
        if len(parts) == 2:
            ctx = parts[0]
            if ctx and ctx[0] == "(": ctx = ctx[1:-1]
            for c in split(ctx, ","):
                if len(c) != 2: raise Unsupported("constraint " + " ".join(c))
                constraints.setdefault(c[1], []).append(c[0])
        return constraints, parts[-1]
