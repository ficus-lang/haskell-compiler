"""STR-2: String positions count UTF-16 units (used by stringdiff.py).

  units(s), cut(s, f, t)   the length and the slice of a text as Elm gives them; a half that is left alone is U+FFFD, which is also what node
                           prints for Elm's lone surrogate
  fixed(...)               the programs of firmiana-tests/strunits/: Lexer.elm (positions that go on by 2 for an emoji) and Views.elm (STR-3: long
                           texts taken apart, whose suffixes are views) must print what Elm prints; Halves.elm must differ from Elm in exactly the lines of DIFFERS, and nowhere else. On C (--no-rc and --rc)
                           and, with WASI_SDK_PATH and wasmtime, on WASM"""
import os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
LONE = re.compile("[\ud800-\udfff]")

# Halves.elm: (Elm 0.19.3, Firmiana), the decided differences (docs/notes/STR-2.md)
DIFFERS = [
    ("the two halves joined give the character: yes", "the two halves joined give the character: no"),
    ("joined a😀b", "joined a��b"),
    ("the two halves are equal: no", "the two halves are equal: yes"),
    ("uncons of the second half 56832 then 1", "uncons of the second half 65533 then 1"),
    ("split \\\"\\\" 1,1,1,1", "split \\\"\\\" 1,2,1"),
    ("a half is found in the character: yes [2]", "a half is found in the character: no []"),
]


def units(s):
    return len(s.encode("utf-16-le")) // 2


def cut(s, f, t):
    return LONE.sub("�", s.encode("utf-16-le")[2 * f:2 * t].decode("utf-16-le", "surrogatepass"))


def have_wasm():
    return bool(os.environ.get("WASI_SDK_PATH")) and shutil.which("wasmtime") is not None


def run_wasm(safe, elm, d, src, env):
    """(exit status, standard output) of the program built with --target=wasm"""
    p = subprocess.run([os.path.abspath(safe), os.path.abspath(elm), "make", src, "--output=x.wasm"], cwd=d, env=env, capture_output=True)
    if p.returncode != 0: return p.returncode, "compiler: " + (p.stdout + p.stderr).decode("utf-8", "replace")[-300:]
    p = subprocess.run(["wasmtime", "run", "x.wasm"], cwd=d, capture_output=True)
    return p.returncode, p.stdout.decode("utf-8", "replace")


def fixed(work, env, safe, elm, build, run_elm):
    """build(dir, source, mode) -> (status, output) of the C program; run_elm(dir, source) -> (status, output) of Elm under node. Returns the failures"""
    bad = 0
    for name in ("Lexer", "Halves", "Views"):
        d = os.path.join(work, name); os.makedirs(os.path.join(d, "src"))
        shutil.copy(os.path.join(HERE, "initlazy", "elm.json"), d)
        src = "src/%s.elm" % name
        shutil.copy(os.path.join(HERE, "strunits", name + ".elm"), os.path.join(d, src))
        rc, ref = run_elm(d, name)
        if rc != 0 or ref.count("\n") < 10: print("FAIL %s: Elm 0.19.3: exit %d %s" % (name, rc, ref[-300:])); bad += 1; continue
        want = ref
        if name == "Halves":
            for e, f in DIFFERS:
                line = 'differs: "%s"\n'
                if want.count(line % e) != 1: print("FAIL Halves: Elm 0.19.3 does not print: " + e); bad += 1
                want = want.replace(line % e, line % f)
            if want.count("differs: ") != len(DIFFERS): print("FAIL Halves: a line `differs` without an entry in DIFFERS"); bad += 1
        legs = [("C --no-rc", lambda: build(d, src, "--no-rc")), ("C --rc", lambda: build(d, src, "--rc"))]
        if have_wasm(): legs.append(("WASM", lambda: run_wasm(safe, elm, d, src, env)))
        else: print("skip %s WASM (no WASI_SDK_PATH or no wasmtime)" % name)
        for leg, f in legs:
            rc, got = f()
            if rc != 0 or got != want:
                bad += 1
                gl, wl = got.splitlines(), want.splitlines()
                k = next((i for i in range(min(len(gl), len(wl))) if gl[i] != wl[i]), min(len(gl), len(wl)))
                print("FAIL %s %s: exit %d, line %d\n  got  %s\n  want %s" % (name, leg, rc, k + 1, "".join(gl[k:k + 1]), "".join(wl[k:k + 1])))
            else: print("ok   %s %s %s" % (name, leg, "equals Elm 0.19.3" if name != "Halves" else "differs from Elm 0.19.3 in the %d decided lines only" % len(DIFFERS)))
    return bad
