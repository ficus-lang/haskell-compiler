"""manifest.py -- the FFI-a2 cases (FFI-D8 as decided): the "firmiana" object of elm.json / firmiana.json, its "c-ffi" settings,
the link of `fmn make --output=NAME` and `fmn run`, `<c>.ffi.json`, the round trip of `fmn install`, and the GMP trial
on gcc and tcc.  Used by run.py (`--only man-...`); standard library only.

Each case builds a project in a fresh directory: src/Main.(fmn|elm) from fixture/man, the manifest(s) the case names, and
c/ with the shims of fixture/man. Paths in "c-ffi" are relative to the project; $RT is the runtime directory (fmn_ffi.h).
"""
import hashlib, json, math, os, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
MAN = os.path.join(HERE, "fixture", "man")
RT = os.path.abspath(os.path.join(HERE, "..", "..", "runtime"))

SCALE = {"c-ffi": {"sources": ["c/shim.c"], "include-dirs": [RT], "cflags": ["-DSHIM_FACTOR=2"]}}
GMP = {"c-ffi": {"sources": ["c/gmp_shim.c"], "include-dirs": [RT], "pkg-config": ["gmp"]}}
GMP_OUT = "\n".join(str(math.factorial(n)) for n in (0, 5, 30, 52)) + ": ()\n"

# id -> (main module, manifests {name: firmiana object or None}, what to do)
CASES = {
    "man-elm-json":     ("Scale.fmn", {"elm.json": SCALE}, "exe"),
    "man-firmiana-json":   ("Scale.fmn", {"firmiana.json": SCALE}, "run"),
    "man-both":         ("Scale.fmn", {"elm.json": SCALE, "firmiana.json": SCALE}, "err:TWO PROJECT FILES"),
    "man-dep-c":        ("Scale.fmn", {"elm.json": SCALE}, "dep-c"),
    "man-missing":      ("Scale.fmn", {"elm.json": {"c-ffi": {"sources": ["c/nope.c"]}}}, "err:MISSING C SOURCE"),
    "man-bad-field":    ("Scale.fmn", {"elm.json": {"c-ffi": {"include_dirs": ["c"]}}}, "err:UNKNOWN C-FFI FIELD"),
    "man-bad-firmiana":    ("Scale.fmn", {"elm.json": 3}, "err:EXPECTING OBJECT"),
    "man-roundtrip":    ("Plain.elm", {"elm.json": None}, "roundtrip"),
    "man-ffi-json":     ("Gmp.fmn", {"elm.json": GMP}, "ffi-json"),
    "man-plain":        ("Plain.elm", {"elm.json": {"indent": 4}}, "plain"),
    "man-elm0193":      ("Plain.elm", {"elm.json": SCALE}, "elm0193"),
    "man-gmp-gcc":      ("Gmp.fmn", {"elm.json": GMP}, "gmp:gcc"),
    "man-gmp-tcc":      ("Gmp.fmn", {"elm.json": GMP}, "gmp:tcc"),
    "man-gmp-mixed":    ("Gmp.fmn", {"elm.json": GMP}, "gmp-mixed"),
}

# the round trip's manifest: a "firmiana" object in its own layout (not Elm's), with keys Firmiana does not know yet
ROUNDTRIP_FIRMIANA = '{ "indent": 4,\n      "c-ffi" : {"sources":[], "cflags": ["-DX=\\"}\\""]},\n  "zz": [1, {"a": "]"}] }'


def manifest_text(base, firmiana):
    if firmiana is None:
        return json.dumps(base, indent=4) + "\n"
    d = dict(base); d["firmiana"] = firmiana
    return json.dumps(d, indent=4) + "\n"


def setup(cid, d, elm_json):
    main, manifests, _ = CASES[cid]
    os.makedirs(os.path.join(d, "src")); os.makedirs(os.path.join(d, "c"))
    ext = os.path.splitext(main)[1]
    shutil.copy(os.path.join(MAN, main), os.path.join(d, "src", "Main" + ext))
    for f in ("shim.c", "gmp_shim.c"):
        shutil.copy(os.path.join(MAN, f), os.path.join(d, "c", f))
    for name, firmiana in manifests.items():
        if cid == "man-roundtrip":
            text = json.dumps(elm_json, indent=4)
            text = text[:text.rindex("}")].rstrip() + ',\n    "firmiana": ' + ROUNDTRIP_FIRMIANA + "\n}\n"
        else:
            text = manifest_text(elm_json, firmiana)
        open(os.path.join(d, name), "w").write(text)
    return "src/Main" + ext


def sh(cmd, cwd, env, stdin=None):
    p = subprocess.run(cmd, cwd=cwd, env=env, input=stdin, capture_output=True, text=True, errors="replace", timeout=300)
    return p.returncode, p.stdout, p.stderr


def raw_firmiana(text):
    i = text.index('"firmiana"')
    j = text.index(":", i) + 1
    while text[j] in " \n": j += 1
    depth, k, instr = 0, j, False
    while True:
        c = text[k]
        if instr:
            if c == "\\": k += 1
            elif c == '"': instr = False
        elif c == '"': instr = True
        elif c in "{[": depth += 1
        elif c in "}]":
            depth -= 1
            if depth == 0: return text[j:k + 1]
        k += 1


def one(cid, elm, work, env, elm_json, ref_elm):
    _, _, what = CASES[cid]
    d = os.path.join(work, "p")
    main = setup(cid, d, elm_json)
    if what.startswith("err:"):
        rc, out, err = sh([elm, "make", main, "--output=x"], d, env)
        want = what[4:]
        return ["error ok"] if rc != 0 and want in out + err else ["ERROR EXPECTED %r (rc %d):\n%s" % (want, rc, (out + err)[-1500:])]
    if what == "dep-c":
        pj = os.path.join(env["ELM_HOME"], "0.19.3", "packages", "elm", "json", "1.1.3", "elm.json")
        m = json.load(open(pj)); m["firmiana"] = {"c-ffi": {"sources": ["c/x.c"]}}
        os.chmod(pj, 0o644); open(pj, "w").write(json.dumps(m, indent=4))
        rc, out, err = sh([elm, "make", main, "--output=x"], d, env)
        ok = rc != 0 and "PACKAGE CARRIES C" in out + err and "elm/json 1.1.3" in out + err
        return ["dep-c ok"] if ok else ["DEP-C EXPECTED (rc %d):\n%s" % (rc, (out + err)[-1500:])]
    if what == "exe":
        rc, out, err = sh([elm, "make", main, "--output=x"], d, env)
        if rc != 0: return ["make FAIL:\n" + (out + err)[-1500:]]
        r = subprocess.run([os.path.join(d, "x")], capture_output=True, text=True)
        res = ["exe ok" if r.stdout == "42: ()\n" else "exe DIFFERS: %r" % r.stdout]
        fj = os.path.join(d, "elm-stuff", "firmiana-native", "x.ffi.json")
        res.append("ffi.json ok" if os.path.exists(fj) and json.load(open(fj))["cflags"] == ["-DSHIM_FACTOR=2"] else "ffi.json MISSING " + fj)
        return res
    if what == "run":
        rc, out, err = sh([elm, "run", main], d, env)
        return ["run ok"] if rc == 0 and out == "42: ()\n" else ["RUN (rc %d) %r\n%s" % (rc, out, err[-1500:])]
    if what == "roundtrip":
        before = open(os.path.join(d, "elm.json")).read()
        rc, out, err = sh([elm, "install", "elm/json"], d, env, stdin="y\n")
        after = open(os.path.join(d, "elm.json")).read()
        if rc != 0: return ["install FAIL (rc %d):\n%s" % (rc, (out + err)[-1500:])]
        if after == before: return ["install DID NOT REWRITE elm.json"]
        res = ["roundtrip ok" if raw_firmiana(after) == raw_firmiana(before) == ROUNDTRIP_FIRMIANA else "ROUNDTRIP DIFFERS:\n" + after]
        # the rest is what Elm's own install writes (bin/elm0193 on the same project without the "firmiana" object)
        r = os.path.join(work, "r"); os.makedirs(r)
        open(os.path.join(r, "elm.json"), "w").write(manifest_text(elm_json, None)); os.makedirs(os.path.join(r, "src"))
        rc2, out2, err2 = sh([ref_elm, "install", "elm/json"], r, env, stdin="y\n")
        ref = open(os.path.join(r, "elm.json")).read()
        mine = after.replace(',\n    "firmiana": ' + ROUNDTRIP_FIRMIANA + "\n}\n", "\n}\n")
        res.append("elm-layout ok" if rc2 == 0 and mine == ref else "ELM LAYOUT DIFFERS (rc %d):\n%s\n---\n%s%s" % (rc2, mine, ref, err2[-600:]))
        return res
    if what == "ffi-json":
        rc, out, err = sh([elm, "make", main, "--output=x.c"], d, env)
        if rc != 0: return ["make FAIL:\n" + (out + err)[-1500:]]
        fj = json.load(open(os.path.join(d, "x.ffi.json")))
        sha = hashlib.sha256(open(os.path.join(d, "c", "gmp_shim.c"), "rb").read()).hexdigest()
        ver = subprocess.run(["pkg-config", "--modversion", "gmp"], capture_output=True, text=True).stdout.strip()
        libs = subprocess.run(["pkg-config", "--libs", "gmp"], capture_output=True, text=True).stdout.split()
        want = {"sources": [{"path": "c/gmp_shim.c", "sha256": sha}], "include-dirs": [RT],
                "pkg-config": [{"name": "gmp", "version": ver, "cflags": [], "libs": libs}],
                "libraries": [], "cflags": [], "ldflags": []}
        res = ["ffi.json ok" if fj == want else "FFI.JSON DIFFERS:\n%s\n--- want\n%s" % (json.dumps(fj), json.dumps(want))]
        # the generated C does not depend on the settings: the same text with the "firmiana" object removed
        c1 = open(os.path.join(d, "x.c"), "rb").read()
        open(os.path.join(d, "elm.json"), "w").write(manifest_text(elm_json, None))
        rc, out, err = sh([elm, "make", main, "--output=y.c"], d, env)
        c2 = open(os.path.join(d, "y.c"), "rb").read() if rc == 0 else b""
        res.append("same C ok" if c1 == c2 else "C DIFFERS without the firmiana object")
        return res
    if what == "plain":
        res = []
        for out_name in ("x.c", "x.js"):
            rc, out, err = sh([elm, "make", main, "--output=" + out_name], d, env)
            res.append("%s ok" % out_name if rc == 0 else "%s FAIL:\n%s" % (out_name, (out + err)[-1500:]))
        res.append("no ffi.json ok" if not os.path.exists(os.path.join(d, "x.ffi.json")) else "UNEXPECTED x.ffi.json")
        return res
    if what == "elm0193":
        rc, out, err = sh([ref_elm, "make", main, "--output=x.js"], d, env)
        res = ["elm0193 ok" if rc == 0 else "ELM0193 FAIL:\n" + (out + err)[-1500:]]
        rc, out, err = sh([elm, "make", main, "--output=y.js"], d, env)
        res.append("fmn js ok" if rc == 0 else "FIRMIANA JS FAIL:\n" + (out + err)[-1500:])
        return res
    if what.startswith("gmp:"):
        cc = what[4:]
        if shutil.which(cc) is None: return ["skip ok (no %s)" % cc]
        rc, out, err = sh([elm, "make", main, "--output=fac", "--cc=" + cc], d, env)
        if rc != 0: return ["%s make FAIL:\n%s" % (cc, (out + err)[-1500:])]
        r = subprocess.run([os.path.join(d, "fac")], capture_output=True, text=True)
        return ["gmp %s ok" % cc if r.stdout == GMP_OUT else "GMP %s DIFFERS: %r" % (cc, r.stdout)]
    if what == "gmp-mixed":
        # FFI-D8 trial: the generated C built with tcc, the shim with gcc, linked against libgmp.so (pkg-config).
        # tcc 0.9.28 cannot link a gcc object (".note.GNU-stack" section type conflict), and gcc's ld refuses tcc's
        # .eh_frame (".eh_frame_hdr refers to overlapping FDEs") unless -Wl,--no-eh-frame-hdr. Two routes work:
        #   A: gcc links the tcc object and the gcc object with -Wl,--no-eh-frame-hdr;
        #   B: the gcc shim is a shared object, and tcc compiles and links the generated C against it.
        if shutil.which("tcc") is None: return ["skip ok (no tcc)"]
        rc, out, err = sh([elm, "make", main, "--output=x.c"], d, env)
        if rc != 0: return ["make FAIL:\n" + (out + err)[-1500:]]
        pc = subprocess.run(["pkg-config", "--cflags", "--libs", "gmp"], capture_output=True, text=True).stdout.split()
        cfl = [f for f in pc if not f.startswith("-l")]
        lib = [f for f in pc if f.startswith("-l") or f.startswith("-L")]
        routes = {
            "A": [["tcc", "-std=c99", "-c", "x.c", "-o", "x.o"],
                  ["gcc", "-O2", "-I", RT] + cfl + ["-c", "c/gmp_shim.c", "-o", "shim.o"],
                  ["gcc", "x.o", "shim.o", "-o", "facA", "-Wl,--no-eh-frame-hdr"] + lib + ["-lm"]],
            "B": [["gcc", "-O2", "-fPIC", "-shared", "-I", RT] + cfl + ["c/gmp_shim.c", "-o", "libgmpshim.so"] + lib,
                  ["tcc", "-std=c99", "x.c", "-o", "facB", "-L.", "-lgmpshim", "-Wl,-rpath=" + d] + lib + ["-lm"]],
        }
        res = []
        for name, steps in sorted(routes.items()):
            failed = None
            for s in steps:
                b = subprocess.run(s, cwd=d, capture_output=True, text=True)
                if b.returncode != 0: failed = "MIXED %s STEP FAILED %s:\n%s" % (name, " ".join(s), b.stderr[-800:]); break
            if failed: res.append(failed); continue
            r = subprocess.run([os.path.join(d, "fac" + name)], capture_output=True, text=True)
            res.append("gmp mixed %s ok" % name if r.stdout == GMP_OUT else "GMP MIXED %s DIFFERS: %r" % (name, r.stdout))
        return res
    return ["UNKNOWN CASE KIND " + what]
