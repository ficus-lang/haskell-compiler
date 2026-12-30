#!/usr/bin/env python3
"""run_all.py -- regression framework for the Ficcus target programs.

For every test in suite.json it
  1. gets the reference output: from the Elm program (compiled with `elm make`, run with node)
     or, without Elm, from golden/<test>.txt (written by --update-golden);
  2. builds the C program with each available C compiler (gcc, clang), runs it, checks that
     the output equals the reference, that the process exits 0 (the programs return non-zero
     when objects are still live, i.e. a leak) and records time, allocations and warnings;
  3. with --san also builds with AddressSanitizer + UndefinedBehaviorSanitizer (pool on and
     off) and requires a clean run;
  4. with --ficcus-cmd runs the Ficcus compiler on the test's .fic source (when there is
     one) and checks the generated C the same way, so the compiler is tracked against the
     same reference outputs;
  5. writes results/latest.json (+ a timestamped copy and results/report.md) and, with
     --compare FILE, reports regressions against a saved baseline (--save-baseline writes it).
Exit status is 1 when any test fails or regresses.

Examples
  ./run_all.py                          # all tests, gcc and clang, reference from golden/ (or Elm if found)
  ./run_all.py --elm elm --update-golden    # (re)generate golden/ from Elm, report differences from the old golden
  ./run_all.py --only bintree,nbody --repeat 5
  ./run_all.py --san                    # sanitizer builds too
  ./run_all.py --large                  # the 10^8 sieves as well (Elm needs minutes)
  ./run_all.py --save-baseline          # remember this run
  ./run_all.py --compare results/baseline.json
  ./run_all.py --ficcus-cmd "ficc {src} -o {out}"    # tracks the compiler once it exists
"""
import argparse, datetime, json, os, platform, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.abspath(__file__))
STATS = [  # (regex, groups)  ->  loops, ms
    re.compile(r"\((\d+) (?:loops|runs) in (\d+) milliseconds"),
    re.compile(r"for (\d+) loops in (\d+) milliseconds"),
]
TOTAL = re.compile(r"\(total (\d+) allocations, (\d+) objects still live, (\d+) milliseconds")
ALLOCS = re.compile(r"(\d+) allocations per run")
LIVE = re.compile(r"(\d+) objects (?:still )?live")
SAN_ERR = re.compile(r"ERROR: (?:Address|Leak)Sanitizer|runtime error:|LeakSanitizer")


def sh(cmd, cwd=None, timeout=None, env=None):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout, env=env)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    except FileNotFoundError as e:
        return 127, "", str(e)


def version(cmd):
    rc, out, err = sh(cmd)
    return (out or err).strip().split("\n")[0] if rc == 0 else None


def normalize_elm(text):
    lines = []
    for l in text.replace("\r", "").split("\n"):
        if l.endswith(": ()"):
            lines.append(l[:-4])
    return lines


def normalize_c(text, subs):
    lines = []
    for l in text.replace("\r", "").split("\n"):
        s = l.strip()
        if not s or s == "Running..." or s.startswith("("):
            continue
        for pat, rep in subs:
            l = re.sub(pat, rep, l)
        if l.endswith(": ()"):
            l = l[:-4]
        lines.append(l)
    return lines


def parse_stats(text):
    """one record per statistics line: loops, ms, allocations per run, live objects"""
    recs = []
    for l in text.replace("\r", "").split("\n"):
        r = None
        m = TOTAL.search(l)
        if m:
            r = {"loops": 1, "ms": int(m.group(3)), "allocs": int(m.group(1)), "live": int(m.group(2))}
        else:
            for rx in STATS:
                m = rx.search(l)
                if m:
                    r = {"loops": int(m.group(1)), "ms": int(m.group(2)), "allocs": None, "live": None}
                    a = ALLOCS.search(l)
                    if a: r["allocs"] = int(a.group(1))
                    lv = LIVE.search(l)
                    if lv: r["live"] = int(lv.group(1))
                    break
        if r:
            r["ms_per_run"] = r["ms"] / max(r["loops"], 1)
            recs.append(r)
    return recs


class Suite:
    def __init__(self, args):
        self.a = args
        self.cfg = json.load(open(os.path.join(ROOT, "suite.json")))
        self.build = os.path.join(ROOT, "build")
        os.makedirs(self.build, exist_ok=True)
        os.makedirs(os.path.join(ROOT, "golden"), exist_ok=True)
        os.makedirs(os.path.join(ROOT, "results"), exist_ok=True)
        self.elm_cache = {}
        self.ccs = [c for c in args.cc.split(",") if shutil.which(c)]
        self.have_elm = bool(args.elm and shutil.which(args.elm)) and not args.no_elm
        self.tools = {"gcc": version(["gcc", "--version"]), "clang": version(["clang", "--version"]),
                      "node": version(["node", "--version"]),
                      "elm": version([args.elm, "--version"]) if self.have_elm else None,
                      "platform": platform.platform()}

    def san_compiler(self):
        """first C compiler that can build and run an AddressSanitizer + UBSan program, else None"""
        if hasattr(self, "_san_cc"): return self._san_cc
        self._san_cc = None
        d = tempfile.mkdtemp(dir=self.build)
        src = os.path.join(d, "t.c")
        open(src, "w").write("#include <stdlib.h>\nint main(void){ void *p = malloc(8); free(p); return 0; }\n")
        for cc in self.ccs:
            exe = os.path.join(d, "t_" + cc)
            rc, _, _ = sh([cc, "-g", "-fsanitize=address,undefined", src, "-o", exe])
            if rc == 0 and sh([exe])[0] == 0:
                self._san_cc = cc; break
        shutil.rmtree(d, ignore_errors=True)
        return self._san_cc

    # ---- reference output ---------------------------------------------------------------
    def reference(self, t, large):
        key = t["name"] + (".large" if large else "")
        gpath = os.path.join(ROOT, "golden", key + ".txt")
        golden = open(gpath, encoding="utf-8").read().split("\n")[:-1] if os.path.exists(gpath) else None
        e = t["elm"]
        elm_lines, elm_info = None, {}
        if self.have_elm and (self.a.update_golden or golden is None or self.a.check_elm):
            ck = (e["dir"], e["main"], large)
            if ck not in self.elm_cache:
                self.elm_cache[ck] = self.run_elm(t, large)
            elm_lines, elm_info = self.elm_cache[ck]
        info = {"source": None}
        if elm_lines is not None and not elm_info.get("error"):
            info = {"source": "elm", **elm_info}
            if golden is not None and golden != elm_lines:
                info["golden_differs"] = True
            if self.a.update_golden:
                open(gpath, "w", encoding="utf-8").write("\n".join(elm_lines) + "\n")
            return elm_lines, info
        if elm_info.get("error"):
            info.update(elm_info)
        if golden is not None:
            info["source"] = "golden"
            return golden, info
        return None, info

    def run_elm(self, t, large):
        e = t["elm"]
        src = os.path.join(ROOT, "elm", e["dir"])
        info = {}
        # always build in a copy under build/: the project's elm.json is rewritten to the version of the
        # compiler in use (Elm 0.19.x requires an application's elm-version to equal the compiler's)
        work = os.path.join(self.build, ("elm_large_" if large and t.get("large", {}).get("elm_sub") else "elm_") + e["dir"])
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(src, work, ignore=shutil.ignore_patterns("elm-stuff", "optimized", e["js"]))
        ejson = os.path.join(work, "elm.json")
        if os.path.exists(ejson) and self.tools.get("elm"):
            ver = re.search(r"\d+\.\d+\.\d+", self.tools["elm"])
            if ver:
                txt = open(ejson, encoding="utf-8").read()
                txt = re.sub(r'("elm-version"\s*:\s*")[^"]*(")', lambda m: m.group(1) + ver.group(0) + m.group(2), txt)
                open(ejson, "w", encoding="utf-8").write(txt)
        if large and t.get("large", {}).get("elm_sub"):
            for dp, _, fs in os.walk(work):
                for f in fs:
                    if f.endswith(".elm"):
                        p = os.path.join(dp, f); s = open(p, encoding="utf-8").read()
                        for o, n in t["large"]["elm_sub"]: s = s.replace(o, n)
                        open(p, "w", encoding="utf-8").write(s)
        rc, out, err = sh([self.a.elm, "make", e["main"], "--output=" + e["js"]], cwd=work, timeout=300)
        if rc != 0:
            return None, {"error": "elm make failed: " + (err or out)[-300:]}
        import time
        t0 = time.time()
        timeout = t.get("large", {}).get("elm_timeout", 300) if large else 300
        rc, out, err = sh([self.a.node, "runner.js"], cwd=work, timeout=timeout)
        info["elm_ms"] = int((time.time() - t0) * 1000)
        if rc != 0:
            return None, {"error": "node failed: " + (err or out)[-300:]}
        return normalize_elm(out), info

    # ---- C builds -----------------------------------------------------------------------
    def build_c(self, t, cc, tag, extra, san=False, pool=True, src_c=None, large=False):
        c = t["c"]
        cdir = os.path.join(ROOT, "c")
        src = src_c or os.path.join(cdir, c["file"])
        flags = list(self.cfg["c_flags"])
        if san:
            flags = [f for f in flags if not f.startswith("-O")] + ["-O1", "-g", "-fno-omit-frame-pointer", "-fsanitize=address,undefined"]
            if not pool: flags.append("-DFIC_NO_POOL")
        flags += c.get("flags", []) + extra
        exe = os.path.join(self.build, "%s_%s_%s" % (t["name"], cc, tag))
        rc, out, err = sh([cc] + flags + ["-I", cdir, src, "-o", exe, "-lm"])
        warns = len(re.findall(r"warning:", err))
        return (exe if rc == 0 else None), warns, (err[-400:] if rc else "")

    def run_c(self, t, exe, ref, subs, repeat, args, compare=True, san=False):
        res = {"status": "PASS", "runs": [], "detail": ""}
        best = None
        for i in range(1 if san else repeat):
            env = dict(os.environ, ASAN_OPTIONS="detect_leaks=1", UBSAN_OPTIONS="print_stacktrace=1")
            rc, out, err = sh([exe] + args, timeout=900 if san else 600, env=env)
            if rc == 124: res.update(status="FAIL", detail="timeout"); return res
            if rc != 0:
                res.update(status="FAIL", detail="exit status %d (objects still live?) %s" % (rc, err[-200:])); return res
            if san and SAN_ERR.search(err):
                res.update(status="FAIL", detail="sanitizer: " + err[-300:]); return res
            lines = normalize_c(out, subs)
            if compare and ref is not None and lines != ref:
                d = next(((a, b) for a, b in zip(ref + [None] * 9, lines + [None] * 9) if a != b), None)
                res.update(status="FAIL", detail="output differs: expected %r, got %r" % (d[0], d[1]) if d else "length differs")
                return res
            stats = parse_stats(out)
            if best is None: best = stats
            else:
                for k, s in enumerate(stats):
                    if k < len(best) and s["ms_per_run"] < best[k]["ms_per_run"]: best[k] = s
        res["runs"] = best or []
        return res

    # ---- one test -----------------------------------------------------------------------
    def run_test(self, t, large):
        name = t["name"] + (" (large)" if large else "")
        out = {"name": name, "elm": {}, "c": {}, "san": {}, "fic": {}}
        ref, info = self.reference(t, large)
        out["elm"] = info
        if ref is None:
            out["error"] = "no reference output (no golden file and no Elm): " + info.get("error", "")
            return out
        subs = t["c"].get("sub", [])
        cargs = (t.get("large", {}).get("c_args", []) if large else [])
        for cc in self.ccs:
            exe, warns, err = self.build_c(t, cc, "opt", [])
            if exe is None:
                out["c"][cc] = {"status": "FAIL", "detail": "build failed: " + err, "warnings": warns}; continue
            r = self.run_c(t, exe, ref, subs, 1 if large else self.a.repeat, cargs)
            r["warnings"] = warns
            out["c"][cc] = r
        if self.a.san and self.san_compiler() is None:
            out["san"] = {"pool": {"status": "N/A", "detail": "no C compiler here can build with -fsanitize=address,undefined"}}
        elif self.a.san:
            san_cfg = t.get("san", {})
            cc = self.san_compiler()
            for pool in (True, False):
                exe, warns, err = self.build_c(t, cc, "san_pool" if pool else "san_malloc", san_cfg.get("flags", []), san=True, pool=pool)
                key = "pool" if pool else "malloc"
                if exe is None: out["san"][key] = {"status": "FAIL", "detail": "build failed: " + err}; continue
                out["san"][key] = self.run_c(t, exe, ref, subs, 1, cargs, compare=san_cfg.get("compare", True), san=True)
        if self.a.ficcus_cmd and (t.get("fmn") or t.get("fic")):
            fsrc = os.path.join(ROOT, t.get("fmn") or t["fic"])
            if os.path.exists(fsrc):
                cfile = os.path.join(self.build, t["name"] + "_fic.c")
                cmd = self.a.ficcus_cmd.format(src=fsrc, out=cfile, name=t["name"]).split()
                rc, so, se = sh(cmd, timeout=300)
                if rc != 0 or not os.path.exists(cfile):
                    out["fic"] = {"status": "FAIL", "detail": "ficcus compiler failed: " + (se or so)[-300:]}
                else:
                    cc = self.ccs[0]
                    exe, warns, err = self.build_c(t, cc, "fic", [], src_c=cfile)
                    out["fic"] = ({"status": "FAIL", "detail": "build failed: " + err} if exe is None
                                  else self.run_c(t, exe, ref, subs, self.a.repeat, cargs))
        return out


def status_of(r):
    sts = []
    for k in ("c", "san", "fic"):
        for v in (r.get(k) or {}).values() if k != "fic" else ([r["fic"]] if r.get("fic") else []):
            if isinstance(v, dict) and v.get("status"): sts.append(v["status"])
    if r.get("error"): return "ERROR"
    return "FAIL" if "FAIL" in sts else "PASS"


def compare_baseline(res, base, tol):
    msgs, bad = [], False
    for name, r in res["tests"].items():
        b = base.get("tests", {}).get(name)
        if not b: msgs.append("NEW        %s" % name); continue
        if status_of(b) == "PASS" and status_of(r) != "PASS":
            msgs.append("REGRESSION %s: was PASS, now %s" % (name, status_of(r))); bad = True
        for cc, cr in r["c"].items():
            bc = b["c"].get(cc)
            if not bc or not cr.get("runs") or not bc.get("runs"): continue
            for k, (x, y) in enumerate(zip(cr["runs"], bc["runs"])):
                if x["allocs"] is not None and y["allocs"] is not None and x["allocs"] != y["allocs"]:
                    word = "REGRESSION" if x["allocs"] > y["allocs"] else "IMPROVED  "
                    msgs.append("%s %s/%s allocations per run %d -> %d" % (word, name, cc, y["allocs"], x["allocs"]))
                    bad = bad or x["allocs"] > y["allocs"]
                nw, ol = x["ms_per_run"], y["ms_per_run"]
                if ol > 0 and nw > ol * (1 + tol) and x["ms"] - y["ms"] > 20:   # total time differs by more than timer noise
                    msgs.append("SLOWER     %s/%s %.3f -> %.3f ms per run (%+.0f%%)" % (name, cc, ol, nw, 100 * (nw / ol - 1))); bad = True
                elif ol > 0 and nw < ol * (1 - tol) and y["ms"] - x["ms"] > 20:
                    msgs.append("FASTER     %s/%s %.3f -> %.3f ms per run (%+.0f%%)" % (name, cc, ol, nw, 100 * (nw / ol - 1)))
    return msgs, bad


def table(res):
    ccs = sorted({cc for r in res["tests"].values() for cc in r["c"]})
    anyfic = any(r.get("fic") for r in res["tests"].values())
    head = ["test", "ref", "elm s"] + ["%s ms/run" % c for c in ccs] + ["allocs/run", "warn", "san"] + (["ficcus"] if anyfic else []) + ["status"]
    rows = [head]
    for name, r in res["tests"].items():
        em = r["elm"].get("elm_ms")
        row = [name, (r["elm"].get("source") or "-") + ("*" if r["elm"].get("golden_differs") else ""), "%.1f" % (em / 1000.0) if em else "-"]
        allocs = None; warn = 0
        for cc in ccs:
            c = r["c"].get(cc)
            if not c: row.append("-"); continue
            if c["status"] != "PASS": row.append("FAIL"); continue
            ms = ", ".join("%.3g" % x["ms_per_run"] for x in c["runs"]) if c["runs"] else "-"
            row.append(ms)
            if c["runs"] and allocs is None: allocs = ", ".join(str(x["allocs"]) if x["allocs"] is not None else "-" for x in c["runs"])
            warn += c.get("warnings", 0)
        row += [allocs or "-", str(warn)]
        s = r.get("san")
        row.append("-" if not s else ("n/a" if all(v["status"] == "N/A" for v in s.values()) else ("ok" if all(v["status"] == "PASS" for v in s.values()) else "FAIL")))
        if anyfic: row.append("-" if not r.get("fic") else ("ok" if r["fic"].get("status") == "PASS" else "FAIL"))
        row.append(status_of(r))
        rows.append(row)
    w = [max(len(x[i]) for x in rows) for i in range(len(head))]
    return "\n".join("  ".join(c.ljust(w[i]) for i, c in enumerate(x)) for x in rows), rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--only", help="comma separated test names")
    ap.add_argument("--cc", default="gcc,clang", help="C compilers to use (those found)")
    ap.add_argument("--elm", default=os.environ.get("ELM", "elm"), help="elm binary (env ELM)")
    ap.add_argument("--node", default="node")
    ap.add_argument("--no-elm", action="store_true", help="never run Elm, use golden/ only")
    ap.add_argument("--check-elm", action="store_true", help="also run Elm and flag differences from golden/ (e.g. after changing compiler version)")
    ap.add_argument("--update-golden", action="store_true", help="write golden/ from the Elm output")
    ap.add_argument("--repeat", type=int, default=3, help="timing runs per program (best kept)")
    ap.add_argument("--san", action="store_true", help="AddressSanitizer + UBSan builds (pool and malloc)")
    ap.add_argument("--large", action="store_true", help="also the large configurations")
    ap.add_argument("--ficcus-cmd", help="command template to compile a .fic source: {src} {out} {name}")
    ap.add_argument("--save-baseline", action="store_true")
    ap.add_argument("--compare", metavar="FILE")
    ap.add_argument("--tolerance", type=float, default=0.25, help="relative slowdown that counts as a regression")
    ap.add_argument("--list", action="store_true")
    args = ap.parse_args()
    S = Suite(args)
    tests = S.cfg["tests"]
    if args.only:
        want = set(args.only.split(","))
        tests = [t for t in tests if t["name"] in want]
    if args.list:
        for t in S.cfg["tests"]: print(t["name"], "(large)" if t.get("large") else "")
        return 0
    res = {"when": datetime.datetime.now().isoformat(timespec="seconds"), "tools": S.tools, "tests": {}}
    print("tools:", json.dumps({k: v for k, v in S.tools.items() if v}), file=sys.stderr)
    for t in tests:
        for large in ([False] + ([True] if args.large and t.get("large") else [])):
            nm = t["name"] + (" (large)" if large else "")
            print("running %s ..." % nm, file=sys.stderr, flush=True)
            res["tests"][nm] = S.run_test(t, large)
    txt, rows = table(res)
    print(txt)
    notes = []
    for nm, r in res["tests"].items():
        if r.get("error"): notes.append("%s: %s" % (nm, r["error"]))
        if r["elm"].get("golden_differs"): notes.append("%s: Elm output differs from golden/ (compiler behaviour changed?)" % nm)
        for cc, c in r["c"].items():
            if c["status"] != "PASS": notes.append("%s/%s: %s" % (nm, cc, c["detail"]))
        for k, c in (r.get("san") or {}).items():
            if c["status"] not in ("PASS", "N/A"): notes.append("%s/san-%s: %s" % (nm, k, c["detail"]))
        if r.get("fic") and r["fic"].get("status") not in (None, "PASS"): notes.append("%s/ficcus: %s" % (nm, r["fic"].get("detail")))
    if notes: print("\n" + "\n".join(notes))
    bad = any(status_of(r) != "PASS" for r in res["tests"].values())
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    rd = os.path.join(ROOT, "results")
    for p in (os.path.join(rd, "latest.json"), os.path.join(rd, "run-%s.json" % stamp)):
        json.dump(res, open(p, "w"), indent=1)
    with open(os.path.join(rd, "report.md"), "w") as f:
        f.write("# Ficcus target programs, %s\n\n```\n%s\n```\n" % (res["when"], txt))
        if notes: f.write("\n" + "\n".join("- " + n for n in notes) + "\n")
    if args.save_baseline:
        shutil.copy(os.path.join(rd, "latest.json"), os.path.join(rd, "baseline.json"))
        print("\nbaseline saved to results/baseline.json")
    if args.compare:
        base = json.load(open(args.compare))
        msgs, b2 = compare_baseline(res, base, args.tolerance)
        print("\ncompared with %s (%s):" % (args.compare, base.get("when")))
        print("\n".join(msgs) if msgs else "no differences")
        bad = bad or b2
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
