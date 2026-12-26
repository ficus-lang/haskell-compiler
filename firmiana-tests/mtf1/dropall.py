"""DROPALL-MT: -DFMN_DROP_ALL in MT programs (runtime/fmn_mt_dropall.h: the lock of the registry of live objects). mtf1/run.py runs `cases`
after its own: firmiana-tests/strideguard/mt.fmn (where the abort was found) and F8Reuse, at -O2 and under ThreadSanitizer, with 1, 2, 4 and 8 workers: stdout
equal to the FMN_WORKERS=0 run, `0 bad, 0 live`, no report. Then the counter-proof: without the lock mt.fmn must fail.

The compiler embeds the runtime when it is built. In the C of a binary older than the header, the header is put where fmn_rt.h includes
it (the lines say so); in the C of a newer one it is there already, and the C is tested as it is."""
import os, re, shutil, subprocess
HERE = os.path.dirname(os.path.abspath(__file__))
HEADER = os.path.join(HERE, "..", "..", "runtime", "fmn_mt_dropall.h")
ANCHOR = 'free of an object that is not live (double free) %p\\n", o); abort();\n}\n'       # the end of fmn_reg_del in fmn_rt.h
TAKES = re.compile(r"^#define fmn_reg_(?:add|del)\(o\) fmn_mt_reg_(?:add|del)\(o\)\n", re.M)
FLAVOURS = (("O2", ["-O2"], (1, 2, 4, 8), 5), ("tsan", ["-O1", "-g", "-fsanitize=thread"], (4,), 2))
CLEAN = re.compile(r"^FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free$", re.M)


def with_lock(text):
    """the C with the lock, and whether it had to be put in; None when the place is not found"""
    if "static char fmn_mt_reg_lock;" in text: return text, False
    if text.count(ANCHOR) != 1: return None, False
    return text.replace(ANCHOR, ANCHOR + open(HEADER, encoding="utf-8").read()), True


def cases(R, elm, home, proj, tmp, cap):
    def build(d, tag, text, flags):
        src, exe = os.path.join(d, tag + ".c"), os.path.join(d, tag)
        open(src, "w", encoding="utf-8").write(text)
        b = subprocess.run(cap + ["gcc", "-std=c99", "-ffp-contract=off", "-w", "-DFMN_DROP_ALL", *flags, src, "-o", exe, "-lm", "-pthread"], capture_output=True)
        return exe, (b.stderr.decode()[-600:] if b.returncode else None)

    def run(exe, w): return R.execute(exe, {"FMN_WORKERS": str(w)}, 120)

    def wrong(q, ref):
        code, out, err, _ = q
        why = [] if code == 0 else ["exit %s" % code]
        if out != ref: why.append("stdout differs from the FMN_WORKERS=0 run")
        if "WARNING: ThreadSanitizer" in err: why.append("ThreadSanitizer")
        if not CLEAN.search(err): why.append("no `0 bad, 0 live`")
        return "; ".join(why) + "\n" + err[-900:] if why else ""

    for name, module, path in (("mt", "Main", os.path.join(HERE, "..", "strideguard", "mt.fmn")), ("F8Reuse", "F8Reuse", os.path.join(HERE, "src", "F8Reuse.fmn"))):
        d = os.path.join(tmp, "dropall-" + name); os.makedirs(d, exist_ok=True)
        shutil.copy(path, os.path.join(proj, "src", module + ".fmn"))
        env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_MT", None); env.pop("FIRMIANA_HOME", None)
        c = os.path.join(d, "rc.c")
        p = subprocess.run(cap + [elm, "make", "src/%s.fmn" % module, "--output=" + c, "--rc"], cwd=proj, env=env, capture_output=True)
        what = "FMN_DROP_ALL %s" % name
        if p.returncode or not os.path.exists(c): yield False, what + " compile", (p.stdout + p.stderr).decode()[-600:]; continue
        text, put = with_lock(open(c, encoding="utf-8").read())
        if text is None: yield False, what, "the end of fmn_reg_del was not found once in the C"; continue
        if put: what += " (lock from runtime/: the compiler is older)"
        for tag, flags, workers, runs in FLAVOURS:
            exe, e = build(d, tag, text, flags)
            if e: yield False, "%s build %s" % (what, tag), e; continue
            q = run(exe, 0); ref = q[1]; w0 = wrong(q, ref) or ("" if ref else "no output")
            if w0: yield False, "%s %s FMN_WORKERS=0" % (what, tag), w0; continue
            for w in workers:
                bad = [y for y in (wrong(run(exe, w), ref) for _ in range(runs)) if y]
                yield not bad, "%s %s N=%d: %d runs" % (what, tag, w, runs) + (", %d wrong" % len(bad) if bad else ""), bad[0] if bad else ""
        if name == "mt":
            open_text, n = TAKES.subn("", text)
            if n != 2: yield False, what + " without the lock", "its two macros were found %d times" % n; continue
            exe, e = build(d, "nolock", open_text, ["-O2"])
            if e: yield False, what + " build nolock", e; continue
            k = sum(1 for _ in range(5) if run(exe, 4)[0] != 0)
            yield k > 0, "mt without the lock must fail: N=4, %d of 5 runs stopped" % k, ""
