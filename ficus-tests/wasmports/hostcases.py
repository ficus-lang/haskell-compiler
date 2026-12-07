"""W2b: host bindings in the WASM reactor (runtime/fic_wasm_host.h, the shim's init({ hosts })), the cases of the wasm-ports step.

host/src/W2bHost.fic (one scenario per run, from its flags) calls the test-only kernel FicusWasmHostTest.hostTask; host_run.mjs is the
host (kinds "echo-after" and "sync-try"). The program is built once as a reactor (`make --output=W2bHost.mjs`) and once more from the
same reactor unit (elm-stuff/ficus-native/W2bHost.mjs.reactor.c) at -O1 with -DFIC_STATS -DFIC_DROP_ALL, the flags of
terminal/src/Wasm.hs otherwise. Each scenario runs on both: stdout = host/expected/<scenario>.out and exit 0; on the counted build
app.stop() must report `FIC_DROP_ALL: 0 objects checked, 0 bad` and `live 0` (nothing alive after the native teardown).
No native C or JavaScript run exists for a host binding (native C has no host yet, IO-D10), so the expected outputs are stated: they
were read and checked by hand against the rules of runtime/fic_wasm_host.h (W2b commit), and the two builds must agree with them.
Scenarios: resolve, reject, order (three in flight, answered out of order), kill (cancel seen by the host, the shim drops the late
answer, the export ignores it), stale (the killed binding's slot reused: the old token is ignored, the new one answers), sync (a
synchronous answer refused with FIC_E_INVALID, the later one accepted), unknown (no host for the kind: the task fails)."""
import os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
DRIVER = os.path.join(HERE, "host_run.mjs")
SCENARIOS = ["resolve", "reject", "order", "kill", "stale", "sync", "unknown", "stopin"]
ENV = {"FIC_TIME": "1700000000000", "TZ": "UTC"}
STACK = 8388608                                       # terminal/src/Wasm.hs stackSize


def cases():
    return [("host-" + s, "host", s) for s in SCENARIOS]


def copy_project(tmp):
    shutil.copytree(os.path.join(HERE, "host"), os.path.join(tmp, "host"), ignore=shutil.ignore_patterns("elm-stuff", "expected"))


def build(elm, elm_home, tmp):
    """(W2bHost.mjs, the counted module), or (None, the message)"""
    proj = os.path.join(tmp, "host")
    mjs = os.path.join(tmp, "hostout", "W2bHost.mjs")
    p = subprocess.run([os.path.abspath(elm), "make", "src/W2bHost.fic", "--output=" + mjs], cwd=proj,
                       env=dict(os.environ, ELM_HOME=elm_home), capture_output=True)
    unit = os.path.join(proj, "elm-stuff", "ficus-native", "W2bHost.mjs.reactor.c")
    if p.returncode != 0 or not os.path.exists(mjs) or not os.path.exists(unit):
        return None, (p.stdout + p.stderr).decode()[-400:]
    counted = os.path.join(tmp, "hostout", "W2bHost.counted.wasm")
    sdk = os.environ["WASI_SDK_PATH"]
    p = subprocess.run([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                        "-std=c99", "-ffp-contract=off", "-O1", "-DFIC_NO_BIG_STACK", "-DFIC_STATS", "-DFIC_DROP_ALL", "-mexec-model=reactor",
                        "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, "-Wl,--max-memory=4294967296", unit, "-o", counted, "-lm"],
                       capture_output=True)
    if p.returncode != 0:
        return None, (p.stdout + p.stderr).decode()[-400:]
    return (mjs, counted), ""


def run_case(c, built):
    name, _proj, scenario = c
    want = open(os.path.join(HERE, "host", "expected", scenario + ".out")).read()
    base = {k: v for k, v in os.environ.items() if not k.startswith("FIC_")}
    for counted in (False, True):
        cmd = ["node", DRIVER, built[0], scenario] + ([built[1]] if counted else [])
        try:
            r = subprocess.run(cmd, env=dict(base, **ENV), capture_output=True, timeout=120)
        except subprocess.TimeoutExpired:
            return (False, name, "timeout" + (" (counted build)" if counted else ""))
        out, err = r.stdout.decode(), r.stderr.decode()
        ok = r.returncode == 0 and out == want
        if counted:
            ok = ok and re.search(r"^FIC_DROP_ALL: 0 objects checked, 0 bad", err, re.M) and re.search(r"^FIC_STATS: allocs \d+ live 0 ", err, re.M)
        if not ok:
            return (False, name + (": counted build (stdout = expected, FIC_DROP_ALL 0 checked, live 0)" if counted else ": stdout = expected"),
                    "exit %d\n--- got\n%s\n--- want\n%s\n--- stderr\n%s" % (r.returncode, out[-600:], want[-600:], err[-600:]))
    return (True, name + ": stdout = expected on both builds; counted build: nothing alive after stop", "")
