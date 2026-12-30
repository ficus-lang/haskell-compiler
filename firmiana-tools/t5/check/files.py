#!/usr/bin/env python3
"""files.py WANT MAIN WORK -- check/file for check.py: the Haskell program WANT and the translated program MAIN (Kernel.IO
with its C, and File) run one after the other in the same fresh directory, with the same environment; stdout, stderr, the
exit code and the files that are left must be equal. Then large files, and two programs at one lock."""
import hashlib, os, re, shutil, stat, subprocess, sys

import kernels

# the modules of the compiler that File.hs needs
FILES = ["builder/src/File.hs", "builder/src/Firmiana/JsonMode.hs", "builder/src/Firmiana/ReportTo.hs"] + ["src/utils/%s.hs" % m for m in ("Array", "Buffer", "Bytes", "Bytes/Cursor", "Bytes/Decode", "Bytes/Encode", "Crash", "Literals", "String")] + ["src/sequential/ThreadSafe/Writes.hs"]
PACKAGES = ["ghc-prim", "filelock", "filepath", "containers", "bytestring", "directory", "process", "time", "template-haskell"]
LARGE = 64 << 20
RUNS = [["read"], ["write"], ["full"], ["directories"], ["paths"], ["program"], ["processes"], ["module"], ["gone"], ["streams"],
        ["uncaught", "missing"], ["uncaught", "bad.txt"], ["uncaught", "hi.txt"], ["line"], ["other", "naïve λ", ""]]
INPUT = {"line": ["one λ\ntwo\n", "one\ntwo", "one", "", "\n\n"]}


def write(path, content, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f: f.write(content)
    if mode is not None: os.chmod(path, mode)


def tree(t):
    """the directory that both programs start with"""
    w = lambda name, content=b"", mode=None: write(os.path.join(t, name), content, mode)
    w("hi.txt", "hi λ\r\nthere\n".encode()); w("empty"); w("bad.txt", b"abc\xff\xfe def"); w("cut.txt", b"abc\xe2\x82")
    w("surrogate.txt", b"a\xed\xa0\x80b"); w("secret", b"secret", 0); w("naïve λ.txt", b"naive"); w("日本語/ファイル.txt", b"file")
    w("dir/sub/x", b"x"); w("dir/Both.elm"); w("dir/Both.fmn"); w("dir/One.fmn"); w("log", b"old"); w("dated", b"dated")
    os.utime(os.path.join(t, "dated"), ns=(1700000000123456789, 1700000000123456789))
    script = b'#!/bin/sh\necho tool; for a in "$@"; do echo "<$a>"; done\nexit 5\n'
    w("tool", script, 0o755); w("bin/bintool", script, 0o755); w("bin/plain", script, 0o644); w("home/x")
    for name, to in [("link", "hi.txt"), ("dangling", "nowhere"), ("link-dir", "dir"), ("loop", "loop"), ("chain", "link-dir/sub")]: os.symlink(to, os.path.join(t, name))
    w("closed/x", b"x"); w("locked/x", b"x")
    os.chmod(os.path.join(t, "closed"), 0); os.chmod(os.path.join(t, "locked"), 0o555)


def opened(t):
    """every directory below t readable and writable again"""
    if not os.path.isdir(t) or os.path.islink(t): return
    os.chmod(t, 0o755)
    for e in os.scandir(t):
        if e.is_dir(follow_symlinks=False): opened(e.path)


def left(t):
    """what is in the tree: kind, mode, size and content, random names without their number"""
    found = []
    def walk(d):
        for e in sorted(os.scandir(d), key=lambda e: e.name):
            s = e.stat(follow_symlinks=False); name = re.sub(r"[0-9]+-[0-9]+", "N-N", os.path.relpath(e.path, t))
            if stat.S_ISLNK(s.st_mode): found.append((name, "link", os.readlink(e.path)))
            elif stat.S_ISDIR(s.st_mode):
                found.append((name, "directory", oct(s.st_mode & 0o777)))
                os.chmod(e.path, 0o755); walk(e.path)
            else:
                os.chmod(e.path, 0o600)
                found.append((name, oct(s.st_mode & 0o777), hashlib.sha256(open(e.path, "rb").read()).hexdigest()[:16], s.st_size))
    walk(t)
    return found


def environment(t):
    e = {k: v for k, v in os.environ.items() if not k.startswith(("T5_", "LC_", "GHC"))}
    return dict(e, LC_ALL="C.UTF-8", HOME=os.path.join(t, "home"), TMPDIR="/tmp", T5_SET="set", T5_EMPTY="", T5_TEXT="λ x=y\n")


def fresh(t):
    opened(t); shutil.rmtree(t, ignore_errors=True); os.makedirs(t); tree(t)


def one(program, args, t, given):
    fresh(t)
    p = subprocess.Popen([program] + args, cwd=t, env=environment(t), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try: out, err = p.communicate(given.encode(), timeout=60)
    except subprocess.TimeoutExpired:
        p.kill(); out, err = p.communicate(); err += b"TIMEOUT"
    text = lambda b: b.decode("utf-8", "backslashreplace")
    err = re.split(r"\n+HasCallStack backtrace", re.sub(r"^\S*(want|main): ", "PROGRAM: ", text(err), flags=re.M))[0].rstrip("\n")
    return text(out), err, p.returncode, left(t)


def compare(say, want, main, work):
    t = os.path.join(work, "tree"); bad, lines = 0, 0
    for args in RUNS:
        for given in INPUT.get(args[0], [""]):
            a, b = one(want, args, t, given), one(main, args, t, given)
            lines += a[0].count("\n") + 1
            if a == b: continue
            bad += 1
            print("  %s %r: exit %s and %s" % (" ".join(args), given, a[2], b[2]))
            where = ""
            for x, y in zip((a[0] + "\n" + a[1]).split("\n") + [""] * 9, (b[0] + "\n" + b[1]).split("\n") + [""] * 9):
                if x.startswith("---"): where = x
                if x != y: print("    %s\n      haskell %s\n      fmn   %s" % (where, x[:300], y[:300]))
            for x in sorted(set(a[3]) ^ set(b[3])): print("    left by %s: %s" % ("haskell" if x in a[3] else "firmiana", x))
    say(not bad, "File program: output, exit code and files as in Haskell (%d runs, %d lines)" % (sum(len(INPUT.get(r[0], [""])) for r in RUNS), lines))
    large(say, want, main, t); lock(say, want, main, t)
    opened(t); shutil.rmtree(t, ignore_errors=True)


def check(say, run, t5, compiler, env, work):
    """`env`: with kernels.home"""
    kernels.table(say, run, t5, compiler, env, work)
    files = dict({f: f for f in FILES}, **{os.path.join(kernels.HERE, "file", "Main.hs"): "compiler/src/Main.hs"})
    both = kernels.program(say, run, t5, compiler, env, work, "file", files, PACKAGES, ["Main"])
    if both: compare(say, both[0], both[1], os.path.join(work, "file"))


def large(say, want, main, t):
    fresh(t)
    block = hashlib.sha512(b"t5").digest() * 1024
    with open(os.path.join(t, "large"), "wb") as f:
        for i in range(LARGE // len(block)): f.write(i.to_bytes(8, "little") + block[8:])
        f.write(b"end")
    with open(os.path.join(t, "text"), "w", encoding="utf-8") as f:
        for i in range(LARGE // 64): f.write("line %07d λ 日本語\r\n" % i)
    digest = lambda n: hashlib.sha256(open(os.path.join(t, n), "rb").read()).hexdigest()
    go = lambda p, *args: subprocess.run([p] + list(args), cwd=t, env=environment(t), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
    ok = go(main, "copy", "large", "large2").returncode == 0 and digest("large") == digest("large2")
    ok = go(main, "copyText", "text", "text2").returncode == 0 and digest("text") == digest("text2") and ok
    ok = go(main, "size", "large").stdout == go(want, "size", "large").stdout and ok
    say(ok, "large files: %d MB of bytes and %d MB of text copied without a change" % (LARGE >> 20, os.path.getsize(os.path.join(t, "text")) >> 20))


def lock(say, want, main, t):
    fresh(t)
    rounds = "x" * 12; names = [(main, "f1"), (want, "h1"), (main, "f2"), (want, "h2")]
    ps = [subprocess.Popen([p, "lock", "LOCK", n, rounds], cwd=t, env=environment(t), stdout=subprocess.PIPE, stderr=subprocess.STDOUT) for p, n in names]
    said = [p.communicate(timeout=120)[0] for p in ps]
    log = open(os.path.join(t, "LOCK.log")).read().split("\n")[:-1]
    pairs = [(a.split(), b.split()) for a, b in zip(log[::2], log[1::2])]
    ok = not any(said) and not any(p.returncode for p in ps) and len(log) == 2 * len(names) * len(rounds) and all(a[0] == "in" and b[0] == "out" and a[1] == b[1] for a, b in pairs)
    turns = sum(a[0][1] != b[0][1] for a, b in zip(pairs, pairs[1:]))
    say(ok and turns > 1, "one lock: 2 Firmiana and 2 Haskell programs, %d times each, never two inside (%d changes of the holder)" % (len(rounds), turns))
    if not ok: print("  ", said, log[:20])


if __name__ == "__main__":
    failed = []
    def say(ok, text):
        print(("ok    " if ok else "FAIL  ") + text)
        if not ok: failed.append(text)
    compare(say, os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3]))
    sys.exit(bool(failed))
