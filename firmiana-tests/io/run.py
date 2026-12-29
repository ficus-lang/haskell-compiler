#!/usr/bin/env python3
"""run.py -- the IO-a cases (docs/IO-DESIGN.md IO-D1 to IO-D3, IO-D9, IO-D14): Cli.program, Cli.exit, Console; IO-d: FileSystem.  Standard library only.

  python3 firmiana-tests/io/run.py [--elm bin/elmficIA1] [--only a,b] [-j N] [-v]

Each case is cases/<id>/ with Main.fmn (or Main.elm) and a case.json (optional) whose "kind" is
  run        (default) compiled to C with --no-rc (gcc -O2) and with --rc (gcc -O1, ASan+UBSan, FMN_STATS, FMN_NO_POOL), and to
             JavaScript (run as `node x.js`: a Cli program starts by itself). For each of C --no-rc, C --rc and node: stdout must equal
             expected.out, stderr expected.err (node: without Elm's DEV mode warning line), the exit code "exit" (default 0), and the
             two streams merged into one pipe (2>&1) must be equal on C --no-rc and node (the flush order of IO-D9). The counted run must end
             with 0 live objects and no sanitizer report. With "elm": "<dir>", <dir>/Main.elm (a worker with `port output`) compiled by
             bin/elm0193 and run by elmrun.js under node must print the same stdout, and so must that program compiled to C by --elm.
  pipe       C --no-rc and node: stdout into a pipe whose reader closes it after the first line; the exit code must be "exit"
             (141: C by SIGPIPE, node by EPIPE), stderr empty.
  last       (POST57-FIX) C --no-rc and node, 5 runs each: what the program prints before Cli.exit may vary, but its last line must be `last`, no
             line may hold "never", stderr must be empty and the exit code "exit". "harness": node only, the file that starts the program.
  elm-same   a .elm module: the compiler's report must be the one of bin/elm0193 (from its first `-- ` line), byte for byte.
  elm-worker (IO-b, IO-D4 items 1 and 3) Main.elm, a port module worker: compiled by bin/elm0193 and by --elm to JavaScript, both run
             by elmrun.js under node (argv as flags, `port output` lines, other ports `<port>: <json>`, `port exit` ends with its
             code), and by --elm to C with --no-rc and --rc (the standalone runner, the same conventions): stdout must be expected.out
             and the exit code "exit" on all four (stderr is not compared: node's crash text is not the C runner's).
  fs         (IO-d) FileSystem and Io.Error, run in a fixture directory on C --no-rc, C --rc, node and wasmtime: fsrun.py.
IO-b keys of case.json: "args" (argv after the program; an item {"hex": "ff41"} is raw bytes, for argv that is not UTF-8), "env"
(variables set for the run), "unset" (variables removed), "deps" (IO-d: packages of elm.json, as ffi/run.py), "tty": true (C --no-rc and node also run on a pseudo terminal: stdout,
\r\n read as \n, must be expected.tty). stdin is /dev/null in every other run, unless "stdin" says (IO-c):
  "null" (default), "closed" (fd 0 closed), or an object: the bytes {"text": s} / {"hex": h} / {"gen": n} (n generated lines,
  gen_lines), fed "via" "file" (default: a regular file), "pipe" (after "pre" s, written in pieces of "chunk" bytes, "delay" s apart, then closed)
  or "hold" (written, then the pipe stays open until the program ends).
IO-c keys: "node": false (no node run: FMN_TIME cases), "tcc": true (also built with tcc --no-rc, its stdout must be expected.out).
  wasm-refuse  (IO-c) `make --target=wasm` must fail with a report holding "refuse".
A run that takes more than 20 s fails (IO-D2: the program ends when run ends, whatever timers remain).
"""
import argparse, json, os, pty, select, shutil, subprocess, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "attach"))
import attach, mkhome
import fsrun

ROOT = attach.ROOT
CC = os.environ.get("CC", "gcc")
NO_REF = bool(os.environ.get("IO_NO_ELM0193"))     # MAC-1: elm0193 is a Linux binary: leave its legs out
LEAKS = "detect_leaks=0" if sys.platform == "darwin" else "detect_leaks=1"     # MAC-1: Apple clang has no LeakSanitizer (FMN_STATS still checks live 0)
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]
DEV = "Compiled in DEV mode."
ELM0193 = os.path.join(ROOT, "bin", "elm0193")


def setup(src, dst, sub=None, deps=()):
    os.makedirs(dst)
    s = os.path.join(src, sub) if sub else src
    shutil.copytree(s, os.path.join(dst, "src"), ignore=shutil.ignore_patterns("case.json", "harness.js", "*.md", "expected.*", "elm"))
    json.dump(attach.elm_json(list(deps)), open(os.path.join(dst, "elm.json"), "w"))     # IO-d: "deps" of case.json


def main_file(d):
    return "src/Main.fmn" if os.path.exists(os.path.join(d, "src", "Main.fmn")) else "src/Main.elm"


def report(out):
    i = out.find("-- ")
    return out[i:] if i >= 0 else out


def gen_lines(n):
    """IO-c: the generated input of {"gen": n}: lines of varying length, one with \\r\\n every 7th, no final newline"""
    return "".join("line %d %s%s" % (i, "x" * (i % 97), "\r\n" if i % 7 == 0 else "\n") for i in range(1, n)).encode() + b"last"


def stdin_of(spec, work):
    """IO-c: (via, bytes, spec) of the case's stdin"""
    s = spec.get("stdin", "null")
    if isinstance(s, str): return (s, b"", {})
    data = s["text"].encode() if "text" in s else bytes.fromhex(s["hex"]) if "hex" in s else gen_lines(s["gen"]) if "gen" in s else b""
    via = s.get("via", "file")
    if via == "file":
        path = os.path.join(work, "stdin-%d.bin" % threading.get_ident())
        open(path, "wb").write(data)
        return ("file", path, s)
    return (via, data, s)


def run(cmd, cwd, env=None, merged=False, stdin=None, limit=20):
    via, data, s = stdin or ("null", b"", {})
    pre, sin, f = None, subprocess.DEVNULL, None
    # MAC-1: under the virtual clock the input must be there before the first poll (fmn_loop.h), so a pipe that is only written
    # and closed is filled before the program starts (small inputs: they fit in the pipe's buffer)
    if via == "pipe" and "FMN_TIME" in (env or {}) and not (s.get("pre") or s.get("chunk")) and len(data) <= 4096:
        r, w0 = os.pipe(); os.write(w0, data); os.close(w0); f = os.fdopen(r, "rb"); sin = f; via = "filled"
    elif via == "file": f = open(data, "rb"); sin = f
    elif via == "closed": sin = None; pre = lambda: os.close(0)
    elif via in ("pipe", "hold"): sin = subprocess.PIPE
    try:
        p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=sin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT if merged else subprocess.PIPE, preexec_fn=pre)
    finally:
        if f: f.close()
    w = p.stdin; p.stdin = None
    def feed():
        try:
            time.sleep(s.get("pre", 0))
            chunk = s.get("chunk") or max(1, len(data))
            for i in range(0, len(data), chunk):
                if i: time.sleep(s.get("delay", 0.02))
                w.write(data[i:i + chunk]); w.flush()
            if via == "hold": p.wait()
        except (BrokenPipeError, OSError): pass
        finally:
            try: w.close()
            except OSError: pass
    t = threading.Thread(target=feed, daemon=True) if w else None
    if t: t.start()
    try:
        out, err = p.communicate(timeout=limit)
    except subprocess.TimeoutExpired:
        p.kill(); p.communicate(); return None
    if t: t.join(5)
    return (out.decode("utf-8", "replace"), "" if merged else err.decode("utf-8", "replace"), p.returncode)


def args_of(spec):
    return [bytes.fromhex(a["hex"]) if isinstance(a, dict) else a for a in spec.get("args", [])]


def env_of(spec, base=None):
    e = dict(base if base is not None else os.environ)
    for k in spec.get("unset", []): e.pop(k, None)
    e.update(spec.get("env", {}))
    return e


def tty_run(cmd, cwd, env):
    """stdin, stdout and stderr on one pseudo terminal; what it shows, \r\n as \n"""
    m, s = pty.openpty()
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=s, stdout=s, stderr=s, close_fds=True)
    os.close(s)
    out = b""
    while True:
        r, _, _ = select.select([m], [], [], 20)
        if not r: p.kill(); os.close(m); return None
        try: chunk = os.read(m, 4096)
        except OSError: break
        if not chunk: break
        out += chunk
    os.close(m)
    p.wait()
    return out.decode("utf-8", "replace").replace("\r\n", "\n")


def no_dev(text):
    return "".join(l for l in text.splitlines(True) if not l.startswith(DEV))


def pipe_run(cmd, cwd, env=None, stdin=None):
    f = open(stdin, "rb") if stdin else subprocess.DEVNULL     # IO-h: stdin of a pipe case ("stdin" as for run cases, a file)
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=f, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    first = p.stdout.readline()
    p.stdout.close()
    try:
        err = p.stderr.read()
        code = p.wait(timeout=20)
    except subprocess.TimeoutExpired:
        p.kill(); return None
    return (first.decode("utf-8", "replace"), err.decode("utf-8", "replace"), code)


def build_c(elm, d, env, mode, tag):
    rc, out = attach.run([elm, "make", main_file(d), "--output=%s.c" % tag, mode], d, env, limit=300)
    if rc != 0: return None, "%s COMPILE-FAIL:\n%s" % (mode, out.strip()[-1500:])
    flags = ["-std=c99", "-ffp-contract=off"] + (["-O2"] if mode == "--no-rc" else ["-O1", "-DFMN_STATS", "-DFMN_NO_POOL"] + SAN)
    exe = os.path.join(d, tag)
    b = subprocess.run([CC] + flags + ["-w", exe + ".c", "-o", exe, "-lm"], capture_output=True, text=True)
    if b.returncode != 0: return None, "%s CC-FAIL %s" % (mode, b.stderr[-800:])
    return exe, None


def one(cid, elm, verbose):
    src = os.path.join(HERE, "cases", cid)
    spec = json.load(open(os.path.join(src, "case.json"))) if os.path.exists(os.path.join(src, "case.json")) else {}
    kind = spec.get("kind", "run")
    want = spec.get("exit", 0)
    work = tempfile.mkdtemp(prefix="io-")
    home = os.path.join(work, "home"); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home)
    def ref_env():     # GATES-speed: elm0193 in a home of its own (it shares the 0.19.3 artifact store with the Firmiana compiler otherwise)
        rh = os.path.join(work, "home-ref")
        if not os.path.isdir(rh): mkhome.make(rh)
        return dict(env, ELM_HOME=rh)
    res = []
    try:
        d = os.path.join(work, "p"); setup(src, d, deps=spec.get("deps", ()))
        if kind == "fs":     # IO-d (fsrun.py)
            return fsrun.one(src, d, work, elm, env, spec, want, verbose, sys.modules[__name__])
        if kind == "elm-same":
            if NO_REF: return ["skipped (needs elm0193) ok"]
            _, ours = attach.run([elm, "make", main_file(d), "--output=x.js"], d, env, limit=300)
            r = os.path.join(work, "r"); setup(src, r)
            _, ref = attach.run([ELM0193, "make", main_file(r), "--output=x.js"], r, ref_env(), limit=300)
            same = report(ours).rstrip() == report(ref).rstrip() and "-- " in ref
            return ["elm-same ok"] if same else ["ELM-SAME DIFFERS\n--- ours\n%s\n--- elm0193\n%s" % (report(ours)[-1200:], report(ref)[-1200:])]
        args, renv0 = args_of(spec), env_of(spec)
        sin = stdin_of(spec, work)
        if kind == "elm-worker":
            return elm_worker(src, d, work, elm, env, args, renv0, want, verbose, sin)
        if kind == "wasm-refuse":     # IO-c
            if os.environ.get("IO_NO_WASM"): return ["skipped (IO_NO_WASM) ok"]
            rc, out = attach.run([elm, "make", main_file(d), "--target=wasm", "--output=x.wasm"], d, env, limit=300)
            return ["wasm-refuse ok"] if rc != 0 and spec.get("refuse", "CONSOLE READS ON WASM") in out else ["WASM NOT REFUSED (rc %d):\n%s" % (rc, out[-1200:])]
        rc, out = attach.run([elm, "make", main_file(d), "--output=x.js"], d, env, limit=300)
        if rc != 0: return ["js COMPILE-FAIL:\n%s" % out.strip()[-1500:]]
        node = ["node", os.path.join(d, "x.js")] + args
        if kind == "last":
            legs = [("node", node if "harness" not in spec else ["node", os.path.join(src, spec["harness"]), os.path.join(d, "x.js")])]
            if "harness" not in spec:
                exe, err = build_c(elm, d, env, "--no-rc", "xn")
                if err: return [err]
                legs.append(("c", [exe]))
            for name, cmd in legs:
                bad = []
                for _ in range(5):
                    r = run(cmd, d, renv0, stdin=sin)
                    if r is None: bad.append("TIMEOUT"); continue
                    o, e, code = r
                    if code != want or no_dev(e) != "" or not ("\n" + o).endswith("\nlast\n") or "never" in o: bad.append("exit %d, stderr %r, stdout ends %r" % (code, e[-300:], o[-300:]))
                res.append("%s last %s" % (name, "; ".join(bad) or "ok"))
            return res
        if kind == "pipe":
            exe, err = build_c(elm, d, env, "--no-rc", "xn")
            if err: return [err]
            for name, cmd in (("c", [exe]), ("node", node)):
                sv = stdin_of(spec, d)
                r = pipe_run(cmd, d, stdin=sv[1] if sv[0] == "file" else None)
                if r is None: res.append("%s TIMEOUT" % name); continue
                first, e, code = r
                bad = [] if code == want and no_dev(e) == "" and first == spec.get("first", "line 1\n") else ["exit %d, stderr %r, first %r" % (code, e[-300:], first)]
                res.append("%s pipe %s" % (name, ", ".join(bad) or "ok"))
            return res
        exp_out = open(os.path.join(src, "expected.out"), newline="").read()
        exp_err = open(os.path.join(src, "expected.err"), newline="").read() if os.path.exists(os.path.join(src, "expected.err")) else ""
        runs = {}
        for mode, tag in (("--no-rc", "xn"), ("--rc", "xr")):
            exe, err = build_c(elm, d, env, mode, tag)
            if err: res.append(err); continue
            renv = dict(renv0, ASAN_OPTIONS=LEAKS) if mode == "--rc" else renv0
            runs[mode] = (exe, renv)
        if spec.get("node", True): runs["node"] = (None, renv0)
        merged = {}
        for name, (exe, renv) in runs.items():
            cmd = [exe] + args if exe else node
            # MAC-1: Apple's ASan runtime opens a socket before main, which takes a closed fd 0: that build reads /dev/null
            leg_in = ("null", b"", {}) if name == "--rc" and sin[0] == "closed" and sys.platform == "darwin" else sin
            r = run(cmd, d, renv, stdin=leg_in)
            m = run(cmd, d, renv, merged=True, stdin=leg_in)
            if r is None or m is None: res.append("%s TIMEOUT (more than 20 s)" % name); continue
            o, e, code = r
            if name == "node": e = no_dev(e)
            merged[name] = no_dev(m[0]) if name == "node" else m[0]
            stats = ""
            if name == "--rc":
                lines = e.splitlines(True)
                stats = "".join(l for l in lines if l.startswith("fmn_stats") or " live " in l)
                e = "".join(l for l in lines if not (l.startswith("fmn_stats") or " live " in l or l.startswith("FMN_STATS")))
            bad = []
            if code != want: bad.append("exit %d (expected %d)" % (code, want))
            if o != exp_out: bad.append("STDOUT DIFFERS")
            if e != exp_err: bad.append("STDERR DIFFERS")
            if name == "--rc" and " live 0 " not in stats: bad.append("live objects: " + stats.strip()[-200:])
            if name == "--rc" and "rc_stderr" in spec and spec["rc_stderr"] not in "".join(lines): bad.append("stderr lacks %r" % spec["rc_stderr"])     # IO-c
            if "runtime error" in e or "AddressSanitizer" in e or "LeakSanitizer" in e: bad.append("sanitizer report")
            if bad or verbose:
                res.append("%s %s\n--- stdout\n%s--- stderr\n%s" % (name, ", ".join(bad) or "ran", o[-1500:], e[-800:]))
            else:
                res.append("%s ok" % name)
        if spec.get("tcc") and (sys.platform != "darwin" or shutil.which("tcc")):     # IO-c: tcc builds the poll loop
            rc, out = attach.run([elm, "make", main_file(d), "--output=xt.c", "--no-rc"], d, env, limit=300)
            b = subprocess.run(["tcc", "-w", os.path.join(d, "xt.c"), "-o", os.path.join(d, "xt"), "-lm", "-lpthread"], capture_output=True, text=True) if rc == 0 else None
            got = run([os.path.join(d, "xt")] + args, d, renv0, stdin=sin) if b is not None and b.returncode == 0 else None
            res.append("tcc ok" if got and got[0] == exp_out and got[2] == want else "TCC DIFFERS\n%s" % (got[0][-800:] if got else (b.stderr[-800:] if b else out[-800:])))
        if spec.get("tty"):
            exp_tty = open(os.path.join(src, "expected.tty")).read()
            for name in ("--no-rc", "node"):
                if name not in runs: continue
                got = tty_run([runs[name][0]] + args if runs[name][0] else node, d, renv0)
                res.append("%s tty ok" % name if got is not None and no_dev(got) == exp_tty else "%s TTY DIFFERS\n%s" % (name, got))
        if "--no-rc" in merged and "node" in merged:
            res.append("merged ok" if merged["--no-rc"] == merged["node"]
                       else "MERGED DIFFERS\n--- c\n%s--- node\n%s" % (merged["--no-rc"][-800:], merged["node"][-800:]))
        if "elm" in spec and not NO_REF:
            r = os.path.join(work, "e"); setup(src, r, spec["elm"])
            rc, out = attach.run([ELM0193, "make", "src/Main.elm", "--output=x.js"], r, ref_env(), limit=300)
            if rc != 0: res.append("elm0193 COMPILE-FAIL:\n%s" % out.strip()[-800:])
            else:
                got = run(["node", os.path.join(HERE, "elmrun.js"), os.path.join(r, "x.js")], r, stdin=sin)
                res.append("elm0193 worker ok" if got and got[0] == exp_out else "ELM0193 WORKER DIFFERS\n%s" % (got[0][-800:] if got else "timeout"))
            rc, out = attach.run([elm, "make", "src/Main.elm", "--output=w.c"], r, env, limit=300)
            if rc != 0: res.append("elm worker C COMPILE-FAIL:\n%s" % out.strip()[-800:])
            else:
                b = subprocess.run([CC, "-std=c99", "-ffp-contract=off", "-O2", "-w", os.path.join(r, "w.c"), "-o", os.path.join(r, "w"), "-lm"], capture_output=True, text=True)
                got = run([os.path.join(r, "w")], r, stdin=sin) if b.returncode == 0 else None
                res.append("elm worker C ok" if got and got[0] == exp_out and got[2] == 0 else "ELM WORKER C DIFFERS\n%s" % (got[0][-800:] if got else b.stderr[-800:]))
        return res
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)


def elm_worker(src, d, work, elm, env, args, renv, want, verbose, sin=None):
    """IO-b: a .elm port worker under elm0193 + elmrun.js, ours + elmrun.js, ours on C --no-rc and --rc"""
    exp_out = open(os.path.join(src, "expected.out"), newline="").read()
    elmrun = os.path.join(HERE, "elmrun.js")
    res = []
    r = os.path.join(work, "r"); setup(src, r)
    for name, comp, dd in (("elm0193 node", ELM0193, r), ("ours node", elm, d))[1 if NO_REF else 0:]:
        rc, out = attach.run([comp, "make", "src/Main.elm", "--output=x.js"], dd, env, limit=300)
        if rc != 0: res.append("%s COMPILE-FAIL:\n%s" % (name, out.strip()[-800:])); continue
        res.append(check(name, run(["node", elmrun, os.path.join(dd, "x.js")] + args, dd, renv, stdin=sin), exp_out, want, verbose))
    for mode, tag in (("--no-rc", "xn"), ("--rc", "xr")):
        exe, err = build_c(elm, d, env, mode, tag)
        if err: res.append(err); continue
        e = dict(renv, ASAN_OPTIONS=LEAKS) if mode == "--rc" else renv
        res.append(check("C " + mode, run([exe] + args, d, e, stdin=sin), exp_out, want, verbose, mode == "--rc"))
    return res


def check(name, r, exp_out, want, verbose, counted=False):
    if r is None: return "%s TIMEOUT" % name
    o, e, code = r
    bad = []
    if code != want: bad.append("exit %d (expected %d)" % (code, want))
    if o != exp_out: bad.append("STDOUT DIFFERS")
    if counted and " live 0 " not in e and "fmn_stats" in e: bad.append("live objects")
    if "runtime error" in e or "AddressSanitizer" in e or "LeakSanitizer" in e: bad.append("sanitizer report")
    if bad or verbose: return "%s %s\n--- stdout\n%s--- stderr\n%s" % (name, ", ".join(bad) or "ran", o[-1500:], e[-800:])
    return "%s ok" % name


def one_caught(cid, elm, verbose):
    """a case that raises is a failed case: the others are still run and reported"""
    try: return one(cid, elm, verbose)
    except Exception as ex: return ["RAISED %s: %s" % (type(ex).__name__, ex)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", default=os.path.join(ROOT, "bin", "elmficIB1")); ap.add_argument("--only"); ap.add_argument("-v", action="store_true")
    ap.add_argument("-j", type=int, default=4, help="parallel cases (at most 4 with --rc builds)")
    a = ap.parse_args()
    ids = a.only.split(",") if a.only else sorted(os.listdir(os.path.join(HERE, "cases")))
    elm = os.path.abspath(a.elm)
    with ThreadPoolExecutor(max_workers=max(1, min(a.j, 4))) as ex:
        results = list(ex.map(lambda c: (c, one_caught(c, elm, a.v)), ids))
    bad = []
    for cid, res in results:
        print("==", cid)
        for line in res: print("  " + line.replace("\n", "\n  "))
        if not res or not all(l.endswith(" ok") for l in res): bad.append(cid)
    print("io: %d cases, %d failed%s" % (len(ids), len(bad), (": " + ", ".join(bad)) if bad else ""))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
