"""jsc/resolve_check.py -- JS-d2, risk 1 of docs/JS-FEATURES-DESIGN.md section 8: the JavaScript elaboration chooses the same member
as the C specializer.

Each program is built to JavaScript and to C with FMN_RESOLVE_TRACE set (Firmiana.ResolveTrace): both sides write a line per choice of
the function for `a has m` at a type, `side member head choice` (choice `member`: the type's own member; `builtin`: elm/core's).
C is the oracle: every JavaScript line must have a C line with the same member and head and the same choice.
  DIFF     a (member, head) whose choices differ: blocks the slice unless listed in KNOWN
  js-only  a JavaScript choice C never made (the use is not reached from `main`, so C does not specialize it): counted, not an error
  dict     JavaScript passed a hidden parameter (rule 2): C has no counterpart (it knows the exact type), not compared
Programs: every jsd1-*, jsd2-* and jsd3-* case of jsc, and every RUN case (js+c or c) of firmiana-tests/attach that has a constrained call.

  python3 resolve_check.py --elm BIN [-j 4] [--only a,b]
"""

import argparse, concurrent.futures as cf, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "attach"))
import jsd1, jsd2, jsd3                                                     # noqa: E402
sys.path.insert(0, os.path.join(HERE, ".."))
import fmnsource                                                         # noqa: E402  (fix/elm-strict)
import workerhome                                                       # noqa: E402  GATES-speed: one ELM_HOME per worker thread
from run import root                                                        # noqa: E402

ATTACH = os.path.join(HERE, "..", "attach")
KNOWN = {}      # (member, head): reason


def elm_json(deps):
    direct = {"elm/core": "1.0.5"}
    for d in deps: direct[d] = {"elm/json": "1.1.3"}.get(d, "1.0.0")
    return {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": direct, "indirect": {} if "elm/json" in direct else {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def programs(only):
    out = []
    for name, mk in jsd1.cases() + jsd2.cases() + jsd3.cases():
        src, _ = mk()
        src = fmnsource.rename(src if isinstance(src, dict) else {"Main.elm": src})     # fix/elm-strict
        out.append((name, src, fmnsource.main_of(src), []))
    for line in open(os.path.join(ATTACH, "expected.tsv")):
        f = line.rstrip("\n").split("\t")
        if len(f) < 2 or f[0].startswith("#") or f[1] != "RUN": continue
        d = os.path.join(ATTACH, "cases", f[0])
        files = {}
        for dirpath, _, names in os.walk(d):
            for n in names:
                if n.endswith((".elm", ".fmn")): files[os.path.relpath(os.path.join(dirpath, n), d)] = open(os.path.join(dirpath, n)).read()
        if not any("has " in t for t in files.values()): continue
        meta = json.load(open(os.path.join(d, "case.json"))) if os.path.exists(os.path.join(d, "case.json")) else {}
        if meta.get("c_only") or meta.get("deps"): continue
        out.append(("attach:" + f[0], files, meta.get("main", fmnsource.main_of(files)), meta.get("deps", [])))
    if only:
        want = set(only.split(","))
        out = [p for p in out if p[0] in want]
    return out


def trace(elm, home, work, main, kind):
    path = os.path.join(work, "trace-" + kind)
    if os.path.exists(path): os.remove(path)
    env = dict(os.environ, FIRMIANA_HOME=home, ELM_HOME=home, FMN_RESOLVE_TRACE=path)
    shutil.rmtree(os.path.join(work, "elm-stuff"), ignore_errors=True)       # every module is compiled (and traced) again
    subprocess.run([elm, "make", "src/" + main, "--output=" + ("x.js" if kind == "js" else "x.c")], cwd=work, env=env, capture_output=True, text=True)
    lines = open(path).read().splitlines() if os.path.exists(path) else []
    return set(tuple(l.split("\t")[1:]) for l in lines if l.count("\t") == 3)


def check(prog, elm, home, tmp):
    name, files, main, deps = prog
    work = tempfile.mkdtemp(prefix="rc-", dir=tmp)
    for f, text in files.items():
        p = os.path.join(work, "src", f)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, "w").write(text)
    json.dump(elm_json(deps), open(os.path.join(work, "elm.json"), "w"))
    js, c = trace(elm, home, work, main, "js"), trace(elm, home, work, main, "c")
    cmap = {}
    for m, h, ch in c: cmap.setdefault((m, h), set()).add(ch)
    diffs, jsonly, dicts, same = [], 0, 0, 0
    for m, h, ch in sorted(js):
        if ch == "dict" or h == "(var)": dicts += 1; continue
        cs = cmap.get((m, h))
        if cs is None: jsonly += 1
        elif cs == {ch}: same += 1
        elif (m, h) not in KNOWN: diffs.append("%s at %s: js %s, c %s" % (m, h, ch, "/".join(sorted(cs))))
    shutil.rmtree(work, ignore_errors=True)
    return name, same, jsonly, dicts, diffs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--only")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    tmp = tempfile.mkdtemp(prefix="rcheck-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    home = os.path.join(tmp, "home")
    shutil.copytree(os.path.join(root(), "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"), copy_function=shutil.copy2)
    progs = programs(a.only)
    tot = {"same": 0, "jsonly": 0, "dict": 0, "diff": 0, "traced": 0}
    wh = workerhome.Homes(home)
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            for name, same, jsonly, dicts, diffs in ex.map(lambda p: wh.wrap(check)(p, elm, home, tmp), progs):
                tot["same"] += same; tot["jsonly"] += jsonly; tot["dict"] += dicts; tot["diff"] += len(diffs)
                if same or jsonly or dicts or diffs: tot["traced"] += 1
                print("%-6s %s  same %d, js-only %d, dict %d%s" % ("DIFF" if diffs else "ok", name, same, jsonly, dicts,
                                                                  "".join("\n         " + d for d in diffs)), flush=True)
    finally:
        wh.cleanup()
        shutil.rmtree(tmp, ignore_errors=True)
    print("resolve_check: %d programs (%d with JavaScript choices), %d choices equal to C, %d js-only, %d dict, %d differ"
          % (len(progs), tot["traced"], tot["same"], tot["jsonly"], tot["dict"], tot["diff"]))
    sys.exit(1 if tot["diff"] else 0)


if __name__ == "__main__":
    main()
