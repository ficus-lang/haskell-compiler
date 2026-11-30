"""W2 follow-up: wasm32 regressions for the heap objects that keep a reference where the packed generic walk (release, the FIC_DROP_ALL
check) would not find it on wasm32 (4 byte references, 8 byte words): fic_task_bind, fic_task_recv, fic_mail (FIC_KID_STRIDE) and
fic_conc_op (its reference w also kept in the packed r). Before the fixes the scheduler programs looped, ran out of memory or trapped,
and every Concurrent message built at run time leaked (W2ConcSend: live 6000 on wasm32, 0 natively).

Each case is two runs under wasmtime (default engine stack) with the environment of its table:
  - the WASI command (`make --target=wasm --output=P.wasm`): stdout = the golden, exit 0;
  - a count check: the program's C (`make --rc --output=P.c`) built with wasi-sdk as section 6 of docs/WASM-DESIGN.md says, at -O1 with
    -DFIC_STATS -DFIC_DROP_ALL: stdout = the golden, exit 0, and `FIC_DROP_ALL: 0 objects checked, 0 bad` (nothing alive at the end).
Goldens: e2 programs: elm0193's (expected/e2_*.out, compared through effects-e2's filter for clock dependent lines); Concurrent programs
(Elm has none): the outputs that the C and the JavaScript builds both give (t1a/expected, wasmports/conc/expected).
Used by run.py (the wasm-ports gate step): `cases()` lists them, `build()` and `run_case()` build and run one."""
import os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
FT = os.path.dirname(HERE)

# name -> the objects it exercises
E2_CASES = {
    "E2Time": "Time.every and Time.now: fic_task_bind, fic_task_recv, fic_mail",
    "G17a": "a Time.every tagger capturing the model: fic_task_recv, fic_mail",
    "E2Random": "Random.generate seeded from Time.now: fic_task_bind",
    "E2Seed": "Random.generate with FIC_SEED: fic_task_bind",
    "E2Teardown": "a killed interval and sleeper at the end: fic_task_bind, fic_mail",
}
CONC_CASES = {                                       # (project, program) -> the objects it exercises
    ("conc", "W2ConcSend"): "Concurrent.send of run time Strings and records: fic_conc_op with a reference w",
    ("t1a", "T1aMailbox"): "Concurrent.send of custom type values: fic_conc_op with a reference w",
    ("t1a", "T1aChannel"): "channel sends: fic_conc_op, fic_mail",
    ("t1a", "T1aWithin"): "receiveWithin and its timeout: fic_conc_op with a scalar w, timers",
}
CONC_ENV = {"FIC_TIME": "1700000000000", "TZ": "UTC"}
PROJECT_DIRS = {"t1a": os.path.join(FT, "t1a"), "conc": os.path.join(HERE, "conc")}
STACK = 8388608                                       # terminal/src/Wasm.hs stackSize


def cases(E2):
    """(name, project, program, environment, want text, filter)"""
    out = []
    for n in E2_CASES:
        env, _copies, filt, _ = E2.TESTS[n]
        want = open(os.path.join(FT, "expected", "e2_%s.out" % n.lower())).read()
        out.append(("e2-%s@wasmtime" % n, "effects2", n, E2.envOf(env), want, filt))
    for (proj, n) in CONC_CASES:
        want = open(os.path.join(PROJECT_DIRS[proj], "expected", n + ".out")).read()
        out.append(("%s-%s@wasmtime" % (proj, n), proj, n, dict(CONC_ENV), want, None))
    return out


def copy_projects(tmp):
    for proj, d in PROJECT_DIRS.items():
        shutil.copytree(d, os.path.join(tmp, proj), ignore=shutil.ignore_patterns("elm-stuff", "expected", "o6"))


def build(elm, elm_home, tmp, proj, prog):
    """(P.wasm, the count check build Ps.wasm), or (None, the message)"""
    base = os.path.join(tmp, "cmd", proj, prog)
    env = dict(os.environ, ELM_HOME=elm_home)
    cwd = os.path.join(tmp, proj)
    msgs = []
    for out, extra in ((base + ".wasm", []), (base + ".c", ["--rc"])):
        p = subprocess.run([os.path.abspath(elm), "make", "src/%s.fic" % prog] + extra + ["--output=" + out], cwd=cwd, env=env, capture_output=True)
        if p.returncode != 0 or not os.path.exists(out):
            return None, (p.stdout + p.stderr).decode()[-400:]
    sdk = os.environ["WASI_SDK_PATH"]
    p = subprocess.run([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                        "-std=c99", "-ffp-contract=off", "-O1", "-DFIC_NO_BIG_STACK", "-DFIC_STATS", "-DFIC_DROP_ALL",
                        "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, base + ".c", "-o", base + "s.wasm", "-lm"], capture_output=True)
    if p.returncode != 0:
        return None, (p.stdout + p.stderr).decode()[-400:]
    return (base + ".wasm", base + "s.wasm"), ""


def run_case(c, built):
    name, _proj, _prog, env, want, filt = c
    cmd = [os.environ.get("WASMTIME", "wasmtime"), "run"]
    for k, v in sorted(env.items()):
        cmd += ["--env", "%s=%s" % (k, v)]
    exp = filt(want) if filt else want
    for wasm, counted in ((built[0], False), (built[1], True)):
        try:
            r = subprocess.run(cmd + [wasm], capture_output=True, timeout=300)
        except subprocess.TimeoutExpired:
            return (False, name, "timeout" + (" (count check build)" if counted else ""))
        out, err = r.stdout.decode(), r.stderr.decode()
        got = filt(out) if filt else out
        ok = r.returncode == 0 and got == exp
        if counted:
            ok = ok and re.search(r"^FIC_DROP_ALL: 0 objects checked, 0 bad", err, re.M) is not None
        if not ok:
            return (False, name + (": count check (FIC_DROP_ALL: 0 objects checked, 0 bad)" if counted else ": wasmtime stdout = golden"),
                    "exit %d\n--- got\n%s\n--- want\n%s\n--- stderr\n%s" % (r.returncode, got[-500:], exp[-500:], err[-600:]))
    return (True, name + ": wasmtime stdout = golden; counted build: nothing alive at the end", "")
