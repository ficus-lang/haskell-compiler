"""T1c-4: what one compile shows: the note of a target with one thread (terminal/src/Threads.hs), tcc's run, and the site counters."""
import os, re, subprocess

NOTE = "Note: this program uses Concurrent.spawn. There are no worker threads in %s, so all its processes run on one thread."


def sh(cap, cmd, cwd, **env):
    p = subprocess.run(cap + cmd, cwd=cwd, env=dict(os.environ, **env), stdin=subprocess.DEVNULL, capture_output=True, timeout=600)
    return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")


def check(a, elm, proj, tmp, cap):
    """yields (ok, what, detail)"""
    if a.only and "targets" not in a.only.split(","): return
    here = os.path.dirname(os.path.abspath(__file__)); home = dict(ELM_HOME=a.elm_home)
    for n in ("T4Spawn", "T4Plain"):
        open(os.path.join(proj, "src", n + ".fic"), "w").write(open(os.path.join(here, "src", n + ".fic")).read())
    out = os.path.join(tmp, "targets"); os.makedirs(out, exist_ok=True)

    def make(n, name, *flags):
        rc, o, e = sh(cap, [elm, "make", "src/%s.fic" % n, "--output=" + os.path.join(out, name), *flags], proj, **home)
        return rc, o + e, (o + e).count("Note: this program uses Concurrent.spawn")

    want = None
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
                if want is None or name == "x": want = o
                yield rc == 0 and o == want and o != "", "run %s %s" % (n, name), "exit %d\n%s\n%s" % (rc, o[-400:], e[-400:])
        rc, text, k = make(n, n + "r.js", "--report=json")
        yield rc == 0 and k == 0, "no note with --report=json: " + n, text[-600:]
    # the site counters: the same allocations on one thread and on 4 (each site's count of a program whose processes only compute)
    rc, o, e = sh(cap, [elm, "make", "src/T4Spawn.fic", "--output=" + os.path.join(out, "s.c"), "--rc"], proj, FICUS_ALLOC_SITES="1", **home)
    if rc != 0: yield False, "sites compile", o + e; return
    exe = os.path.join(out, "s")
    rc, o, e = sh(cap, ["gcc", "-std=c99", "-O1", "-g", "-w", "-fsanitize=thread", "-DFIC_SITES", "-DFIC_STATS", "-DFIC_NO_POOL", "-Wl,--wrap=free", "s.c", "-o", "s", "-lm", "-pthread"], out)
    if rc != 0: yield False, "sites build", e[-900:]; return
    reps = []
    for w in ("0", "4"):
        rc, o, e = sh(cap, [exe], out, FIC_WORKERS=w)
        sites = [l for l in e.splitlines() if l.startswith("FIC_SITE ")]
        yield rc == 0 and "ThreadSanitizer" not in e and sites != [] and o == want, "sites FIC_WORKERS=" + w, "exit %d\n%s" % (rc, e[:2500])
        reps.append(["\t".join(l.split("\t")[:2]) for l in sites])          # the site and its allocations
    yield reps[0] == reps[1], "sites: the same allocations on one thread and on 4", "%s\n%s" % (reps[0][:40], reps[1][:40])
