"""fscases.py -- WIN-C (docs/notes/WIN-C.md): the cases of the Windows kit for FileSystem, a closed output pipe, refused connections and the zone.

Used by loopcases.py (`add_all`). As there, each program is built by `fmn make --target=win64` and the expected output is what a Linux
build of the same C prints in the same run, here in a fixture folder made by the same list of operations (runfs.h; the keys of
firmiana-tests/io/fsrun.py and `readonly`, `hidden`, `junction`, `raw`, `deny`, `hold`), followed by the tree the program leaves (names, kinds,
sizes, FNV-1a of the bytes; no permission bits). Where Windows cannot do what Linux does, WIN gives the line that Windows must print; a
difference that is not in WIN, and a line of WIN that Linux prints too, stop the build of the kit."""
import json, os, re, shutil, stat, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
CASES = os.path.join(HERE, "cases")
sys.path[:0] = [os.path.join(TESTS, "io"), os.path.join(TESTS, "attach")]
import fsrun  # noqa: E402

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]

LINKS = [{"dir": "d"}, {"file": "d/in.txt", "text": "in"}, {"dir": "e"}]
LOCKED = "Other EBUSY %s | %s: failed (EBUSY)"
HOLD = dict([("%s locked" % n, LOCKED % (c, c)) for n, c in (("read", "readText lock"), ("write", "writeText lock"), ("append", "appendText lock"), ("remove", "removeFile lock"),
             ("rename", "rename lock"), ("rename onto", "rename n"))], **{"exists locked": "yes", "list": "lock|moved|n|share1|share2"})
BAD = ["a.", "a ", "d./x", "ab:c", "a<b", "a>b", 'a"b', "a|b", "a?b", "a*b", "tab\tx", "CON", "aux", "COM1", "lpt9"]
NAMES = {"read dir/back.txt": "b", "read mixed": "b", "exists case.TXT": "yes", "list .": "Dir|case.txt", "read the null device": "", "dots after a missing folder": "1", "left": "Dir|case.txt|t"}
for n in BAD:      # ENOENT where the file must be there, EINVAL where it would be made
    NAMES.update({"%s %s" % (op, n): code for op, code in (("read", "ENOENT"), ("write", "EINVAL"), ("append", "EINVAL"), ("mkdir", "EINVAL"), ("mkdir -p", "EINVAL"),
                                                           ("rename to", "EINVAL"), ("list", "ENOENT"), ("remove", "ENOENT"))})

# name: (folder of the case, the changed keys of its case.json, WIN, the tree on Windows when it differs: path -> bytes or None)
IO = os.path.join(TESTS, "io", "cases")
FILES = {
    "iod-bytes": (IO, {}, {}, None), "iod-text": (IO, {}, {}, None), "iod-utf8": (IO, {}, {}, None), "iod-readfile": (IO, {}, {}, None),
    "iod-nodeps": (IO, {}, {}, None), "iod-metadata-old": (IO, {}, {}, None), "iod-errors": (IO, {}, {}, None),
    "iod-dirs": (IO, {"drop": ["list/B"]}, {}, None),                                  # "b" and "B" are one name on Windows
    "iod-metadata": (IO, {"drop": ["pipe"], "keep-modes": True}, {}, None),            # no FIFO; the modes 0640 and 0750 are not there
    "iod-dirs-raw": (IO, {"fixture": [{"dir": "raw"}, {"file": "raw/a"}, {"raw": "raw", "units": [0xD800, 0x61]}, {"raw": "raw", "units": [0xDC00, 0x41]},
                                      {"file": "raw/zz"}]}, {}, None),
    "win-fs-paths": (CASES, {}, {}, None),
    "win-fs-names": (CASES, {}, NAMES, {"Dir": None, "Dir/back.txt": b"b", "case.txt": b"1", "t": b"t"}),
    "win-fs-hold": (CASES, {"fixture": [{"file": n, "text": n} for n in ("lock", "share1", "share2", "share3")] + [{"hold": "lock", "how": "alone"}]
                            + [{"hold": n, "how": "share"} for n in ("share1", "share2", "share3")]},
                    HOLD, {"lock": b"lock", "moved": b"share3", "n": b"n", "share1": b"m", "share2": None}),
    "win-fs-readonly": (CASES, {"fixture": [{"file": n, "text": n} for n in ("ro", "ro2", "rw", ".hidden")] + [{"dir": "dir"}, {"readonly": "ro"}, {"readonly": "ro2"}, {"hidden": ".hidden"}]}, {}, None),
    "win-fs-junction": (CASES, {"fixture": LINKS + [{"junction": "ld", "to": "d"}]}, {}, None),
    "win-fs-links": (CASES, {"fixture": LINKS + [{"file": "f.txt", "text": "file"}, {"symlink": "ld", "to": "d"}, {"symlink": "lf", "to": "f.txt"}, {"symlink": "dead", "to": "nowhere"},
                                                 {"symlink": "loop1", "to": "loop2"}, {"symlink": "loop2", "to": "loop1"}]}, {}, None),
    "win-fs-times": (CASES, {"fixture": [{"file": "t%d" % (i + 1)} for i in range(7)] + [{"dir": "d1"}]
                             + [{"mtime": "t%d" % (i + 1) if i < 7 else "d1", "100ns": t} for i, t in
                                enumerate([17000000001230000, 17000000001239999, 17000000001229999, 0, -1, -15000001, 41024448000005000, 16000000009999999])]}, {}, None),
}
# where Wine 11.23 is not Windows: a rename that changes only upper and lower case does nothing; a file that is open cannot be replaced
# (FILE_RENAME_POSIX_SEMANTICS); a file renamed onto a symbolic link cannot be opened then; in a folder without the right to write,
# making a file fails with "not found" and removing one succeeds (the file stays);
# a right that was taken away does not come back. name: (WIN, tree or None)
DENIED = "PermissionDenied EACCES rename m | rename m: permission denied (EACCES)"
WINE = {
    "iod-errors": ({"write in read-only dir": "NotFound ENOENT writeText ro/new.txt | writeText ro/new.txt: not found (ENOENT)", "remove in read-only dir": "done"},
                   {"d": None, "file.txt": b"f", "full": None, "full/x": b"x", "ro": None, "ro/keep.txt": b"k", "secret.txt": "file unreadable"}),
    "win-fs-names": (dict(NAMES, **{"list .": "Case.txt|dir", "left": "Case.txt|dir|t"}), {"dir": None, "dir/back.txt": b"b", "Case.txt": b"1", "t": b"t"}),
    "win-fs-hold": (dict(HOLD, **{"rename onto shared": DENIED, "read the new one": "newer", "list": "lock|m|moved|n|share1|share2"}),
                    {"lock": b"lock", "moved": b"share3", "n": b"n", "m": b"m", "share1": b"newer", "share2": None}),
    "win-fs-links": ({}, {"d": None, "d/in.txt": b"in", "e": None, "f.txt": b"changed", "d/new.txt": b"n", "lf2": "file unreadable", "loop2": "link"}),
}
WINE_SKIPS = ["iod-dirs-raw"]      # Wine cannot make a name with half a surrogate pair
PIPES = [("win-pipe-out", "win-pipe", {"MODE": "out"}, "out 3000", 141), ("win-pipe-err", "win-pipe", {"MODE": "err"}, "err 3000", 141),
         ("win-pipe-end", "win-pipe", {"MODE": "end"}, "out 7", 141), ("win-pipe-unused", "win-pipe", {"MODE": "quiet"}, "out 7", 3),
         ("win-pipe-worker", "win-pipe-worker", {}, "out 3000", 141)]
WINTER, SUMMER = "1700000000000", "1720000000000"
ZONES = [("Europe/Berlin", WINTER), ("Europe/Berlin", SUMMER), ("America/New_York", SUMMER), ("Asia/Kolkata", WINTER), ("Australia/Lord_Howe", WINTER), (":America/New_York", WINTER)]
FULL = "write 8 MB: Other ENOSPC writeText big | writeText big: failed (ENOSPC)\nremove it: done\nfill: ENOSPC\nappend 8 MB: Other ENOSPC appendText a | appendText a: failed (ENOSPC)\n"
# what kit.py --wine runs in a second pass (Wine has no icu.dll, and the disk must be made)
ZONE_CASES = ["win-zone-%d" % (i + 1) for i in range(len(ZONES))] + ["win-zone-local"]
NAMES_ALL = list(FILES) + ["win-fs-full"] + [p[0] for p in PIPES] + ZONE_CASES + ["win-zone-noicu", "win-refused", "win-refused-old"]


def ops_of(spec, change):
    ops = change.get("fixture", spec.get("fixture", []))
    name = lambda op: next((op[k] for k in ("file", "dir", "symlink", "fifo", "chmod", "mtime") if k in op), None)
    out = []
    for op in ops:
        if name(op) in change.get("drop", []):
            continue
        if "chmod" in op:
            if change.get("keep-modes"): continue
            op = {"deny": op["chmod"], "what": {"000": "read", "555": "write"}[op["mode"]]}
        if "mtime" in op and "ms" in op: op = {"mtime": op["mtime"], "100ns": op["ms"] * 10000}
        out.append(op)
    return out


def on_linux(root, ops):
    """the fixture; the modes last"""
    fsrun.make_fixture(root, [])
    late = []
    for op in ops:
        p = os.path.join(root, next(str(op[k]) for k in ("file", "dir", "symlink", "junction", "raw", "mtime", "deny", "readonly", "hidden", "hold") if k in op))
        if "file" in op or "dir" in op or "symlink" in op: make(p, op)
        elif "junction" in op: os.symlink(op["to"], p)
        elif "raw" in op: open(os.path.join(p.encode(), {0xD800: b"\xff", 0xDC00: b"\xe2\x82"}[op["units"][0]] + bytes(op["units"][1:])), "wb").close()
        elif "mtime" in op: os.utime(p, ns=(0, op["100ns"] * 100))
        elif "deny" in op: late.append((p, 0 if op["what"] == "read" else 0o555))
        elif "readonly" in op: late.append((p, 0o444))
    for p, m in late: os.chmod(p, m)


def make(p, op):
    if "dir" in op: os.makedirs(p, exist_ok=True)
    elif "symlink" in op: os.symlink(op["to"], p)
    else:
        with open(p, "wb") as f: f.write(content(op))


def content(op):
    return bytes.fromhex(op["hex"]) if "hex" in op else op.get("text", "").encode()


def lines_for_windows(ops):
    out = ["fixture"]
    late = []
    for op in ops:
        if "dir" in op: out.append("dir " + op["dir"])
        elif "file" in op: out.append("file %s|%s" % (op["file"], content(op).hex()))
        elif "symlink" in op: out.append("link %s|%s" % (op["symlink"], op["to"]))
        elif "junction" in op: out.append("junction %s|%s" % (op["junction"], op["to"]))
        elif "raw" in op: out.append("raw %s|%s" % (op["raw"], ",".join("U+%04X" % u for u in op["units"])))
        elif "mtime" in op: late.insert(0, "mtime %s|%d" % (op["mtime"], op["100ns"]))
        elif "readonly" in op: late.append("readonly " + op["readonly"])
        elif "hidden" in op: late.append("hidden " + op["hidden"])
        elif "deny" in op: late.append("deny %s|%s" % (op["deny"], op["what"]))
        elif "hold" in op: late.append("hold %s|%s" % (op["hold"], op["how"]))
    return out + late


def fnv(data):
    h = 14695981039346656037
    for b in data: h = (h ^ b) * 1099511628211 % (1 << 64)
    return h


def entry(path, data):
    if isinstance(data, str): return "%s %s" % (path, data)
    return "%s dir" % path if data is None else "%s file %d %016x" % (path, len(data), fnv(data))


def tree(root):
    """the lines of runfs.h's fx_tree"""
    out = []
    for dp, dirs, files in os.walk(os.fsencode(root)):
        for n in dirs + files:
            full = os.path.join(dp, n)
            rel = os.path.relpath(full, os.fsencode(root)).decode("utf-8", "replace")
            st = os.lstat(full)
            if stat.S_ISLNK(st.st_mode): out.append("%s link" % rel)
            else: out.append(entry(rel, None if stat.S_ISDIR(st.st_mode) else open(full, "rb").read()))
    return sorted(out, key=lambda l: l.encode())


def unlock(root, ops):
    for op in ops:
        for k in ("deny", "readonly"):
            p = os.path.join(root, str(op.get(k)))
            if k in op and os.path.exists(p): os.chmod(p, 0o755 if os.path.isdir(p) else 0o644)


def for_windows(name, text, win):
    """the output Windows must give: the lines `label: value` of WIN replaced"""
    out, used = [], set()
    for l in text.split("\n"):
        label = next((k for k in sorted(win, key=len, reverse=True) if l.startswith(k + ": ")), None)
        if label is not None:
            new = "%s: %s" % (label, win[label])
            if label in used: sys.exit("%s: the label %r is there twice" % (name, label))
            used.add(label)
            l = new
        out.append(l)
    if used != set(win): sys.exit("%s: no line for %r" % (name, sorted(set(win) - used)))
    return "\n".join(out)


def add_all(kit, work, want, program, one, mingw, register):
    """program(name, case folder, spec, flags of the C compiler) -> (exe, Linux executable); one: loopcases' case with a C shim"""
    def put(name, built, lines, expected, code, limit=120):
        target = os.path.join(kit, "exe", os.path.basename(built[0]))
        if not os.path.exists(target): shutil.copy(built[0], target)
        open(os.path.join(kit, "cases", name + ".txt"), "wb").write(("\n".join(["exe exe\\" + os.path.basename(built[0]), "timeout %d" % limit] + lines) + "\n").encode())
        open(os.path.join(kit, "expected", name + ".out"), "wb").write(expected)
        register(name, code)

    def linux(name, cmd, env=None, cwd=None, code=0, **kw):
        p = subprocess.run(CAP + cmd, env=dict(os.environ, **(env or {})), cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, **kw)
        if p.returncode != code: sys.exit("%s on Linux: exit %d, expected %d\n%s" % (name, p.returncode, code, p.stdout[-800:]))
        return p.stdout

    for name, (where, change, win, wintree) in FILES.items():
        if not want(name): continue
        src = os.path.join(where, name)
        spec = json.load(open(src + "/case.json")) if os.path.exists(src + "/case.json") else {}
        built = program(name, src, spec)
        ops = ops_of(spec, change)
        fx = os.path.join(work, "fx_" + name)
        on_linux(fx, ops)
        out = linux(name, [built[1]], cwd=fx, code=spec.get("exit", 0), preexec_fn=lambda: os.umask(0o022)).decode("utf-8", "replace")
        unlock(fx, ops)
        def expected(win, wintree):
            t = tree(fx) if wintree is None else sorted((entry(p, d) for p, d in wintree.items()), key=lambda l: l.encode())
            return (for_windows(name, out, win) + "---- tree\n" + "".join(l + "\n" for l in t)).encode()
        put(name, built, lines_for_windows(ops), expected(win, wintree), spec.get("exit", 0))
        if name in WINE: open(os.path.join(kit, "expected", name + ".wine.out"), "wb").write(expected(*WINE[name]))

    if want("win-fs-full"):
        built = program("win-fs-full", os.path.join(CASES, "win-fs-full"), {})
        small = os.path.join(work, "small")
        os.makedirs(small, exist_ok=True)
        if subprocess.run(["unshare", "-rm", "true"], capture_output=True).returncode == 0:
            got = linux("win-fs-full", on_small_disk(small, [built[1]])).decode()
            if got != FULL: sys.exit("win-fs-full on Linux:\n" + got)
        put("win-fs-full", built, ["need smalldisk"], FULL.encode(), 0)

    pipes = {}
    for name, case, env, reader, code in PIPES:
        if not want(name): continue
        if case not in pipes: pipes[case] = program(case, os.path.join(CASES, case), {})
        n, err = int(reader.split()[1]), reader.startswith("err")
        p = subprocess.Popen(CAP + [pipes[case][1]], env=dict(os.environ, **env), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL if err else subprocess.PIPE, stderr=subprocess.PIPE if err else None)
        f = p.stderr if err else p.stdout
        data = f.read(n)
        f.close()
        got = p.wait(60)
        if (141 if got == -13 else got) != code: sys.exit("%s on Linux: exit %d, expected %d" % (name, got, code))       # -13: SIGPIPE, 141 in a shell
        put(name, pipes[case], ["env %s=%s" % kv for kv in env.items()] + ["reader " + reader], data, code, 60)

    zones = [n for n in ZONE_CASES + ["win-zone-noicu"] if want(n)]
    if zones:
        src = os.path.join(CASES, "win-zone")
        built = program("win-zone", src, json.load(open(src + "/case.json")))
        for i, (tz, at) in enumerate(ZONES):
            if "win-zone-%d" % (i + 1) in zones:
                env = {"TZ": tz, "FMN_TIME": at}
                put("win-zone-%d" % (i + 1), built, ["need icu"] + ["env %s=%s" % kv for kv in env.items()], linux("win-zone", [built[1]], env), 0)
        if "win-zone-local" in zones: put("win-zone-local", built, [], b"ok\n", 0)
        if "win-zone-noicu" in zones: put("win-zone-noicu", built, ["need noicu", "env TZ=Europe/Berlin", "env FMN_TIME=" + WINTER], b"zone Europe/Berlin 0\n", 0)

    shim = [os.path.join(CASES, "win-refused", "shim.c")]
    if want("win-refused"): one("win-refused", os.path.join(CASES, "win-refused"), shim)
    if want("win-refused-old"): one("win-refused-old", os.path.join(CASES, "win-refused"), shim, None, mingw + " -DFMN_WIN_OLD_POLL")


def on_small_disk(folder, cmd):
    """cmd with a disk of 2 MB at folder, which is its working directory too (a user namespace: no rights are needed)"""
    return ["unshare", "-rm", "sh", "-c", 'mount -t tmpfs -o size=2m none "$0" && cd "$0" && exec "$@"', folder] + cmd
