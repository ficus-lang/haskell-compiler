#!/usr/bin/env python3
"""run.py --compiler FIRMIANA [--t5 EXE] [--work DIR] [--elm-home DIR] [--regen] [MODULE...]
The per module differential harness of docs/T5-TRANSLATOR-DESIGN.md section 5: every exposed function of the modules in
modules.txt is called on the same cases in Haskell (the original) and in Firmiana (translated now by firmiana-tools/t5, C output);
the printed results must be equal byte for byte. See README.md."""
import argparse, glob, hashlib, json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TOOL = os.path.join(ROOT, "firmiana-tools", "t5")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "attach"))
import gen, hsread

SHOWN = 3                  # failure messages per function
TIMEOUTS = 3               # time outs of one module before giving up (crashes are not limited: each takes one case)


def run(cmd, cwd, env=None, timeout=900):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or b"").decode("utf8", "replace"), "time out after %d s" % timeout
    return p.returncode, p.stdout.decode("utf8", "replace"), p.stderr.decode("utf8", "replace")


class Failed(Exception):
    pass


def must(what, cmd, cwd, env=None, ok=(0,)):
    rc, out, err = run(cmd, cwd, env)
    if rc not in ok: raise Failed("%s failed (exit %d)\n%s" % (what, rc, "\n".join([l for l in (out + err).strip().splitlines() if l.strip() and not re.match(r"(Compiling|Verifying dependencies) ", l)][:40])))
    return out


def limited(cmd):
    """with a memory limit, if systemd-run is there"""
    return (["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--"] if shutil.which("systemd-run") else []) + cmd


def environment(elm_home, work):
    if elm_home:
        home = os.path.abspath(elm_home)
    else:
        import mkhome
        home = os.path.join(work, "home"); shutil.rmtree(home, ignore_errors=True); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home)
    env.pop("FIRMIANA_HOME", None)
    return env


def translator(t5):
    if t5: return os.path.abspath(t5)
    must("building t5", ["cabal", "build", "-j1", "--offline", "exe:t5", "--ghc-options=+RTS -M6g -RTS"], TOOL)
    return must("finding t5", ["cabal", "list-bin", "--offline", "exe:t5"], TOOL).strip()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf8") as f: f.write(text)


def table_names():
    """(kind, module, name) -> the Firmiana name, for the constructor and type rows of the translator's name table"""
    out = {}
    for line in open(os.path.join(TOOL, "t5-names.tsv"), encoding="utf8"):
        f = line.rstrip("\n").split("\t")
        if len(f) == 6 and f[0] in ("con", "type") and f[3] == "-": out[(f[0], f[1], f[2])] = f[4].rsplit(".", 1)[-1]
    return out


def dependencies(work):
    """ghc flags for exactly the packages the compiler itself is built with (utf8-string, scientific and so on): the install
    plan of a dry run, so the versions cabal.project.freeze names, and nothing is built or downloaded"""
    d = os.path.join(work, "plan")
    must("cabal plan of the compiler", ["cabal", "build", "--dry-run", "--offline", "--builddir=" + d, "all"], ROOT)
    plan = json.load(open(os.path.join(d, "cache", "plan.json")))["install-plan"]
    ids = set()
    for unit in plan:
        if unit.get("pkg-name") != "elm": continue
        ids.update(unit.get("depends", []))
        for c in unit.get("components", {}).values(): ids.update(c.get("depends", []))
    ids -= {u["id"] for u in plan if u.get("pkg-name") == "elm"}
    store = must("finding the cabal store", ["cabal", "path", "--store-dir"], ROOT).strip().splitlines()[-1]
    version = plan and json.load(open(os.path.join(d, "cache", "plan.json")))["compiler-id"]
    dbs = sorted(glob.glob(os.path.join(store, version + "*", "package.db")))
    flags = ["-hide-all-packages"] + (["-package-db", dbs[-1]] if dbs else [])
    return flags + [x for i in sorted(ids) for x in ("-package-id", i)]


def stage(work, sources, modules, packages):
    """a source tree of the modules and what they import, export lists of the tested ones removed; its HIE files"""
    d = os.path.join(work, "stage")
    shutil.rmtree(d, ignore_errors=True)
    for x in hsread.DIRS: os.makedirs(os.path.join(d, x))
    closure = sources.closure(modules)
    for name, m in closure.items():
        write(os.path.join(d, m.path), hsread.without_exports(m.source) if name in modules else m.source)
    must("type checking the Haskell modules",
         ["ghc", "-v0", "-j1", "-fno-code", "-fwrite-interface", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie",
          "-i" + ":".join(hsread.DIRS)] + packages + [closure[m].path for m in modules] + ["+RTS", "-M6g", "-RTS"], d)
    return d, closure


def translate(t5, stagedir, work, modules):
    """module -> (Firmiana module name, {Haskell names left out: why}, number of UNMAPPED and PENDING)"""
    out = os.path.join(work, "translated")
    shutil.rmtree(out, ignore_errors=True)
    text = must("t5 translate", [t5, "translate", "--hie", "hie", "--out", out, "--lib", os.path.join(TOOL, "lib"), "--subset",
                                 "--names", os.path.join(TOOL, "t5-names.tsv")] + modules, stagedir, ok=(0, 2))     # 2: something is left out
    report = open(os.path.join(out, "t5-report.txt"), encoding="utf8").read()
    result, current = {}, None
    for line in report.splitlines():
        m = re.match(r"^([\w.]+): \d+ declarations, (\d+) UNMAPPED, (\d+) PENDING, .* -> (.*)$", line)
        if m:
            current = m.group(1)
            fmn = os.path.relpath(m.group(4), out)[:-len(".fmn")].replace("/", ".")
            result[current] = (fmn, {}, int(m.group(2)) + int(m.group(3)))
            continue
        m = re.match(r"^  LEFT OUT (.*?): (.*)$", line)
        if m and current: result[current][1][m.group(1)] = m.group(2)
    os.remove(os.path.join(out, "t5-report.txt"))
    return result, out, text


def defined(path):
    return set(re.findall(r"^([a-z]\w*)(?: :| [^:=\n]*=| =)", open(path, encoding="utf8").read(), re.M))


def record_aliases(path):
    """type alias name -> [field] of a translated module"""
    out = {}
    for m in re.finditer(r"^type alias (\w+)[\w ]*=\s*\{(.*?)\}[ \t]*$", open(path, encoding="utf8").read(), re.M | re.S):
        depth, part, parts = 0, "", []
        for c in m.group(2):
            depth += (c in "([{") - (c in ")]}")
            if c == "," and depth == 0: parts.append(part); part = ""
            else: part += c
        out[m.group(1)] = [p.split(":")[0].strip() for p in parts + [part]]
    return out


def mangled(name, have):
    """the Firmiana name of a Haskell value among the definitions of the translated module, or None"""
    base = name.rstrip("'")
    primes = len(name) - len(base)
    guess = base.lstrip("_") + ("_" if base.startswith("_") else "") + ("_%d" % primes if primes else "")
    for g in (guess, guess + "_"):
        if g in have: return g
    return None


def firmiana_lines(binary, total, cwd):
    """the printed lines; a crash or time out takes one line and the program is restarted after it"""
    lines, errors = [], []
    timeouts = 0
    while len(lines) < total and timeouts < TIMEOUTS:
        rc, out, err = run(limited(["stdbuf", "-oL", binary, str(len(lines))]), cwd, timeout=60)
        for l in out.split("\n"):
            if l.startswith("T5: "):
                try: lines.append(json.loads(l[4:]))
                except ValueError: lines.append(l[4:])
        if len(lines) >= total: break
        lines.append("TIMEOUT" if rc == 124 else "CRASH")
        timeouts += rc == 124
        errors.append((len(lines) - 1, rc, " ".join(err.split())[:200]))
    return lines, errors


class Module:
    """one tested module"""

    def __init__(self, name, a, sources, work, committed):
        self.name, self.a, self.work = name, a, os.path.join(work, name)
        self.committed = os.path.join(committed, name)
        self.plan = gen.Plan(sources, name)

    def build(self, sources, closure, stagedir, packages, translation, outdir, names, compiler, env):
        fmn, left_out, holes = translation[self.name]
        have = defined(os.path.join(outdir, *fmn.split(".")) + ".fmn")
        functions, fmn_names, unmapped = [], {}, []
        for f in self.plan.functions:
            if f.derived: functions.append(f); continue
            n = None if f.name in left_out else mangled(f.name, have)
            if n is None: unmapped.append((f.name, left_out.get(f.name, "not found in the translation")))
            else: fmn_names[f.name] = n; functions.append(f)
        # exposed names that are left out and could not be tested anyway still count as not translated
        unmapped += [(n, left_out[n]) for n, _ in self.plan.untested if n in left_out]
        self.unmapped = unmapped
        self.untested = [(n, why) for n, why in self.plan.untested if n not in left_out]
        self.functions = functions
        state = os.path.join(self.committed, "state.json")
        self.state = json.load(open(state)) if os.path.exists(state) else {}
        self.lost = [] if self.a.regen else [f for f in self.state.get("functions", []) if f not in [g.name for g in functions]]

        used = sorted(closure)
        hs_alias = {m: "H%d" % i for i, m in enumerate(used) if m in self.needed(sources)}
        fmn_of = lambda m: translation[m][0] if m in translation else "Compiler." + m
        fmn_alias = {m: a.replace("H", "M") for m, a in hs_alias.items()}
        fmn_imports = "".join("import %s as %s\n" % (fmn_of(m), fmn_alias[m]) for m in sorted(hs_alias))
        records = {}
        for home in hs_alias:
            if home not in translation: continue
            aliases = record_aliases(os.path.join(outdir, *translation[home][0].split(".")) + ".fmn")
            for data, (_, cons, _) in sources.module(home).datas.items():
                for con, _, fields in cons or []:
                    have_fields = aliases.get(names.get(("type", home, data), data))
                    if not fields or have_fields is None: continue
                    pairs = {f: mangled(f, set(have_fields)) for f in fields}
                    if None in pairs.values(): raise Failed("record %s.%s: a field is missing in the translation" % (home, data))
                    records[(home, con)] = pairs
        driver, cases, main, self.index = gen.emit(self.plan, functions, hs_alias, fmn_alias, fmn_imports, names, fmn_names, records)

        h = hashlib.sha256()
        for part in [str(gen.GENERATOR), driver, cases] + [closure[m].source for m in used if m in self.needed(sources)]:
            h.update(part.encode("utf8") + b"\0")
        digest = h.hexdigest()
        expected = os.path.join(self.committed, "expected.txt")
        fresh = self.state.get("hash") == digest and os.path.exists(expected)
        self.stale = not fresh and not self.a.regen
        write(os.path.join(self.work, "Driver.hs"), driver)
        if fresh and not self.a.regen:
            self.expected = open(expected, encoding="utf8").read().split("\n")[:-1]
        else:
            must("compiling the Haskell driver",
                 ["ghc", "-v0", "-j1", "-O0", "-i" + ":".join(os.path.join(stagedir, d) for d in hsread.DIRS), "-outputdir",
                  os.path.join(self.work, "hs"), os.path.join(self.work, "Driver.hs"), "-o", os.path.join(self.work, "want")]
                 + packages + ["+RTS", "-M6g", "-RTS"], self.work)
            self.expected = must("running the Haskell driver", [os.path.join(self.work, "want")], self.work).split("\n")[:-1]
        if len(self.expected) != len(self.index):
            raise Failed("Haskell printed %d lines for %d cases" % (len(self.expected), len(self.index)))
        if self.a.regen:
            write(os.path.join(self.committed, "Cases.fmn"), cases)
            write(expected, "".join(l + "\n" for l in self.expected))
            write(state, json.dumps({"hash": digest, "functions": [f.name for f in functions]}, indent=1) + "\n")

        p = os.path.join(self.work, "project")
        shutil.rmtree(p, ignore_errors=True)
        shutil.copytree(outdir, os.path.join(p, "src"))
        shutil.copytree(os.path.join(TOOL, "lib"), os.path.join(p, "src"), dirs_exist_ok=True)
        write(os.path.join(p, "src", "Cases.fmn"), cases)
        write(os.path.join(p, "src", "Main.fmn"), main)
        write(os.path.join(p, "elm.json"), json.dumps(
            {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
             "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
             "test-dependencies": {"direct": {}, "indirect": {}}}))
        must("fmn make", [compiler, "make", "src/Main.fmn", "--output=main.c"], p, env)
        must("gcc", ["gcc", "-O1", "-w", "-ffp-contract=off", "main.c", "-o", "main", "-lm", "-lpthread"], p)
        self.got, self.errors = firmiana_lines(os.path.join(p, "main"), len(self.index), p)

    def needed(self, sources):
        """the module and those that define a type in the signatures of its functions"""
        seen, out = set(), {self.name}

        def walk(t):
            if t[0] == "data":
                out.add(t[1])
                if repr(t) in seen: return
                seen.add(repr(t))
                for _, fields in sources.constructors(t):
                    for f in fields: walk(f)
                for x in t[3]: walk(x)
            elif t[0] == "tup":
                for x in t[1]: walk(x)
            else:
                for x in t[1:]:
                    if isinstance(x, tuple): walk(x)

        for f in self.plan.functions:
            for t in f.args + [f.result]: walk(t)
        return out

    def report(self):
        differing, shown, crashed = 0, {}, 0
        for i, (f, k, total, label, inputs) in enumerate(self.index):
            want = self.expected[i]
            got = self.got[i] if i < len(self.got) else "NOT RUN"
            crashed += "CRASH" in (want, got) or got == "TIMEOUT"
            if want == got: continue
            differing += 1
            shown[f.name] = shown.get(f.name, 0) + 1
            if shown[f.name] > SHOWN: continue
            a, b = want.encode("utf8"), got.encode("utf8")
            at = next((j for j, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
            why = "".join(" (exit %d %s)" % (rc, err) for j, rc, err in self.errors if j == i)
            print("FAIL %s.%s case %d/%d (%s): input %s | haskell %s | fmn %s%s | first difference at byte %d"
                  % (self.name, f.name, k, total, label[:160], cut(inputs), cut(want), cut(got), why, at + 1))
        for name, n in shown.items():
            if n > SHOWN: print("FAIL %s.%s: %d more cases not shown" % (self.name, name, n - SHOWN))
        for n in self.lost: print("FAIL %s.%s was tested before and is not translated (or not testable) now" % (self.name, n))
        for n, why in self.unmapped: print("note %s.%s not translated: %s" % (self.name, n, why))
        for n, why in self.untested: print("note %s.%s not tested: %s" % (self.name, n, why))
        if self.stale: print("note %s: the committed cases are stale; run with --regen" % self.name)
        total = len(self.index)
        print("t5 %s: %d functions, %d cases, %d equal, %d differing, %d crashed, %d UNMAPPED"
              % (self.name, len(self.functions), total, total - differing, differing, crashed, len(self.unmapped)))
        return len(self.functions), total, differing, len(self.lost)


def cut(s, n=300):
    return s if len(s) <= n else s[:n] + "...(%d characters)" % len(s)


def programs(t5, compiler, work):
    """the whole programs of firmiana-tools/t5/check, with the hand-written kernels: check/io, check/file (the system, and File) and
    check/doc: (checks, failed)"""
    sys.path.insert(0, os.path.join(TOOL, "check"))
    import check, docs, files, inio, kernels
    results = []

    def say(ok, text):
        results.append(ok)
        print(("ok    " if ok else "FAIL  ") + text)
        sys.stdout.flush()

    w = os.path.join(work, "programs")
    shutil.rmtree(w, ignore_errors=True); os.makedirs(w)
    env = dict(os.environ, ELM_HOME=kernels.home(w))
    env.pop("FIRMIANA_HOME", None)
    for part in (inio, files, docs):
        try: part.check(say, check.run, t5, compiler, env, w)
        except Exception as e: say(False, "%s: %s: %s" % (part.__name__, type(e).__name__, e))
    import selfhost
    try: selfhost.check(say, sys.modules[__name__], kernels, compiler, env, w)
    except Failed as e: say(False, "selfhost: %s" % e)
    return len(results), results.count(False)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("modules", nargs="*")
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--t5", help="the translator; default: built with cabal in firmiana-tools/t5")
    ap.add_argument("--work", default=os.path.join(ROOT, "dist-newstyle", "t5-harness"))
    ap.add_argument("--elm-home")
    ap.add_argument("--list", default=os.path.join(HERE, "modules.txt"))
    ap.add_argument("--regen", action="store_true", help="write Cases.fmn, expected.txt and state.json into firmiana-tests/t5/")
    a = ap.parse_args()
    names = a.modules or [l.split("#")[0].strip() for l in open(a.list) if l.split("#")[0].strip()]
    work = os.path.abspath(a.work)
    compiler = os.path.abspath(a.compiler)
    os.makedirs(work, exist_ok=True)
    env = environment(a.elm_home, work)

    errors, functions, cases, differing, lost = 0, 0, 0, 0, 0
    try:
        t5 = translator(a.t5)
        sources = hsread.Sources(ROOT)
        missing = [n for n in names if sources.module(n) is None]
        if missing: raise Failed("no such module: " + " ".join(missing))
        modules = [Module(n, a, sources, work, HERE) for n in names]
        packages = dependencies(work)
        stagedir, closure = stage(work, sources, names, packages)
        translation, outdir, _ = translate(t5, stagedir, work, names)
    except (Failed, hsread.Unsupported) as e:
        print("FAIL setup: %s" % e)
        print("t5: FAIL: setup")
        return 1
    table = table_names()
    for m in modules:
        try:
            m.build(sources, closure, stagedir, packages, translation, outdir, table, compiler, env)
            f, c, d, gone = m.report()
            functions += f; cases += c; differing += d; lost += gone
        except (Failed, hsread.Unsupported) as e:
            errors += 1
            print("FAIL %s: %s" % (m.name, e))
        sys.stdout.flush()
    ran, failed = (0, 0) if a.modules else programs(t5, compiler, work)
    if not a.modules:
        import pilots, pparser, presult
        for pilot in (pilots.check, presult.gate, pparser.gate):
            try: differing += pilot(sys.modules[__name__], t5, compiler, work, packages)
            except Failed as e: errors += 1; print("FAIL pilots: %s" % e)
    if errors or differing or lost or failed:
        print("t5: FAIL: %d of %d cases differ, %d modules not run, %d functions lost, %d checks of programs failed" % (differing, cases, errors, lost, failed))
        return 1
    print("t5: all equal (%d modules, %d functions, %d cases, %d checks of programs)" % (len(modules), functions, cases, ran))
    return 0


if __name__ == "__main__":
    sys.exit(main())
