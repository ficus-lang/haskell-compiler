"""T1c-4 review: the checks that are not a program in the loop (run.py's AFTER; docs/notes/T1C-4-REVIEW.md).
  stack  [S2] src/X4Stack.fmn at O2 under an address space limit of 3 GB (`prlimit --as`: what a 32 bit Linux process has): with
         FMN_WORKERS=0 and =1 it must give its result; with FMN_WORKERS=4 the third stack of FMN_STACK_MB does not fit, the workers
         after it run on the default stack and the program dies of SIGSEGV. With --fixed: its result, or an exit with words on stderr
  class  the C of src/X5Class.fmn: FMN_MT_ON_LOOP stands in the entry of each of the user's synchronous extern tasks and in none of the
         runtime's own (fmn_io_*, fmn_fs_*); a user's extern with a symbol of the runtime's (prefix fmn_) is refused"""
import os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
AS_LIMIT = 3 << 30


def _make(elm, home, proj, cap, name, out):
    env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_MT", None); env.pop("FIRMIANA_HOME", None)
    for m in (name, "Util"):
        if not os.path.exists(os.path.join(proj, "src", m + ".fmn")): shutil.copy(os.path.join(HERE, "src", m + ".fmn"), os.path.join(proj, "src"))
    p = subprocess.run(cap + [elm, "make", "src/%s.fmn" % name, "--output=" + out, "--rc"], cwd=proj, env=env, capture_output=True, text=True)
    return p.returncode == 0 and os.path.exists(out), p.stdout + p.stderr


def check(a, elm, proj, tmp, cap):
    """yields (ok, what, detail)"""
    only = a.only.split(",") if a.only else None
    if only is None or "stack" in only:
        c = os.path.join(tmp, "x4.c"); exe = os.path.join(tmp, "x4")
        ok, said = _make(elm, a.elm_home, proj, cap, "X4Stack", c)
        if ok: ok = subprocess.run(cap + ["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-DFMN_STATS", c, "-o", exe, "-lm", "-pthread"], capture_output=True).returncode == 0
        if not ok: yield False, "stack: X4Stack builds", said[-600:]
        else:
            def run(n, limit):
                pre = ["prlimit", "--as=%d" % AS_LIMIT, "--core=0"] if limit else ["prlimit", "--core=0"]
                try: r = subprocess.run(cap + pre + ["timeout", "-s", "KILL", "120", exe], env=dict(os.environ, FMN_WORKERS=str(n)), capture_output=True, text=True)
                except OSError as e: return None, str(e), ""
                return r.returncode, r.stdout, r.stderr
            ref = run(0, False)
            yield ref[0] == 0 and "live 0" in ref[2], "stack: X4Stack FMN_WORKERS=0, no limit", "exit %s\n%s" % (ref[0], ref[2][-400:])
            for n in (4,):
                r = run(n, False)
                yield r[0] == 0 and r[1] == ref[1], "stack: X4Stack FMN_WORKERS=%d, no limit: the result of the one-thread run" % n, "exit %s\n%s" % (r[0], r[2][-400:])
            for n in (0, 1):
                r = run(n, True)
                yield r[0] == 0 and r[1] == ref[1], "stack: X4Stack FMN_WORKERS=%d under a 3 GB address space: the result" % n, "exit %s\n%s" % (r[0], r[2][-400:])
            codes = [run(4, True) for _ in range(3)]
            died = [x for x in codes if x[0] in (-11, 139)]
            good = [x for x in codes if (x[0] == 0 and x[1] == ref[1]) or (x[0] not in (0, -11, 139) and x[2].strip())]
            if a.fixed:          # S2: one size for all workers; a size that the user asked for and did not get is said once
                exe2 = exe + "-set"
                b = subprocess.run(cap + ["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-DFMN_STATS", "-DFMN_STACK_MB=1000", c, "-o", exe2, "-lm", "-pthread"], capture_output=True, text=True)
                for lim in (True, False):
                    p = subprocess.run(cap + (["prlimit", "--as=%d" % AS_LIMIT] if lim else []) + ["timeout", "-s", "KILL", "120", exe2], env=dict(os.environ, FMN_WORKERS="4"), capture_output=True, text=True)
                    words = [l for l in p.stderr.splitlines() if l.startswith("FMN_STACK_MB:")]
                    want = ["FMN_STACK_MB: no room for 4 workers with stacks of 1000 MB; each has 250 MB"] if lim else []
                    yield b.returncode == 0 and p.returncode == 0 and p.stdout == ref[1] and words == want, "stack: X4Stack -DFMN_STACK_MB=1000 FMN_WORKERS=4%s: the result, %s" % (" under a 3 GB address space" if lim else "", "one line that says the size" if lim else "no word"), "exit %s\n%s" % (p.returncode, p.stderr[-400:])
            if a.fixed: yield len(good) == 3, "stack: X4Stack FMN_WORKERS=4 under a 3 GB address space: the result, or an exit with a reason", "exits %s\n%s" % ([x[0] for x in codes], codes[0][2][-300:])
            elif died: yield True, "REPRODUCED [S2] stack: X4Stack FMN_WORKERS=4 under a 3 GB address space: %d of 3 runs die of SIGSEGV without a word (exits %s)" % (len(died), [x[0] for x in codes]), ""
            else: yield True, "not reproduced [S2] stack: X4Stack FMN_WORKERS=4 under a 3 GB address space (exits %s)" % [x[0] for x in codes], ""
    if only is None or "class" in only:
        c = os.path.join(tmp, "x5.c")
        ok, said = _make(elm, a.elm_home, proj, cap, "X5Class", c)
        if not ok: yield False, "class: X5Class compiles", said[-600:]
        else:
            text = open(c).read()
            marked, plain = set(), set()
            for m in re.finditer(r"  fmn_ffit_(\w+?)_t \*c = \(fmn_ffit_\1_t \*\)self;\n(.*?)\n}\n", text, re.S):
                (marked if "FMN_MT_ON_LOOP(self);" in m.group(2) else plain).add(m.group(1))
            want = {"t4_t_add", "t4_t_here", "t4_t_wrong"}
            runtime = {s for s in plain if s.startswith(("fmn_io_", "fmn_fs_"))}
            yield marked == want, "class: FMN_MT_ON_LOOP in the entries of the user's three extern tasks only", "marked %s" % sorted(marked)
            yield plain == runtime and len(runtime) >= 5 and any(s.startswith("fmn_fs_") for s in runtime), "class: the runtime's own entries (%d: Cli, Clock, Console, FileSystem) have none" % len(runtime), "unmarked %s" % sorted(plain)
        src = os.path.join(proj, "src", "X5Reserved.fmn")
        open(src, "w").write('module X5Reserved exposing (main)\n\nimport Task exposing (Task)\nimport Util\n\n\nextern task "fmn_fs_exists" mine : Task Never Int\n\n\n'
                             'main : Program () Int Util.Msg\nmain =\n    Util.program (Util.spawnN 2 (\\_ -> mine) |> Task.andThen Util.awaitAll)\n')
        env = dict(os.environ, ELM_HOME=a.elm_home); env.pop("FIRMIANA_MT", None)
        p = subprocess.run(cap + [elm, "make", "src/X5Reserved.fmn", "--output=" + os.path.join(tmp, "x5r.c"), "--rc"], cwd=proj, env=env, capture_output=True, text=True)
        os.remove(src)
        yield p.returncode != 0 and "the C symbol is reserved" in p.stdout + p.stderr, "class: a user's extern task with a symbol of the runtime's is refused (prefix fmn_)", (p.stdout + p.stderr)[-500:]
