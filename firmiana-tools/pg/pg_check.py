#!/usr/bin/env python3
"""pg_check.py --wasm FIRMIANA.WASM --e1 FIRMIANA-E1 --elm BIN --work DIR [--stack BYTES] [--only a,b] [-j 2]
PG-1: the WASM build of the self-hosted compiler (firmiana-tools/pg/build.sh) under node, on the in-memory file system of
web/pg_wasi.mjs (web/pg_run.mjs), against the native self-hosted compiler (stage 1's firmiana-e1) and the Haskell compiler BIN.

Cases: `counter` (firmiana-tools/pg/app, a Browser.sandbox), the 13 Elm programs of the 16 runall tests (firmiana-tests/runall/elm; their
elm.json says 0.19.1, which every Firmiana compiler refuses: the copy says 0.19.3), two large programs of corpus/apps (`spa`:
elm-spa-example, Browser.application, 5,894 lines; corpus/apps has no second Browser program of 2,000 lines or more; with
--elmc also `elmc`: elm-compiler-in-elm, Platform.worker, 48,249 lines, which needs about 56 MB of linker stack and a V8 stack
larger than node's default: --node-stack KB, run it under `ulimit -s unlimited`) and `typeerror` (firmiana-tools/pg/apperr). Each case gets a home of exactly its
packages (sources from elm-home-difftest, no artifacts, a registry.dat of those packages) and a copy of the project without
elm-stuff. Every compiler runs twice: `cold` (the packages are built) and `prebuilt` (a fresh copy of the project, the home that
cold left). The native compilers run offline (unshare -rn), as the playground does.

A case passes when every one of the six runs exited 0 and wrote main.js, and the six main.js are equal byte for byte (typeerror:
every run exits 1, the six error reports are equal from their first `-- ` header on). Every program runs as systemd-run --user --scope (MemoryMax=10G, no swap) + timeout.
Prints one line per case (main.js size, WASM stack used of --stack, linear memory, times) and the last line
`pgwasm: N cases, N same, F failed`; writes WORK/pgcheck.json. Exit 1 when a case failed."""
import argparse, concurrent.futures, json, os, re, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
W = os.path.dirname(ROOT) if os.path.isdir(os.path.join(os.path.dirname(ROOT), "corpus")) else os.environ.get("FIRMIANA_W", "")
sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "attach"))
import mkhome

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]
RUNALL = os.path.join(ROOT, "firmiana-tests", "runall")
NODE = []                                                   # --node-stack KB: node's --stack-size (V8's stack, wasm frames too)


def cases(elmc=False):
    """[(name, project dir, main module path)]"""
    out = [("counter", os.path.join(HERE, "app"), "src/Main.elm")]
    seen = set()
    for t in json.load(open(os.path.join(RUNALL, "suite.json")))["tests"]:
        d = t["elm"]["dir"]
        if d in seen: continue
        seen.add(d); out.append((d, os.path.join(RUNALL, "elm", d), t["elm"]["main"]))
    out.append(("spa", os.path.join(W, "corpus", "apps", "elm-spa-example-master"), "src/Main.elm"))
    if elmc: out.append(("elmc", os.path.join(W, "corpus", "apps", "elm-compiler-in-elm-main"), "src/Test/Main.elm"))
    out.append(("typeerror", os.path.join(HERE, "apperr"), "src/Main.elm"))
    return out


def project(src, dest):
    shutil.rmtree(dest, ignore_errors=True)
    top = {"elm-stuff", "node_modules", ".git", "tests", "review", "examples", "assets"}     # only the project's own folders
    shutil.copytree(src, dest, ignore=lambda d, names: [n for n in names if n == "elm-stuff" or (d == src and n in top)])
    p = os.path.join(dest, "elm.json")
    outline = json.load(open(p))
    outline["elm-version"] = "0.19.3"
    json.dump(outline, open(p, "w"), indent=4)
    return outline


def home(outline, dest):
    """an ELM_HOME of the project's packages, sources only (a cold cache)"""
    deps = {}
    for part in ("dependencies", "test-dependencies"):                      # the test dependencies are verified too
        for kind in ("direct", "indirect"): deps.update(outline.get(part, {}).get(kind, {}))
    pk = os.path.join(dest, "0.19.3", "packages")
    shutil.rmtree(dest, ignore_errors=True); os.makedirs(pk)
    for name, v in deps.items():
        shutil.copytree(os.path.join(mkhome.SRC, name, v), os.path.join(pk, name, v),
                        ignore=shutil.ignore_patterns("artifacts.dat", "artifacts-firmiana.dat", "docs.json"))
    count, entries = mkhome.read_registry(os.path.join(mkhome.SRC, "registry.dat"))
    want = {tuple(n.encode() for n in name.split("/")) for name in deps}
    entries = [e for e in entries if (e[0], e[1]) in want]
    mkhome.write_registry(os.path.join(pk, "registry.dat"), len(entries), entries)
    return dest


def native(exe, src, main, work, limit):
    """cold and prebuilt runs of a native compiler: {mode: {exit, s, peak_mb, said, js}}"""
    proj, hm = os.path.join(work, "proj"), os.path.join(work, "home")
    home(project(src, proj), hm)
    env = dict(os.environ, ELM_HOME=hm); env.pop("FIRMIANA_HOME", None)
    out = {}
    for mode in ("cold", "prebuilt"):
        if mode == "prebuilt": project(src, proj)
        t = os.path.join(work, mode + ".time")
        p = subprocess.run(CAP + ["/usr/bin/time", "-f", "%e %M", "-o", t, "timeout", str(limit), "unshare", "-rn", exe, "make", main,
                                  "--output=main.js"], cwd=proj, env=env, capture_output=True, text=True, errors="replace")
        e, m = (open(t).read().strip().split("\n")[-1].split() + ["0", "0"])[:2] if os.path.exists(t) else ("0", "0")
        js = os.path.join(proj, "main.js")
        out[mode] = {"exit": p.returncode, "s": float(e), "peak_mb": int(m) // 1024, "said": p.stdout + p.stderr,
                     "js": open(js, "rb").read() if os.path.exists(js) else None}
    return out


def wasm(path, stack, src, main, work, limit):
    proj, hm, o = os.path.join(work, "proj"), os.path.join(work, "home"), os.path.join(work, "out")
    home(project(src, proj), hm)
    shutil.rmtree(o, ignore_errors=True)
    t = os.path.join(work, "node.time")
    p = subprocess.run(CAP + ["/usr/bin/time", "-f", "%e %M", "-o", t, "timeout", str(limit), "node"] + NODE + [os.path.join(HERE, "web", "pg_run.mjs"),
                              "--wasm", path, "--home", hm, "--proj", proj, "--main", main, "--out", o, "--stack", str(stack)],
                       capture_output=True, text=True, errors="replace")
    rss = int(open(t).read().strip().split("\n")[-1].split()[1]) // 1024 if os.path.exists(t) else 0
    try: rep = json.loads(p.stdout.strip().split("\n")[-1])
    except (ValueError, IndexError): return {m: {"exit": "node exit %d: %s" % (p.returncode, (p.stdout + p.stderr)[-400:]), "said": "", "js": None} for m in ("cold", "prebuilt")}
    rep.pop("rss_mb", None)
    for m in ("cold", "prebuilt"):
        js = os.path.join(o, m + ".js")
        rep[m]["js"] = open(js, "rb").read() if os.path.exists(js) else None
        rep[m]["node_rss_mb"] = rss
    return rep


def report_of(said):
    i = said.find("-- ")
    return said[i:] if i >= 0 else said


def judge(name, runs):
    """(ok, reason)"""
    expect = 1 if name == "typeerror" else 0
    bad = ["%s %s exit %s" % (c, m, r["exit"]) for c, rs in runs.items() for m, r in rs.items() if r["exit"] != expect]
    if bad: return False, "; ".join(bad)
    if expect:
        # the report from its first header on: the progress lines before it depend on timing (how many counts are shown)
        texts = {(c, m): report_of(r["said"]) for c, rs in runs.items() for m, r in rs.items()}
        if len(set(texts.values())) != 1: return False, "error texts differ: " + ", ".join("%s/%s %d" % (c, m, len(t)) for (c, m), t in texts.items())
        return True, "error text %d bytes" % len(next(iter(texts.values())))
    js = {(c, m): r["js"] for c, rs in runs.items() for m, r in rs.items()}
    if any(v is None for v in js.values()): return False, "no main.js: " + ", ".join("%s/%s" % k for k, v in js.items() if v is None)
    if len(set(js.values())) != 1:
        ref = js[("elm", "cold")]
        return False, "main.js differs from BIN's: " + ", ".join("%s/%s" % k for k, v in js.items() if v != ref)
    return True, "main.js %d bytes" % len(next(iter(js.values())))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wasm", required=True); ap.add_argument("--e1", required=True); ap.add_argument("--elm", required=True)
    ap.add_argument("--work", required=True); ap.add_argument("--stack", type=int, default=0)
    ap.add_argument("--only"); ap.add_argument("--elmc", action="store_true"); ap.add_argument("--node-stack", type=int)
    ap.add_argument("-j", type=int, default=2); ap.add_argument("--limit", type=int, default=1200)
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    if a.node_stack: NODE[:] = ["--stack-size=%d" % a.node_stack]
    todo = [c for c in cases(a.elmc) if not a.only or c[0] in a.only.split(",")]
    report, failed = {}, 0

    def one(case):
        name, src, main = case
        d = os.path.join(work, name)
        runs = {"wasm": wasm(os.path.abspath(a.wasm), a.stack, src, main, os.path.join(d, "wasm"), a.limit),
                "e1": native(os.path.abspath(a.e1), src, main, os.path.join(d, "e1"), a.limit),
                "elm": native(os.path.abspath(a.elm), src, main, os.path.join(d, "elm"), a.limit)}
        return name, runs

    with concurrent.futures.ThreadPoolExecutor(max(1, min(a.j, 2))) as pool:
        for name, runs in pool.map(one, todo):
            ok, why = judge(name, runs)
            failed += not ok
            wc, wp = runs["wasm"]["cold"], runs["wasm"]["prebuilt"]
            st = lambda r: "%d KB" % (r["stack_used"] // 1024) if r.get("stack_used") is not None else "?"
            line = "%s %s: %s; wasm stack cold %s prebuilt %s, linear %s/%s MB, ms %s/%s; e1 s %s/%s %s MB; elm s %s/%s %s MB" % (
                "ok" if ok else "FAIL", name, why, st(wc), st(wp), wc.get("linear_mb"), wp.get("linear_mb"), wc.get("ms"), wp.get("ms"),
                runs["e1"]["cold"]["s"], runs["e1"]["prebuilt"]["s"], max(r["peak_mb"] for r in runs["e1"].values()),
                runs["elm"]["cold"]["s"], runs["elm"]["prebuilt"]["s"], max(r["peak_mb"] for r in runs["elm"].values()))
            print(line, flush=True)
            for rs in runs.values():
                for r in rs.values(): r.pop("js", None); r["said"] = r.get("said", "")[-2000:]
            report[name] = {"ok": ok, "why": why, "runs": runs}
    json.dump(report, open(os.path.join(work, "pgcheck.json"), "w"), indent=1)
    print("pgwasm: %d cases, %d same, %d failed" % (len(todo), len(todo) - failed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
