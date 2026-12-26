#!/usr/bin/env python3
"""gatecache.py -- content-keyed cache of PASSING gate cases (GATES-speed, docs/GATES-SPEED.md). Standard library only.

A harness compiles a case with the Firmiana compiler as before, then asks the cache before the C compile and the run:
the key is a hash of everything the verdict depends on after the compile:
  the generated output (C, JS, or the C the wasm target compiles), the files it includes with "...", the harness and the
  expected file, the build flags, the mode (--rc, --san, wasm, ...), and the toolchain (first line of --version of each
  tool used, with its absolute path).
Only passes are stored; on a hit the harness skips the C compile and the run and counts the case as passing.
Cases whose sources use the real clock, host randomness or a delay (uses_host_state) are never cached; a case.json
"nocache": true or "flaky": true also turns it off for that case.

  store   $GATECACHE_DIR, else <workspace>/results/gatecache   (outside the repository)
  off     GATES_NOCACHE=1
  trace   GATECACHE_TRACE=FILE appends "HIT|MISS kind [name]" per lookup

Library use (see attach/attach.py):
  k = gatecache.key("attach-c", [("c", x_c_path), ...])   # None when the cache is off
  if gatecache.hit(k): ...skip...  else: ...run...; if passed: gatecache.put(k)

wasm: the compiler calls $WASI_SDK_PATH/bin/clang, so wasi_shim() makes a shim SDK directory whose bin/clang is this file
(`gatecache.py wasi-clang REAL ARGS`): with GATECACHE_EXTRA set (the harness part of the key) it keys the link of the
program; on a hit it writes an empty output and OUT.gatehit, on a miss it runs the real clang and writes OUT.gatekey.
Without GATECACHE_EXTRA, or for a -c compile (an FFI shim object), it only runs the real clang.

CLI (also through gatecache.sh): stats | clear (keeps refs/) | versions TOOL...
"""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile, threading, time

FORMAT = "gatecache-1"        # bump when the key layout changes: every old entry misses
HERE = os.path.dirname(os.path.abspath(__file__))


def root():
    d = os.environ.get("GATECACHE_DIR")
    if d: return d
    # firmiana-tests/ -> the repository (or worktree) -> the workspace that holds it
    return os.path.join(os.path.dirname(os.path.dirname(HERE)), "results", "gatecache")


def enabled():
    return not os.environ.get("GATES_NOCACHE")


_lock = threading.Lock()
_labels = {}           # key -> "kind label" for GATECACHE_TRACE
_versions = {}
_files = {}


def tool_version(tool):
    """'<absolute path>: <first line of --version>' (memoized); 'absent' when the tool is not found"""
    with _lock:
        if tool in _versions: return _versions[tool]
    path = shutil.which(tool) if not os.path.isabs(tool) else (tool if os.path.exists(tool) else None)
    if path is None: v = tool + ": absent"
    else:
        try:
            p = subprocess.run([path, "--version"], capture_output=True, text=True, errors="replace", timeout=60)
            first = (p.stdout or p.stderr).strip().splitlines()
            v = "%s: %s" % (os.path.realpath(path), first[0] if first else "?")
        except (OSError, subprocess.TimeoutExpired) as e:
            v = "%s: no version (%s)" % (path, e)
    with _lock: _versions[tool] = v
    return v


def file_digest(path):
    """sha256 of the file's bytes (memoized on path, size and mtime)"""
    st = os.stat(path)
    k = (os.path.realpath(path), st.st_size, st.st_mtime_ns)
    with _lock:
        if k in _files: return _files[k]
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""): h.update(chunk)
    d = h.hexdigest()
    with _lock: _files[k] = d
    return d


INCLUDE = re.compile(rb'^\s*#\s*include\s*"([^"]+)"', re.M)


def c_includes(cfile, incdirs=()):
    """the files a C file includes with "..." (recursively), resolved like the compiler: the including file's directory,
    then the -I directories; a name that is not found is listed as missing (it changes the key if it appears later)"""
    seen, out, todo = set(), [], [os.path.abspath(cfile)]
    while todo:
        f = todo.pop()
        try: text = open(f, "rb").read()
        except OSError: continue
        for m in INCLUDE.finditer(text):
            name = m.group(1).decode("utf-8", "replace")
            for d in [os.path.dirname(f)] + list(incdirs):
                p = os.path.abspath(os.path.join(d, name))
                if os.path.isfile(p): break
            else: p = None
            tag = p or ("missing:" + name)
            if tag in seen: continue
            seen.add(tag); out.append(tag)
            if p: todo.append(p)
    return out


def key(kind, parts):
    """the cache key of one check, or None when the cache is off. parts: (label, value) pairs; value is
    ("file", path) -> the file's bytes; ("cfile", path, incdirs) -> the file and every "..." include it reaches;
    ("tool", name) -> tool_version; ("text", s) / any other value -> its repr"""
    if not enabled(): return None
    h = hashlib.sha256()
    def add(label, s):
        b = s.encode("utf-8", "surrogateescape") if isinstance(s, str) else s
        h.update(label.encode() + b"\0" + str(len(b)).encode() + b"\0" + b)
    add("format", FORMAT); add("kind", kind)
    tag = kind
    for label, v in parts:
        if label in ("name", "case") and isinstance(v, str): tag += " " + v
        if isinstance(v, tuple) and v and v[0] == "file":
            add(label, file_digest(v[1]))
        elif isinstance(v, tuple) and v and v[0] == "cfile":
            add(label, file_digest(v[1]))
            for inc in c_includes(v[1], v[2] if len(v) > 2 else ()):
                add(label + " include", inc if inc.startswith("missing:") else file_digest(inc))
        elif isinstance(v, tuple) and v and v[0] == "tool":
            add(label, tool_version(v[1]))
        else:
            add(label, v if isinstance(v, (str, bytes)) else repr(v))
    k = h.hexdigest()
    with _lock: _labels[k] = tag
    return k


def _path(k):
    return os.path.join(root(), k[:2], k)


def hit(k):
    """the stored entry (a dict) of a pass, or None (also when k is None)"""
    if not k: return None
    try:
        with open(_path(k), encoding="utf-8") as f: e = json.load(f)
    except (OSError, ValueError):
        e = None
    trace = os.environ.get("GATECACHE_TRACE")      # one line per lookup: HIT|MISS kind [name]  (for tests; no harness output changes)
    if trace:
        with _lock, open(trace, "a") as f: f.write("%s %s\n" % ("HIT" if e else "MISS", _labels.get(k, "?")))
    return e


def put(k, **meta):
    """record a pass under k (atomic: write and rename)"""
    if not k: return
    p = _path(k); os.makedirs(os.path.dirname(p), exist_ok=True)
    meta["time"] = int(time.time())
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(p), prefix=".tmp-")
    with os.fdopen(fd, "w", encoding="utf-8") as f: json.dump(meta, f)
    os.replace(tmp, p)


HOST_STATE = re.compile(r"\b(Time\.(now|every|here|getZoneName)|Random\.(generate|independentSeed)|Process\.sleep|Clock\.\w+|Browser\.Events\.onAnimationFrame\w*)\b")


def uses_host_state(*dirs):
    """True when a .elm/.fmn source under the directories uses the real clock, host randomness or a delay, or the
    case.json in one of them says "nocache" or "flaky": such a case is never cached"""
    for d in dirs:
        cj = os.path.join(d, "case.json")
        if os.path.exists(cj):
            try:
                meta = json.load(open(cj, encoding="utf-8"))
                if meta.get("nocache") or meta.get("flaky"): return True
            except ValueError: return True
        for base, subs, files in os.walk(d):
            subs[:] = [s for s in subs if s != "elm-stuff"]
            for f in files:
                if f.endswith((".elm", ".fmn")):
                    try:
                        if HOST_STATE.search(open(os.path.join(base, f), encoding="utf-8", errors="replace").read()): return True
                    except OSError: return True
    return False


class Counter:
    """thread-safe count of cases that were passed by the cache alone"""
    def __init__(self): self.n = 0; self._l = threading.Lock()
    def add(self, k=1):
        with self._l: self.n += k
    def suffix(self): return " (%d cached)" % self.n


# --- wasm: the shim SDK -------------------------------------------------------------------------------------------------

def wasi_shim(real_sdk):
    """a directory that looks like the wasi-sdk at real_sdk (VERSION, share/) but whose bin/clang is the caching shim;
    None when the cache is off or real_sdk is not usable"""
    if not enabled() or not real_sdk: return None
    real_sdk = os.path.realpath(real_sdk)
    clang = os.path.join(real_sdk, "bin", "clang")
    if not (os.path.isfile(os.path.join(real_sdk, "VERSION")) and os.path.isfile(clang)): return None
    me = os.path.abspath(__file__)
    d = os.path.join(root(), "shim-" + hashlib.sha256((real_sdk + "\0" + me).encode()).hexdigest()[:16])
    script = "#!/bin/sh\nexec %s %s wasi-clang %s \"$@\"\n" % (sys.executable, me, clang)
    if os.path.isfile(os.path.join(d, "bin", "clang")) and open(os.path.join(d, "bin", "clang")).read() == script: return d
    os.makedirs(root(), exist_ok=True)
    tmp = tempfile.mkdtemp(dir=root(), prefix=".shim-")
    shutil.copy(os.path.join(real_sdk, "VERSION"), tmp)
    os.symlink(os.path.join(real_sdk, "share"), os.path.join(tmp, "share"))
    os.makedirs(os.path.join(tmp, "bin"))
    with open(os.path.join(tmp, "bin", "clang"), "w") as f: f.write(script)
    os.chmod(os.path.join(tmp, "bin", "clang"), 0o755)
    try: os.rename(tmp, d)
    except OSError: shutil.rmtree(tmp, ignore_errors=True)     # another process made it first
    return d


def wasi_clang(real, args):
    extra = os.environ.get("GATECACHE_EXTRA")
    if not extra or "-c" in args or "-o" not in args or not enabled():
        os.execv(real, [real] + args)
    out = args[args.index("-o") + 1]
    parts = [("extra", extra), ("clang", ("tool", real))]
    for i, a in enumerate(args):
        if i > 0 and args[i - 1] == "-o": parts.append(("arg", "-o"))
        elif a.endswith((".c", ".o", ".a")) and os.path.isfile(a):
            parts.append(("input", ("cfile", a) if a.endswith(".c") else ("file", a)))
        elif a.startswith("--sysroot="): parts.append(("arg", "--sysroot"))      # the shim path; the SDK is in the clang version
        else: parts.append(("arg", a))
    k = key("wasi-link", parts)
    for f in (out + ".gatehit", out + ".gatekey"):
        try: os.remove(f)
        except OSError: pass
    if hit(k):
        open(out, "wb").close()
        with open(out + ".gatehit", "w") as f: f.write(k)
        return 0
    rc = subprocess.call([real] + args)
    if rc == 0:
        with open(out + ".gatekey", "w") as f: f.write(k)
    return rc


def main(argv):
    if len(argv) >= 3 and argv[1] == "wasi-clang":
        return wasi_clang(argv[2], argv[3:])
    if len(argv) >= 2 and argv[1] == "stats":
        n = size = 0
        r = root()
        if os.path.isdir(r):
            for base, subs, files in os.walk(r):
                subs[:] = [s for s in subs if not s.startswith("shim-") and not (base == r and s == "refs")]
                for f in files: n += 1; size += os.path.getsize(os.path.join(base, f))
        print("gatecache: %s: %d entries, %d KB%s" % (r, n, size // 1024, "" if enabled() else " (off: GATES_NOCACHE)")); return 0
    if len(argv) >= 2 and argv[1] == "clear":
        r = root()     # GATES-speed2: refs/ (idref.py's merge base builds) is kept
        for e in os.listdir(r) if os.path.isdir(r) else []:
            if e != "refs": shutil.rmtree(os.path.join(r, e), ignore_errors=True)
        print("gatecache: cleared " + r + " (refs/ kept)"); return 0
    if len(argv) >= 2 and argv[1] == "versions":
        for t in argv[2:]: print(tool_version(t))
        return 0
    print("usage: gatecache.py stats | clear | versions TOOL... | wasi-clang REAL ARGS", file=sys.stderr); return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
