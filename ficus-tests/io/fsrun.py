"""fsrun.py -- the IO-d cases of run.py ("kind": "fs"; docs/IO-DESIGN.md IO-D7, IO-D8, IO-D11): FileSystem and Io.Error.

Each leg runs the program with its working directory a fresh fixture directory inside the case's temporary directory (all paths of
the programs are relative, so nothing outside it is touched), umask 022:

  C --no-rc (gcc -O2), C --rc (gcc -O1, ASan+UBSan, FIC_STATS, FIC_NO_POOL: live 0, no sanitizer report), node, and when
  WASI_SDK_PATH and wasmtime are there (and not --no-wasm) --target=wasm --no-rc under `wasmtime run --dir=.` (the fixture is the
  preopened directory).

Each must give stdout expected.out, stderr expected.err (empty when absent), the exit code "exit" (default 0), and leave the tree
expected.tree (every entry below the fixture, sorted by bytes: kind, permission bits, the size and the text or hex of a file, the
target of a link). A WASM leg compares with expected.wasm.out / expected.wasm.tree when they exist (the differences WASI makes,
named in the case's "wasm-note").

case.json keys: "deps" (packages, as ffi/run.py), "fixture": a list of
  {"dir": p} | {"file": p, "text": t} | {"file": p, "hex": h} | {"symlink": p, "to": t} | {"fifo": p} |
  {"chmod": p, "mode": "755"} | {"mtime": p, "ms": n}
(p is a relative path, or {"hex": "..."} for a name that is not UTF-8), "exit", "wasm": false (with "wasm-note": the reason) to
leave WASM out. IO_BLESS=1 writes the missing expected.out / .err / .tree from the C --no-rc leg (to be reviewed).
A case with a chmod needs a user that is not root (root ignores permission bits): as root it is skipped and reported.
"""
import errno, json, os, resource, shutil, stat, subprocess, sys

WASMTIME = os.environ.get("WASMTIME", "wasmtime")
WASM = bool(os.environ.get("WASI_SDK_PATH")) and shutil.which(WASMTIME) is not None


def _name(p):
    return bytes.fromhex(p["hex"]) if isinstance(p, dict) else p.encode()


def make_fixture(root, ops):
    os.makedirs(root)
    rb = os.fsencode(root)
    for op in ops:
        if "dir" in op: os.makedirs(os.path.join(rb, _name(op["dir"])), exist_ok=True)
        elif "file" in op:
            data = bytes.fromhex(op["hex"]) if "hex" in op else op.get("text", "").encode()
            with open(os.path.join(rb, _name(op["file"])), "wb") as f: f.write(data)
        elif "symlink" in op: os.symlink(op["to"], os.path.join(rb, _name(op["symlink"])))
        elif "fifo" in op: os.mkfifo(os.path.join(rb, _name(op["fifo"])))
        elif "chmod" in op: os.chmod(os.path.join(rb, _name(op["chmod"])), int(op["mode"], 8))
        elif "mtime" in op:
            ns = op["ms"] * 1000000
            os.utime(os.path.join(rb, _name(op["mtime"])), ns=(ns, ns))


def _show(b):
    try:
        t = b.decode("utf-8")
        return json.dumps(t, ensure_ascii=False) if len(t) <= 200 else "%s... (%d bytes)" % (json.dumps(t[:80], ensure_ascii=False), len(b))
    except UnicodeDecodeError:
        return "hex " + (b.hex() if len(b) <= 64 else b[:32].hex() + "... (%d bytes)" % len(b))


def tree(root):
    """the entries below root, one line each"""
    rb = os.fsencode(root)
    out = []
    for dp, dirs, files in os.walk(rb):
        dirs.sort(); files.sort()
        for n in dirs + files:
            full = os.path.join(dp, n)
            rel = os.path.relpath(full, rb)
            relt = rel.decode("utf-8", "backslashreplace")
            st = os.lstat(full)
            mode = "%03o" % stat.S_IMODE(st.st_mode)
            if stat.S_ISLNK(st.st_mode): out.append("%s link -> %s" % (relt, os.readlink(full).decode()))
            elif stat.S_ISDIR(st.st_mode): out.append("%s dir %s" % (relt, mode))
            elif stat.S_ISFIFO(st.st_mode): out.append("%s fifo %s" % (relt, mode))
            else:
                try: data = open(full, "rb").read()
                except PermissionError: data = None
                out.append("%s file %s %s" % (relt, mode, "unreadable" if data is None else "%d %s" % (len(data), _show(data))))
    return "".join(sorted(l + "\n" for l in out))


def unlock(root):
    """make every directory readable and writable again (top down, before os.walk lists it), so the fixture can be removed"""
    os.chmod(root, 0o755)
    for dp, dirs, files in os.walk(root):
        for n in dirs:
            try: os.chmod(os.path.join(dp, n), 0o755)
            except OSError: pass


def _umask():
    os.umask(0o022)


def _capped():
    """the C --no-rc leg: at most 4 GB of address space (ASan, node and wasmtime reserve more than that, so they are not capped)"""
    os.umask(0o022)
    if sys.platform != "darwin":     # MAC-1: macOS refuses an address space limit
        resource.setrlimit(resource.RLIMIT_AS, (4 << 30, 4 << 30))


def _run(cmd, cwd, env, cap=False):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60, preexec_fn=_capped if cap else _umask)
    except subprocess.TimeoutExpired:
        return None
    return p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace"), p.returncode


def _expected(src, name, wasm):
    if wasm and os.path.exists(os.path.join(src, "expected.wasm." + name)):
        return open(os.path.join(src, "expected.wasm." + name), encoding="utf-8").read()
    f = os.path.join(src, "expected.darwin." + name)     # MAC-1: where macOS's system calls answer differently
    if sys.platform != "darwin" or not os.path.exists(f): f = os.path.join(src, "expected." + name)
    return open(f, encoding="utf-8").read() if os.path.exists(f) else ""


def one(src, d, work, elm, env, spec, want, verbose, iorun):
    """the results (one line each, ending in " ok" when it passed) of an fs case; d is the project"""
    import attach
    res = []
    if any("chmod" in op for op in spec.get("fixture", [])) and os.geteuid() == 0:
        return ["skipped ok (root ignores permission bits: run as another user)"]
    main = iorun.main_file(d)
    legs = []
    for mode, tag in (("--no-rc", "xn"), ("--rc", "xr")):
        exe, err = iorun.build_c(elm, d, env, mode, tag)
        if err: res.append(err); continue
        e = dict(os.environ, ASAN_OPTIONS=iorun.LEAKS) if mode == "--rc" else dict(os.environ)
        legs.append(("C " + mode, [exe], e, False))
    rc, out = attach.run([elm, "make", main, "--output=x.js"], d, env, limit=300)
    if rc != 0: res.append("js COMPILE-FAIL:\n%s" % out.strip()[-1500:])
    else: legs.append(("node", ["node", os.path.join(d, "x.js")], dict(os.environ), False))
    if WASM and spec.get("wasm", True) and not os.environ.get("IO_NO_WASM"):
        rc, out = attach.run([elm, "make", main, "--target=wasm", "--output=xw.wasm", "--no-rc"], d, env, limit=300)
        if rc != 0: res.append("wasm COMPILE-FAIL:\n%s" % out.strip()[-1500:])
        else: legs.append(("wasm", [WASMTIME, "run", "--dir=.", os.path.join(d, "xw.wasm")], dict(os.environ), True))
    elif not spec.get("wasm", True):
        res.append("wasm left out (%s) ok" % spec.get("wasm-note", "no reason given"))
    for i, (name, cmd, renv, wasm) in enumerate(legs):
        fx = os.path.join(work, "fx%d" % i)
        try:
            make_fixture(fx, spec.get("fixture", []))
        except OSError as ex:
            if sys.platform != "darwin" or ex.errno != errno.EILSEQ: raise
            return res + ["skipped (MAC-1: macOS refuses file names that are not UTF-8) ok"]
        r = _run(cmd, fx, renv, cap=name == "C --no-rc")
        got_tree = tree(fx)
        unlock(fx)
        if r is None: res.append("%s TIMEOUT" % name); continue
        o, e, code = r
        stats = ""
        if name == "node": e = iorun.no_dev(e)
        if name == "C --rc":
            lines = e.splitlines(True)
            stats = "".join(l for l in lines if " live " in l)
            e = "".join(l for l in lines if not (l.startswith("fic_stats") or " live " in l or l.startswith("FIC_STATS")))
        if os.environ.get("IO_BLESS") and name == "C --no-rc":     # write the goldens that are missing from this leg (review them)
            for ext, text in (("out", o), ("err", e), ("tree", got_tree)):
                f = os.path.join(src, "expected." + ext)
                if not os.path.exists(f) and (text or ext != "err"): open(f, "w", encoding="utf-8").write(text)
        bad = []
        if code != want: bad.append("exit %d (expected %d)" % (code, want))
        if o != _expected(src, "out", wasm): bad.append("STDOUT DIFFERS")
        if e != _expected(src, "err", wasm): bad.append("STDERR DIFFERS")
        if got_tree != _expected(src, "tree", wasm): bad.append("TREE DIFFERS")
        if name == "C --rc" and " live 0 " not in stats: bad.append("live objects: " + stats.strip()[-200:])
        if "runtime error" in e or "AddressSanitizer" in e or "LeakSanitizer" in e: bad.append("sanitizer report")
        if bad or verbose:
            res.append("%s %s\n--- stdout\n%s--- stderr\n%s--- tree\n%s" % (name, ", ".join(bad) or "ran", o[-3000:], e[-800:], got_tree[-2000:]))
        else:
            res.append("%s ok" % name)
    return res
