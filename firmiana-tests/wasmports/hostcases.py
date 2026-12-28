"""W2b: host bindings in the WASM reactor (runtime/fmn_wasm_host.h, the shim's init({ hosts })), the cases of the wasm-ports step.

host/src/W2bHost.fmn (one scenario per run, from its flags) calls the test-only kernel FirmianaWasmHostTest.hostTask; host_run.mjs is the
host (kinds "echo-after" and "sync-try"). The program is built once as a reactor (`make --output=W2bHost.mjs`) and once more from the
same reactor unit (elm-stuff/firmiana-native/W2bHost.mjs.reactor.c) at -O1 with -DFMN_STATS -DFMN_DROP_ALL, the flags of
terminal/src/Wasm.hs otherwise. Each scenario runs on both: stdout = host/expected/<scenario>.out and exit 0; on the counted build
app.stop() must report `FMN_DROP_ALL: 0 objects checked, 0 bad` and `live 0` (nothing alive after the native teardown).
No native C or JavaScript run exists for a host binding (native C has no host yet, IO-D10), so the expected outputs are stated: they
were read and checked by hand against the rules of runtime/fmn_wasm_host.h (W2b commit), and the two builds must agree with them.
Scenarios: resolve, reject, order (three in flight, answered out of order), kill (cancel seen by the host, the shim drops the late
answer, the export ignores it), stale (the killed binding's slot reused: the old token is ignored, the new one answers), sync (a
synchronous answer refused with FMN_E_INVALID, the later one accepted), unknown (no host for the kind: the task fails).
GUI-R3a: hostapi/src/HostApi.fmn calls the public Firmiana.Host.call against a mock of the GUI host's globalThis.firmianaHosts
(hostapi_run.mjs), on three builds: the reactor, the counted one, and JavaScript (`make --output=HostApi.js`); every stdout must be
hostapi/expected/<scenario>.out. Scenarios: answer, errors (every code of the raw error, an unknown one, none), kill (before the
answer), stale (the answer to a killed call comes while a new one waits), same (one Task value run three times, one of them killed),
two (answered out of order), unknown (inherited names are no services), nohosts (an ordinary browser), proxy (the GUI host's form).
GUI-R3b: dialog, file (Firmiana.Host.Dialog and Firmiana.Host.File: the request as sent, the answers; "" is Nothing), wrapper-errors (every code of
the host's errors through the wrappers: NoHost, NotAllowed, BadRequest, Failed, an unknown code), dialog-kill (the cancel reaches the host), nohosts-wrappers (no firmianaHosts: NoHost from each)."""
import os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
DRIVER = os.path.join(HERE, "host_run.mjs")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
SCENARIOS = ["resolve", "reject", "order", "kill", "stale", "sync", "unknown", "stopin"]
API = ["answer", "errors", "kill", "stale", "same", "two", "unknown", "nohosts", "proxy",     # GUI-R3a
       "dialog", "file", "wrapper-errors", "dialog-kill", "nohosts-wrappers"]     # GUI-R3b
PROGRAM = {"host": "W2bHost", "hostapi": "HostApi"}
ENV = {"FMN_TIME": "1700000000000", "TZ": "UTC"}
STACK = 8388608                                       # terminal/src/Wasm.hs stackSize


def cases():
    return [("host-" + s, "host", s) for s in SCENARIOS] + [("hostapi-" + s, "hostapi", s) for s in API]


def copy_project(tmp):
    for p in PROGRAM:
        shutil.copytree(os.path.join(HERE, p), os.path.join(tmp, p), ignore=shutil.ignore_patterns("elm-stuff", "expected"))


def build(elm, elm_home, tmp):
    """{project: (the reactor, the counted module, the JavaScript output or None)}, or (None, the message)"""
    res = {}
    for p in PROGRAM:
        built, why = build_one(elm, elm_home, tmp, p)
        if built is None: return None, why
        res[p] = built
    return res, ""


def build_one(elm, elm_home, tmp, p):
    name = PROGRAM[p]
    proj = os.path.join(tmp, p)
    mjs = os.path.join(tmp, "hostout", name + ".mjs")
    env = dict(os.environ, ELM_HOME=elm_home)
    r = subprocess.run([os.path.abspath(elm), "make", "src/%s.fmn" % name, "--output=" + mjs], cwd=proj, env=env, capture_output=True)
    unit = os.path.join(proj, "elm-stuff", "firmiana-native", name + ".mjs.reactor.c")
    if r.returncode != 0 or not os.path.exists(mjs) or not os.path.exists(unit):
        return None, (r.stdout + r.stderr).decode()[-400:]
    counted = os.path.join(tmp, "hostout", name + ".counted.wasm")
    sdk = os.environ["WASI_SDK_PATH"]
    r = subprocess.run([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                        "-std=c99", "-ffp-contract=off", "-O1", "-DFMN_NO_BIG_STACK", "-DFMN_STATS", "-DFMN_DROP_ALL", "-mexec-model=reactor",
                        "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, "-Wl,--max-memory=4294967296", unit, "-o", counted, "-lm"],
                       capture_output=True)
    if r.returncode != 0:
        return None, (r.stdout + r.stderr).decode()[-400:]
    js = None
    if p == "hostapi":
        js = os.path.join(tmp, "hostout", name + ".js")
        r = subprocess.run([os.path.abspath(elm), "make", "src/%s.fmn" % name, "--output=" + js], cwd=proj, env=env, capture_output=True)
        if r.returncode != 0: return None, (r.stdout + r.stderr).decode()[-400:]
    return (mjs, counted, js), ""


def run_case(c, built):
    name, p, scenario = c
    mjs, counted_wasm, js = built[p]
    driver = DRIVER if p == "host" else os.path.join(HERE, "hostapi_run.mjs")
    want = open(os.path.join(HERE, p, "expected", scenario + ".out")).read()
    base = {k: v for k, v in os.environ.items() if not k.startswith("FMN_")}
    for leg in ["release", "counted"] + (["js"] if js else []):
        cmd = CAP + ["node", driver, js if leg == "js" else mjs, scenario] + ([counted_wasm] if leg == "counted" else [])
        try:
            r = subprocess.run(cmd, env=dict(base, **ENV), capture_output=True, timeout=120)
        except subprocess.TimeoutExpired:
            return (False, name, "timeout (%s)" % leg)
        out, err = r.stdout.decode(), r.stderr.decode()
        ok = r.returncode == 0 and out == want
        if leg == "counted":
            ok = ok and re.search(r"^FMN_DROP_ALL: 0 objects checked, 0 bad", err, re.M) and re.search(r"^FMN_STATS: allocs \d+ live 0 ", err, re.M)
        if not ok:
            return (False, "%s: %s build (stdout = expected%s)" % (name, leg, ", FMN_DROP_ALL 0 checked, live 0" if leg == "counted" else ""),
                    "exit %d\n--- got\n%s\n--- want\n%s\n--- stderr\n%s" % (r.returncode, out[-1500:], want[-1500:], err[-600:]))
    return (True, name + ": stdout = expected on every build%s; counted build: nothing alive after stop" % (" (JavaScript too)" if js else ""), "")
