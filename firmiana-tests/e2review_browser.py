"""FIX-stuff: E2 review Q4 (X6Element, Browser.element) as an accepted program since DOM-b (it was a reject before).

The DOM-b rule: a browser program gives index.html by default and C only with an explicit C output; that C is DOM-b's host-free
path (the patch buffer of every frame, shown by FMN_DOM_TRACE=1 as firmiana-tests/dom/run.py does), so it is accepted, not refused.
Checks, in a copy of e2review/rejects: default make writes index.html and no C; --output=X6Element.c --rc compiles, gcc builds it,
and the program draws its first frame. Used by e2_review.py; returns [ok, failed] counts.
"""
import os, shutil, subprocess, tempfile

CASE = "X6Element"


def check(elm, elm_home, rejects_dir):
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    proj = os.path.join(tmp, "proj")
    shutil.copytree(rejects_dir, proj, ignore=shutil.ignore_patterns("elm-stuff"))
    env = dict(os.environ, ELM_HOME=elm_home)
    run = lambda cmd, **kw: subprocess.run(cmd, capture_output=True, cwd=proj, **kw)
    counts = [0, 0]

    def report(ok, what, detail):
        counts[0 if ok else 1] += 1
        print(("ok   " if ok else "FAIL ") + "%s: %s" % (CASE, what) + ("" if ok else "  " + detail.strip()[-300:]))

    src = "src/%s.fmn" % CASE
    p = run([os.path.abspath(elm), "make", src], env=env)
    log = (p.stdout + p.stderr).decode()
    report(p.returncode == 0 and os.path.exists(os.path.join(proj, "index.html"))
           and not any(f.endswith(".c") for f in os.listdir(proj)), "default make gives index.html (Q4: Browser.element)", log)
    c = os.path.join(tmp, CASE + ".c"); exe = os.path.join(tmp, CASE)
    p = run([os.path.abspath(elm), "make", src, "--output=" + c, "--rc"], env=env)
    built = p.returncode == 0 and os.path.exists(c)
    if built:
        g = run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", c, "-o", exe, "-lm"])
        built = g.returncode == 0; log = (p.stdout + p.stderr + g.stdout + g.stderr).decode()
    else:
        log = (p.stdout + p.stderr).decode()
    report(built, "explicit --output=NAME.c compiles and gcc builds it", log)
    if built:
        r = run([exe], env=dict(env, FMN_TIME="0", FMN_DOM_TRACE="1"), timeout=30)
        out = r.stdout.decode() + r.stderr.decode()     # the trace goes to stderr
        report(r.returncode == 0 and "dom frame 1: 1 patches" in out, "the C program draws its first frame (FMN_DOM_TRACE)",
               "exit %d: %s" % (r.returncode, out))
    else:
        report(False, "the C program draws its first frame (FMN_DOM_TRACE)", "not built")
    shutil.rmtree(tmp, ignore_errors=True)
    return counts
