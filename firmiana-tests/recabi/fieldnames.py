"""FIX-FIELDS (Firmiana.Mono.FieldOrder): records whose field names are not ASCII, a part of the step recabi (run.py).

A record's fields are in the order of Elm's `Name`: the length in BYTES, then the bytes. `{ é : Int, ab : Int }` is ab, é; by characters it
would be é, ab, and a place of the compiler that counts them swaps the values. Programs fieldnames/src/Field*.elm: same classes (a swap is a
wrong value), mixed classes (a crash, or a program the C generator refuses), rows, constants computed at compile time, ports with flags and
Json; FieldOthers: the other names that take any letter (Firmiana.Mono.CGen.CName). Expected outputs from Elm 0.19.3 (run.py --golden).
FieldWorker.fmn (a record to a process and back) and FieldDerive.fmn (derived compare and hash; C only) have no Elm form: their expected
outputs are written by hand (fieldnames/expected).
Legs: --rc with gcc and clang, gcc with ASan/UBSan and FMN_STATS (0 live), gcc -DFMN_DROP_ALL, --no-rc, WebAssembly (wasmtime), JavaScript.
"""
import json, os, shutil, subprocess
from concurrent.futures import ThreadPoolExecutor

from run import CAP, RT, SAN, WARN, output, project      # noqa: E402  (iter/run.py, as run.py)

HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fieldnames")
RUNJS = os.path.join(HERE, "..", "..", "effects3", "ref", "run3.js")
PROGRAMS = ["FieldSame", "FieldMixed", "FieldRows", "FieldConst", "FieldPorts", "FieldOthers", "FieldWorker", "FieldDerive"]
BY_HAND = ["FieldWorker", "FieldDerive"]
C_ONLY = ["FieldDerive"]      # JavaScript refuses a `derive` line
MODULES = {"FieldOthers": ("Nandu.elm", "Été/Ñandú.elm")}      # a module the program imports: its file here (git quotes other names) and there
FLAGS = {"FieldPorts": {"𝑥": True, "abcd": None, "ab": 4, "a中": [{"ab": 2, "é": 1}, {"é": 3, "ab": 4}], "ö": "flags"}}
# flags with several wrong fields: refused for the one that Elm's decoder tries first
BAD_FLAGS = {"FieldPorts": {"𝑥": 1, "abcd": None, "ab": "no", "a中": 3, "ö": 2}}
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def source(name):
    return os.path.join(HERE, "src", name + (".fmn" if name in BY_HAND else ".elm"))


def expected(name, suffix=".out"):
    return os.path.join(HERE, "expected", name + suffix)


def setup(d, name):
    project(d, [source(name)], ELM_JSON)
    if name in MODULES:
        here, there = MODULES[name]; to = os.path.join(d, "src", there)
        os.makedirs(os.path.dirname(to)); shutil.copy(os.path.join(HERE, "src", here), to)


def environment(env, name, bad=False):
    """the program's variables: a virtual clock, and for the ports program its flags and what is sent to it"""
    more = {"FMN_TIME": "1700000000000"}
    if name in FLAGS: more["FMN_FLAGS"] = json.dumps((BAD_FLAGS if bad else FLAGS)[name], ensure_ascii=False)
    ports = os.path.join(HERE, "src", name + ".in")
    if os.path.exists(ports): more["FMN_PORTS_IN"] = ports
    return dict(env, **more), more


def node(js, name, env):
    return subprocess.run(CAP + ["node", RUNJS, js, name], capture_output=True, text=True, env=env)


def golden(a, t, env, tmp, name):
    if name in BY_HAND: return
    d = os.path.join(tmp, "golden-" + name); setup(d, name)
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(os.path.join(d, "x.js"), name, environment(env, name)[0])
    if r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(expected(name), "w").write(output(r))
    if name in BAD_FLAGS:
        r = node(os.path.join(d, "x.js"), name, environment(env, name, True)[0])
        if not r.returncode: t.fail("golden %s: the wrong flags were taken" % name); return
        open(expected(name, ".err"), "w").write(r.stderr)
    t.good("golden %s written" % name)


def program(a, t, env, tmp, name):
    d = os.path.join(tmp, name); setup(d, name); src = "src/" + os.path.basename(source(name))
    want = open(expected(name)).read()
    env1, more = environment(env, name)
    # one after another: two compilers in one project would share its elm-stuff
    built = set()
    for out, flags in [("rc.c", ["--rc"]), ("norc.c", [])] + ([] if name in C_ONLY else [("x.js", [])]) + ([] if a.no_wasm else [("rc.wasm", ["--rc", "--target=wasm"])]):
        p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
        if p.returncode: t.fail("%s %s: compiler %s" % (name, out, (p.stdout + p.stderr)[-1500:])); continue
        built.add(out)

    def native(leg):
        c, cc, flags, kind = leg
        exe = os.path.join(d, "%s_%s_%s" % (c[:-2], cc, kind or "o2"))
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm", "-pthread"], capture_output=True, text=True, env=env)
        tag = " ".join([name, c, cc] + [kind] * bool(kind))
        if b.returncode or b.stderr: return [(tag, None, b.stderr[-600:], False)]
        runs = [(tag, subprocess.run(CAP + [exe], capture_output=True, text=True, env=env1, cwd=d), kind, False)]
        if name in BAD_FLAGS and kind == "san":
            bad = environment(env, name, True)[0]
            runs.append((tag + " wrong flags", subprocess.run(CAP + [exe], capture_output=True, text=True, env=bad, cwd=d), "", True))
        return runs

    def other(leg):
        if leg == "x.js": return [(name + " x.js node", node(os.path.join(d, leg), name, env1), "", False)]
        opts = [x for k, v in more.items() for x in ("--env", "%s=%s" % (k, v))] + ["--dir", os.path.join(HERE, "src")]
        cmd = [os.environ.get("WASMTIME", "wasmtime"), "run", *opts, os.path.join(d, leg)]
        return [(name + " rc.wasm wasmtime", subprocess.run(CAP + cmd, capture_output=True, text=True, env=env, cwd=d), "", False)]

    legs = [("rc.c", "gcc", WARN, ""), ("rc.c", "clang", WARN, ""), ("rc.c", "gcc", WARN + SAN, "san"),
            ("rc.c", "gcc", WARN + ["-DFMN_DROP_ALL"], "dropall"), ("norc.c", "gcc", WARN, "")]
    with ThreadPoolExecutor(2) as pool:
        jobs = [pool.submit(native, leg) for leg in legs if leg[0] in built] + [pool.submit(other, w) for w in ("x.js", "rc.wasm") if w in built]
        results = [r for j in jobs for r in j.result()]
    for tag, r, kind, refused in results:
        if r is None: t.fail("%s: %s" % (tag, kind)); continue
        got = output(r)
        if refused:
            text = open(expected(name, ".err")).read()
            if r.returncode and r.stderr.strip().startswith(text.strip()): t.good(tag)
            else: t.fail("%s: exit %d, not Elm's refusal: %s" % (tag, r.returncode, r.stderr[-600:]))
        elif r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
        elif got != want:
            diff = [(x, y) for x, y in zip(got.splitlines(), want.splitlines()) if x != y]
            t.fail("%s: output differs (%d/%d lines): %s" % (tag, len(got.splitlines()), len(want.splitlines()), diff[:4]))
        elif kind == "san" and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        elif kind == "dropall" and not any(l.startswith("FMN_DROP_ALL:") and " 0 bad, 0 live " in l for l in r.stderr.splitlines()):
            t.fail("%s: the FMN_DROP_ALL check: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)
