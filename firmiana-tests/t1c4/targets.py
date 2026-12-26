"""T1c-4: what one compile shows: the note of a target with one thread (terminal/src/Threads.hs), tcc's run, and the site counters; and the
acceptance programs (bench/gourdon/src/CountSplit.fmn): a page sieve and a Gourdon prime count split over processes."""
import os, shutil, subprocess, time

NOTE = "Note: this program uses Concurrent.spawn. There are no worker threads in %s, so all its processes run on one thread."


def sh(cap, cmd, cwd, **env):
    p = subprocess.run(cap + cmd, cwd=cwd, env=dict(os.environ, **env), stdin=subprocess.DEVNULL, capture_output=True, timeout=600)
    return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")


def check(a, elm, proj, tmp, cap):
    """yields (ok, what, detail)"""
    if a.only and "targets" not in a.only.split(","): return
    yield from accept(elm, dict(ELM_HOME=a.elm_home), tmp, cap, not a.no_tsan)
    here = os.path.dirname(os.path.abspath(__file__)); home = dict(ELM_HOME=a.elm_home)
    for n in ("T4Spawn", "T4Plain"):
        open(os.path.join(proj, "src", n + ".fmn"), "w").write(open(os.path.join(here, "src", n + ".fmn")).read())
    out = os.path.join(tmp, "targets"); os.makedirs(out, exist_ok=True)

    def make(n, name, *flags):
        rc, o, e = sh(cap, [elm, "make", "src/%s.fmn" % n, "--output=" + os.path.join(out, name), *flags], proj, **home)
        return rc, o + e, (o + e).count("Note: this program uses Concurrent.spawn")

    want = {}
    for n in ("T4Spawn", "T4Plain"):
        spawn = n == "T4Spawn"
        for name, flags, where in [("x.c", [], None), ("x", [], None), ("xt", ["--cc=tcc"], "a program compiled by tcc"), ("x.js", [], "JavaScript"),
                                   ("x.wasm", ["--target=wasm"], "WebAssembly"), ("x.mjs", ["--target=wasm"], "WebAssembly")]:
            rc, text, k = make(n, n + name, *flags)
            exp = 1 if spawn and where else 0
            good = rc == 0 and k == exp and (exp == 0 or (NOTE % where) in text)
            yield good, "note %s %s" % (n, name + (" --cc=tcc" if flags[:1] == ["--cc=tcc"] else "")), "exit %d, %d notes (want %d)\n%s" % (rc, k, exp, text[-900:])
            exe = os.path.join(out, n + name)
            if name in ("x", "xt") and rc == 0:
                rc, o, e = sh(cap, [exe], out)
                if name == "x": want[n] = o
                yield rc == 0 and o == want.get(n) and o != "", "run %s %s" % (n, name), "exit %d\n%s\n%s" % (rc, o[-400:], e[-400:])
        rc, text, k = make(n, n + "r.js", "--report=json")
        yield rc == 0 and k == 0, "no note with --report=json: " + n, text[-600:]
    # the site counters: the same allocations on one thread and on 4 (each site's count of a program whose processes only compute)
    rc, o, e = sh(cap, [elm, "make", "src/T4Spawn.fmn", "--output=" + os.path.join(out, "s.c"), "--rc"], proj, FIRMIANA_ALLOC_SITES="1", **home)
    if rc != 0: yield False, "sites compile", o + e; return
    exe = os.path.join(out, "s")
    rc, o, e = sh(cap, ["gcc", "-std=c99", "-O1", "-g", "-w", "-fsanitize=thread", "-DFMN_SITES", "-DFMN_STATS", "-DFMN_NO_POOL", "-Wl,--wrap=free", "s.c", "-o", "s", "-lm", "-pthread"], out)
    if rc != 0: yield False, "sites build", e[-900:]; return
    reps = []
    for w in ("0", "4"):
        rc, o, e = sh(cap, [exe], out, FMN_WORKERS=w)
        sites = [l for l in e.splitlines() if l.startswith("FMN_SITE ")]
        yield rc == 0 and "ThreadSanitizer" not in e and sites != [] and o == want.get("T4Spawn"), "sites FMN_WORKERS=" + w, "exit %d\n%s" % (rc, e[:2500])
        reps.append(["\t".join(l.split("\t")[:2]) for l in sites])          # the site and its allocations
    yield reps[0] == reps[1], "sites: the same allocations on one thread and on 4", "%s\n%s" % (reps[0][:40], reps[1][:40])


ACCEPT = [(["1000000000000000"], "29844570422669"), (["-s", "20000000000"], "882206716"), (["1000"], "168"), (["-s", "1000"], "168")]
TSAN = [(["1000000000000"], "37607912018"), (["-s", "300000000"], "16252325")]


def accept(elm, home, tmp, cap, tsan):
    """the same answer for every number of workers (the known values of pi(x)); the speed-up is reported, not judged"""
    d = os.path.join(tmp, "accept"); shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "bench", "gourdon"), d, ignore=shutil.ignore_patterns("elm-stuff", "web"))
    rc, o, e = sh(cap, [elm, "make", "src/CountSplit.fmn", "--output=cs.c", "--rc"], d, **home)
    if rc != 0: yield False, "accept compile", o[-900:] + e[-900:]; return
    gcc = ["gcc", "-std=c99", "-ffp-contract=off", "-w", "-DFMN_STATS", "cs.c", "-lm", "-pthread"]
    for flags, exe, runs in [(["-O2"], "cs", ACCEPT)] + ([(["-O1", "-g", "-fsanitize=thread"], "cst", TSAN)] if tsan else []):
        rc, o, e = sh(cap, gcc + flags + ["-o", exe], d)
        if rc != 0: yield False, "accept build " + exe, e[-900:]; continue
        for args, want in runs:
            secs, bad = [], []
            for w in ((0, 1, 4, 8) if exe == "cs" else (8,)):
                t = time.time(); rc, o, e = sh(cap, [os.path.join(d, exe)] + args, d, FMN_WORKERS=str(w)); secs.append(time.time() - t)
                if rc != 0 or o.strip() != want or " live 0 " not in e or "ThreadSanitizer" in e: bad.append("FMN_WORKERS=%d: exit %d %s\n%s" % (w, rc, o.strip(), e[-900:]))
            note = "" if len(secs) == 1 or secs[0] < 1 else "; seconds %s, speed-up at 8: %.2f (not gated)" % (" ".join("%.2f" % x for x in secs), secs[0] / secs[-1])
            yield not bad, "accept %s%s = %s%s" % (exe, " ".join([""] + args), want, note), "\n".join(bad)
