#!/usr/bin/env python3
"""Gate step `checkfallback` (CHECK-FALLBACK, docs/notes/CHECK-FALLBACK.md): a program that an internal checker refuses is built again without
the pass at fault (terminal/src/CheckFallback.hs); under FMN_STRICT_CHECKS=1, which every gate sets, it is an error.

strict    FMN_STRICT_CHECKS is 1 in a step of gates.sh, in a command of gatelock.sh and in a job of nq/run.sh: each is run with it unset, and
          without the lines of the other two, and a planted fault must stop the compiler there
faults    planted faults (FIRMIANA_RC_MUTATE, FIRMIANA_TAIL_MUTATE, FIRMIANA_KNOWN_MUTATE) of every kind, the first --each N sites (0: all): each kind in one program (PROGRAMS), or every kind in --programs: strict: refused;
          otherwise exit 0, one line that names a pass, and the C is, byte for byte, that of a build without this pass, whose program
          prints what the program of an ordinary build prints
keep      FMN_KEEP_FAULTS=1, the fault in every run: the line names the pass that the fault is in; a fault in the counts that no pass
          answers stops with the refusal, as without the fallback
groups    (--programs all: by hand) every group of passes switched off, on the programs of ../rccheck_faults.py: the output of the ordinary build
commands  make (C, a program, a development build, JSON reports), run (output, arguments, input, environment, exit code), test, a page, a .gui,
          the compile of the playground; a child that is refused; no file left behind

usage: run.py --elm BIN --elm-home DIR [--only strict,faults,keep,groups,commands] [--each N] [--step K] [--programs a,b|all] [-j 2]
last line: checkfallback: N ok, 0 failed"""
import argparse, concurrent.futures as cf, json, os, re, shutil, subprocess, sys, tempfile, threading

HERE = os.path.dirname(os.path.abspath(__file__)); TESTS = os.path.dirname(HERE); ROOT = os.path.dirname(TESTS)
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--", "timeout", "-k", "5"]
CC = "tcc" if shutil.which("tcc") else "gcc"      # the quick one: outputs are compared, not times
LINE = "Firmiana: an internal check refused an optimisation: "
KINDS = ["", "r", "s", "p", "v", "u", "d", "n", "o", "q", "i", "k", "c", "l", "f", "w", "a", "b", "e", "j", "h", "g", "t"]
SAYS = {"h": "hoist check:", "g": "range guard check:", "t": "stride guard check:"}      # every other kind: "rc check:"
# the gate: each kind of fault in one program that has it ("K": FIRMIANA_KNOWN_MUTATE, "": a count)
# "T": FIRMIANA_TAIL_MUTATE=TwinName .., a twin that captures something else than its function (Firmiana.Mono.CGen.TwinCaptures)
TWINS = ["TwinName", "TwinClass", "TwinLoss"]
PROGRAMS = {"fib": ["K", ""], "clo": ["T"], "rcroots": ["v", "u"], "borrowpath": ["d"], "reusetree": ["r", "n", "k", "c", "l", "f"], "readorder": ["o", "q"], "slots": ["w", "i"], "takeset": ["a", "s", "K"], "strgrow": ["b", "e"], "constlet": ["j"],
            "e1p/H1Helper": ["p"], "hoist1/cases/A1Fill": ["h"], "rangeguard/cases/G2Grid": ["g"], "strideguard/cases/A2Faults": ["t"]}
ALL = """fib lists acc clo dict letnum str2 inl clos vecself recfn known14 known15 known16 rcroots rcalias lazyrc borrowpath reusetree readorder slots
takeset strgrow constlet nestupd readorder-review/Another e1p/H1Helper e1p/H2HelperFull e1p/H3CallerLive e1p/H4TwoLevel e1p/H5Nested e1p/H6DictUpd e1p/H7Closure""".split()
LOOPS = ["%s/cases/%s" % x for x in (("hoist1", "A1Fill"), ("hoist1", "A3Swap"), ("hoist1", "A6Nested"), ("rangeguard", "G2Grid"), ("rangeguard", "G4TwoVectors"), ("strideguard", "A2Faults"))]
# keep: (program, fault, the group that must be named; None: refused to the end)
KEPT = [("hoist1/cases/A1Fill", "h0", "hoist"), ("rangeguard/cases/G2Grid", "g0", "rangeguard"), ("strideguard/cases/A2Faults", "t0", "strideguard"),
        ("reusetree", "k0", "reuse"), ("reusetree", "c0", "keep"), ("reusetree", "f0", "tokencall"), ("takeset", "a0", "take"), ("readorder", "o0", "readorder"), ("slots", "w0", "unbox"),
        ("reusetree", "n0", "reuse"), ("reusetree", "l0", "reuse"), ("e1p/H1Helper", "p0", "leafsplit"), ("strgrow", "b0", "strgrow"), ("strgrow", "e0", "strgrow"), ("constlet", "j0", "constlet"), ("clo", "TwinName", "steal"), ("fib", "0", None)]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def groups():
    """the table of terminal/src/CheckFallback.hs: key -> (name, switches)"""
    text = open(os.path.join(ROOT, "terminal", "src", "CheckFallback.hs")).read()
    known = re.search(r'^knownName =\n  "([^"]*)"', text, re.M).group(1)
    out = {}
    for key, name, switches in re.findall(r'Group "(\w+)"\s+("[^"]*"|knownName)\s+\[([^\]]*)\]', text):
        out[key] = (known if name == "knownName" else name.strip('"'), {"FIRMIANA_" + s: "1" for s in re.findall(r'"(\w+)"', switches)})
    every = {}
    for _, switches in out.values(): every.update(switches)
    out["all"] = ("more than one pass", every)
    return out


class T:
    def __init__(self, a):
        self.a = a; self.ok = self.bad = 0; self.lock = threading.Lock(); self.groups = groups(); self.byname = {name: key for key, (name, _) in self.groups.items()}
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_") and k not in ("FMN_STRICT_CHECKS", "FMN_KEEP_FAULTS", "FMN_CHECK_RETRY")}
        self.tmp = os.path.join(a.work, "tmp"); os.makedirs(self.tmp); self.env["TMPDIR"] = self.tmp

    def check(self, name, problem, quiet=False):
        with self.lock:
            if problem: self.bad += 1; print("FAIL %s: %s" % (name, str(problem)[-1200:]), flush=True)
            else:
                self.ok += 1
                if not quiet: print("ok   %s" % name, flush=True)

    def sh(self, cmd, cwd, home, limit=300, stdin=None, **env):
        p = subprocess.run(CAP + [str(limit)] + cmd, cwd=cwd, env=dict(self.env, ELM_HOME=home, **env), capture_output=True, text=True, errors="replace", input=stdin if stdin is not None else "")
        return p.returncode, p.stdout, p.stderr


def project(t, name, dst):
    """a copy of the program: (directory, module file)"""
    if "/cases/" in name:
        os.makedirs(os.path.join(dst, "src")); shutil.copy(os.path.join(TESTS, name + ".fmn"), os.path.join(dst, "src", "Main.fmn"))
        json.dump(ELM_JSON, open(os.path.join(dst, "elm.json"), "w"))
        return dst, "Main.fmn"
    d, _, one = name.partition("/")
    shutil.copytree(os.path.join(TESTS, d), dst, ignore=shutil.ignore_patterns("elm-stuff", "__pycache__", "elm-home*"))
    return dst, one + ".fmn" if one else sorted(f for f in os.listdir(os.path.join(dst, "src")) if f.endswith((".fmn", ".elm")))[0]


class Program:
    """one program and one package home: the runs of one thread"""
    def __init__(self, t, name, tag=""):
        self.t = t; self.name = name; self.dir, self.mod = project(t, name, os.path.join(t.a.work, tag + name.replace("/", "-")))
        self.home = self.dir + "-home"; subprocess.run(["cp", "-r", "--reflink=auto", t.a.elm_home, self.home], check=True)
        self.clean = {}; self.out = {}

    def c(self, *flags, **env):
        f = os.path.join(self.dir, "x.c")
        if os.path.exists(f): os.remove(f)
        rc, o, e = self.t.sh([self.t.a.elm, "make", "src/" + self.mod, "--output=x.c", *(flags or ("--rc",))], self.dir, self.home, **env)
        return rc, o, e, open(f).read() if os.path.exists(f) else None

    def without(self, key):
        """the C of a build with this group of passes switched off ("": an ordinary build)"""
        if key not in self.clean: self.clean[key] = self.c(**(self.t.groups[key][1] if key else {}))
        return self.clean[key]

    def runs(self, key):
        """what the program of that C prints"""
        if key not in self.out:
            text = self.without(key)[3]
            if text is None: self.out[key] = "no C"; return self.out[key]
            if key and text == self.without("")[3]: self.out[key] = self.runs(""); return self.out[key]
            open(os.path.join(self.dir, "p.c"), "w").write(text)
            p = subprocess.run([CC, "-std=c99", "-O1", "-w", *([] if CC == "tcc" else ["-ffp-contract=off"]), "p.c", "-o", "p", "-lm", "-lpthread"], cwd=self.dir, capture_output=True, text=True)
            self.out[key] = p.stderr[-800:] if p.returncode else self.t.sh(["./p"], self.dir, self.home, 120)
        return self.out[key]

    def close(self): shutil.rmtree(self.dir, ignore_errors=True); shutil.rmtree(self.home, ignore_errors=True)


def named(t, text):
    lines = [l for l in text.splitlines() if l.startswith(LINE)]
    if len(lines) != 1: return None, "%d lines that name a pass: %s" % (len(lines), text[-600:])
    name = lines[0][len(LINE):].split(". Your program")[0]
    return (t.byname[name], None) if name in t.byname else (None, "an unknown name: " + lines[0])


def fell_back(t, p, result):
    """the problem of a result of p.c(), or None, and the group that it names"""
    rc, o, e, c = result
    if rc != 0: return "exit %d: %s" % (rc, (o + e)[-800:]), None
    key, why = named(t, e)
    if why: return why, None
    if c != p.without(key)[3]: return "the C is not that of a build without %s" % key, key
    if p.runs(key) != p.runs(""): return "without %s the program prints something else:\n%s\n%s" % (key, p.runs("")[:1], p.runs(key)), key
    return None, key


# FAULTS

def faults_of(t, name):
    p = Program(t, name); wanted = None if t.a.programs else PROGRAMS[name]
    try:
        rc, o, e, c = p.without("")
        if rc or LINE in e: t.check("%s: an ordinary build" % name, "exit %d: %s" % (rc, (o + e)[-800:])); return {}
        used = {}
        plants = [("FIRMIANA_KNOWN_MUTATE", "", None)] + [("FIRMIANA_RC_MUTATE", k, SAYS.get(k, "rc check:")) for k in KINDS]
        plants += [("FIRMIANA_TAIL_MUTATE", "T", "internal: twin captures: ")] if wanted else []
        for variable, kind, says in plants:
            if wanted and ("K" if says is None else kind) not in wanted: continue
            n = tried = 0
            while t.a.each == 0 or tried < t.a.each or kind == "T":
                if kind == "T" and n == len(TWINS): break
                value = "1" if says is None else TWINS[n] if kind == "T" else "%s%d" % (kind, n)
                rc, o, e, c = p.c(FMN_STRICT_CHECKS="1", **{variable: value})
                if "FIRMIANA_RC_MUTATE: there is no" in o + e: break
                label = "%s %s=%s" % (name, variable[9:], value)
                wrong = None if rc == 1 and (says or "closed check:") in e and LINE not in e else "strict: exit %d: %s" % (rc, (o + e)[-600:])
                if not wrong:
                    result = p.c(**{variable: value})
                    if says is None:       # Known goes on by itself: its later parts (ListFuse, K4) stay on
                        key, wrong = named(t, result[2]); wrong = wrong or (None if result[0] == 0 and key == "known" and result[3] == p.c(FIRMIANA_NO_KNOWN="1")[3] else "Known: exit %d, %s, or another C than without it" % (result[0], key))
                    else: wrong, key = fell_back(t, p, result)
                    if kind == "T" and not wrong and key != "steal": wrong = "it names %s, not steal" % key
                    used[key] = used.get(key, 0) + 1
                t.check(label, wrong, quiet=True)
                tried += 1; n += t.a.step if kind == "" and says else 1
                if says is None: break
            if wanted and tried == 0: t.check("%s has a fault of the kind %s" % (name, kind or "count"), "none")
            used["=" + (kind or ("known" if says is None else "count"))] = tried
        return used
    finally: p.close()


def faults(t, pool):
    names = t.a.programs or list(PROGRAMS)
    for name, used in zip(names, pool.map(lambda n: faults_of(t, n), names)):
        print("     %-28s faults %s; without %s" % (name, " ".join("%s %d" % (k[1:], v) for k, v in used.items() if k[0] == "=" and v), " ".join("%s %d" % (k, v) for k, v in used.items() if k and k[0] != "=")), flush=True)


# KEEP

def keep(t, pool):
    def one(case):
        name, fault, want = case
        p = Program(t, name, "keep-%s-" % fault)
        try:
            result = p.c(FMN_KEEP_FAULTS="1", **{"FIRMIANA_TAIL_MUTATE" if fault in TWINS else "FIRMIANA_RC_MUTATE": fault})
            if want is None:
                rc, _, e, c = result
                wrong = None if rc == 1 and "rc check:" in e and LINE not in e and c is None else "exit %d: %s" % (rc, e[-600:])
            else:
                wrong, key = fell_back(t, p, result)
                if not wrong and key != want: wrong = "it names %s, not %s" % (key, want)
            t.check("keep: %s %s: %s" % (name, fault, want or "refused to the end"), wrong)
        finally: p.close()
    list(pool.map(one, KEPT))


# GROUPS

def every_group(t, pool):
    def one(name):
        p = Program(t, name, "groups-")
        try:
            for key in t.groups:
                rc, o, e, c = p.without(key)
                wrong = "exit %d: %s" % (rc, (o + e)[-600:]) if rc or LINE in e else None if p.runs(key) == p.runs("") else "%s\n%s" % (p.runs("")[:1], p.runs(key))
                t.check("%s without %s" % (name, key), wrong, quiet=True)
            print("     %-28s %d groups" % (name, len(t.groups)), flush=True)
        finally: p.close()
    list(pool.map(one, t.a.programs or ALL))


# COMMANDS

def commands(t, pool):
    p = Program(t, "checkfallback/Args", "cmd-"); elm = t.a.elm; src = "src/Args.fmn"      # a program without Debug, which --optimize refuses
    fault = {"FIRMIANA_RC_MUTATE": "0"}
    def names(what, r, more=None):
        key, why = named(t, r[2]); t.check(what, "exit %d: %s" % (r[0], (r[1] + r[2])[-600:]) if r[0] else why or more)
    want = (7, "one|two words|a line\n", "")
    def built(name): r = t.sh(["./" + name, "one", "two words"], p.dir, p.home, stdin="a line\n"); return None if r == want else r
    names("make --output=PROG --optimize", t.sh([elm, "make", src, "--output=a", "--optimize"], p.dir, p.home, **fault), built("a"))
    names("make --output=PROG (development)", t.sh([elm, "make", src, "--output=b"], p.dir, p.home, **fault), built("b"))
    if not t.a.self: names("make with +RTS arguments", t.sh([elm, "make", src, "--output=x.c", "+RTS", "-M3g", "-RTS"], p.dir, p.home, **fault))
    rc, o, e = t.sh([elm, "make", src, "--output=x.c", "--report=json"], p.dir, p.home, **fault)
    t.check("make --report=json: nothing but JSON", None if rc == 0 and e == "" else "exit %d: %s" % (rc, e[-600:]))
    for more in ([], ["--optimize"]):
        r = t.sh([elm, "run", *more, src, "--", "one", "two words"], p.dir, p.home, stdin="a line\n", **fault)
        names("run %s: arguments, input, exit code, and the program's output alone on stdout" % " ".join(more), (0,) + r[1:], None if r[:2] == want[:2] else r)
    r = t.sh([elm, "run", src, "--", "env"], p.dir, p.home, FIRMIANA_NO_LIFT="1", **fault)
    names("run: the program has the user's environment", (0,) + r[1:], None if r[0] == 7 and r[1].split() == ["FIRMIANA_NO_LIFT"] else r)
    d2 = os.path.join(t.a.work, "tests"); shutil.copytree(os.path.join(TESTS, "test1", "project"), d2, ignore=shutil.ignore_patterns("elm-stuff"))
    a, b = t.sh([elm, "test", "--seed=1"], d2, p.home, 600), t.sh([elm, "test", "--seed=1"], d2, p.home, 600, **fault)
    key, why = named(t, b[2]); t.check("test", why or (None if a[0] == b[0] and "Passed:" in a[1] and re.sub(r"\d+ ms", "", a[1]) == re.sub(r"\d+ ms", "", b[1]) else (a[0], b[0], a[1][-300:], b[1][-300:])))

    page = os.path.join(t.a.work, "page"); os.makedirs(os.path.join(page, "src")); shutil.copy(os.path.join(HERE, "src", "Page.fmn"), os.path.join(page, "src", "Page.fmn"))
    outline = json.loads(json.dumps(ELM_JSON)); outline["dependencies"] = {"direct": {"elm/browser": "1.0.2", "elm/core": "1.0.5", "elm/html": "1.0.0"}, "indirect": {"elm/json": "1.1.3", "elm/time": "1.0.0", "elm/url": "1.0.0", "elm/virtual-dom": "1.0.3"}}
    json.dump(outline, open(os.path.join(page, "elm.json"), "w"))
    if os.environ.get("WASI_SDK_PATH"):
        r = t.sh([elm, "make", "src/Page.fmn"], page, p.home, 600, **fault)
        names("make: a page", r, None if os.path.getsize(os.path.join(page, "index.html")) > 10000 else "no page")
        # as guiapp/run.py: a compiler with a made-up GUI host beside it
        gui = os.path.join(t.a.work, "prefix", "bin", "fmn"); host = os.path.join(t.a.work, "prefix", "share", "firmiana", "gui-host")
        os.makedirs(os.path.dirname(gui)); os.makedirs(os.path.dirname(host)); shutil.copy(elm, gui); open(host, "wb").write(b"\x7fELF made-up host\0" * 999); os.chmod(host, 0o755)
        r = t.sh([gui, "make", "src/Page.fmn", "--output=App.gui", "--target=wasm"], page, p.home, 600, **fault)
        names("make --output=App.gui", r, None if os.path.exists(os.path.join(page, "App.gui")) else "no app")
        r = t.sh([elm, "__playground-compile", "3500", "make", "src/Page.fmn", "--output=play.html", "--target=wasm"], page, p.home, 600, **fault)
        names("the playground's compile", r, None if os.path.exists(os.path.join(page, "play.html")) else "no page")
    else: print("     pages: SKIP (WASI_SDK_PATH is not set)")

    f = os.path.join(t.tmp, "refused"); open(f, "w").close()
    r = t.sh([elm, "make", src, "--output=x.c"], p.dir, p.home, FMN_CHECK_RETRY="hoist::" + f, **fault)
    t.check("a refused child writes to its file and starts nothing", None if r[0] == 1 and LINE not in r[2] and "rc check:" not in r[2] and open(f).read() == "refused" else r)
    os.remove(f)
    r = t.sh([elm, "make", src, "--output=x.c"], p.dir, p.home, FMN_CHECK_RETRY="all::" + f, **fault)
    t.check("the last child prints the refusal", None if r[0] == 1 and "rc check:" in r[2] and not os.path.exists(f) else r)
    left = [x for x in os.listdir(t.tmp) if x.startswith("firmiana-")]
    t.check("no file is left behind", left)
    p.close()


# STRICT

def strict(t):
    """each script that sets the switch, alone: copies of the scripts in which the others do not"""
    p = Program(t, "fib", "strict-"); rc = p.without("")[0]; assert rc == 0
    top = os.path.join(t.a.work, "scripts", "repo"); os.makedirs(os.path.join(top, "nq")); os.makedirs(os.path.join(top, "firmiana-tests"))
    said = r"^export FMN_STRICT_CHECKS=1\b.*\n"
    texts = {f: open(os.path.join(ROOT, f)).read() for f in ("firmiana-tests/gates.sh", "firmiana-tests/gatelock.sh", "nq/run.sh")}
    for f in os.listdir(TESTS):
        if f not in ("gates.sh", "gatelock.sh"): os.symlink(os.path.join(TESTS, f), os.path.join(top, "firmiana-tests", f))
    shutil.copy(os.path.join(ROOT, "nq", "pincheck.sh"), os.path.join(top, "nq"))
    probe = "cd '%s' && ELM_HOME='%s' FIRMIANA_RC_MUTATE=0 '%s' make 'src/%s' --output=x.c --rc; echo \"probe: exit $? strict=$FMN_STRICT_CHECKS\"" % (p.dir, p.home, t.a.elm, p.mod)
    env = {k: v for k, v in t.env.items() if not k.startswith("NQ_")}; env.update(GATES_NOLOCK="1", CLAUDE_CODE_TMPDIR=t.tmp)

    def scripts(only):
        for f, text in texts.items():
            assert len(re.findall(said, text, re.M)) == 1, f
            open(os.path.join(top, f), "w").write(text if f == only else re.sub(said, "", text, flags=re.M))

    def ran(what, cmd, log=None, **more):
        q = subprocess.run(CAP + ["600"] + cmd, cwd=top, env=dict(env, **more), capture_output=True, text=True, errors="replace")
        text = q.stdout + q.stderr + (open(log()).read() if log and log() else "")
        return text

    def judged(what, text, on=True):
        good = "probe: exit 1 strict=1" in text and "rc check:" in text and LINE not in text if on else "probe: exit 0 strict=\n" in text and LINE in text
        t.check(what, None if good else text)

    lock = os.path.join(top, "firmiana-tests", "gatelock.sh"); scripts("firmiana-tests/gatelock.sh")
    judged("strict: a command of gatelock.sh", ran("gatelock", ["bash", lock, "run", "-x", "probe", "sh", "-c", probe]))
    scripts(None); judged("control: no script sets it: built again", ran("control", ["bash", lock, "run", "-x", "probe", "sh", "-c", probe]), on=False)

    # gates.sh: its text before the first step, then one step
    scripts("firmiana-tests/gates.sh"); g = open(os.path.join(top, "firmiana-tests", "gates.sh")).read(); at = re.search(r"^step [a-z0-9-]+", g, re.M).start()
    sub = os.path.join(top, "firmiana-tests", "gates-subset.sh"); open(sub, "w").write(g[:at] + "step probe; ( " + probe + " )\n")
    os.makedirs(os.path.join(t.a.work, "gs"))
    W = os.path.dirname(ROOT); sed = open(sub).read(); sed = re.sub(r"^W=\$\(cd.*$", "W='%s'; R='%s'" % (W, top), sed, count=1, flags=re.M); open(sub, "w").write(sed)
    judged("strict: a step of gates.sh", ran("gates", ["bash", sub], S=os.path.join(t.a.work, "gs"), BIN=t.a.elm))

    # nq/run.sh: a job with one command, in a scratch repository
    scripts("nq/run.sh"); wt = os.path.join(t.a.work, "scripts", "wt"); os.makedirs(wt); open(os.path.join(wt, "probe.sh"), "w").write(probe + "\n")
    git = lambda *x: subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *x], cwd=wt, check=True, capture_output=True, text=True).stdout.strip()
    git("init", "-q", "-b", "main"); git("add", "-A"); git("commit", "-q", "-m", "probe"); commit = git("rev-parse", "HEAD"); q = os.path.join(t.a.work, "scripts", "q"); os.makedirs(os.path.join(q, "jobs"))
    open(os.path.join(q, "jobs", "20261227-000000-probe.job"), "w").write("NAME='probe'\nWORKTREE='%s'\nBRANCH='main'\nCOMMIT=%s\nSTEPS='run:probe.sh'\nBIN=''\nMINFREE_GB=1\nSUBMITTED='now'\nMERGE_REASON=''\n" % (wt, commit))
    logs = lambda: next((os.path.join(q, "logs", f) for f in os.listdir(os.path.join(q, "logs")) if f.endswith(".log")), None) if os.path.isdir(os.path.join(q, "logs")) else None
    judged("strict: a job of nq/run.sh", ran("nq", ["sh", os.path.join(top, "nq", "run.sh"), "--once"], logs, NQ_DIR=q, NQ_LOCK=os.path.join(t.a.work, "nqlock"), NQ_JOBS="1"))
    if t.a.gate: t.check("strict: this step's own environment", None if os.environ.get("FMN_STRICT_CHECKS") == "1" else "FMN_STRICT_CHECKS is not 1")
    p.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--only", default="strict,faults,keep,commands"); ap.add_argument("--each", type=int, default=1); ap.add_argument("--step", type=int, default=1, help="with --each 0: every STEP-th fault in the counts")
    ap.add_argument("--programs"); ap.add_argument("-j", type=int, default=2); ap.add_argument("--gate", action="store_true", help="run by gates.sh"); ap.add_argument("--self", action="store_true", help="BIN is the self-hosted compiler")
    a = ap.parse_args(); a.elm = os.path.abspath(a.elm); a.elm_home = os.path.abspath(a.elm_home); a.programs = ALL if a.programs == "all" else a.programs.split(",") if a.programs else None
    a.work = tempfile.mkdtemp(prefix="checkfb-", dir=os.environ.get("TMPDIR"))
    t = T(a); parts = a.only.split(",")
    try:
        with cf.ThreadPoolExecutor(a.j) as pool:
            if "strict" in parts: strict(t)
            if "faults" in parts: faults(t, pool)
            if "keep" in parts: keep(t, pool)
            if "groups" in parts: every_group(t, pool)
            if "commands" in parts: commands(t, pool)
    finally: shutil.rmtree(a.work, ignore_errors=True)
    print("checkfallback: %d ok, %d failed" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__": sys.exit(main())
