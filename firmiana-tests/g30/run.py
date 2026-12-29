#!/usr/bin/env python3
"""run.py -- G30 (docs/G30-PLAN.md): a Vector of a sized type stores its elements at their natural width.

For each element kind (the seven narrow ones, and Int, Float, Word64 as 8 byte controls) a program holds one Vector of N elements
(Vector.repeat, two in-place sets, a foldl over it) and prints a checksum. Checks per kind:
  * the C text makes its vectors with `sizeof(<C type of the kind>)` and never with an 8 byte type for a narrow kind;
  * the output is the expected checksum;
  * peak memory (GNU time %M, the maximum resident set) minus that of the same program with N = 0 is n * sizeof within
    [0.85, 1.15] * N * size + 1 MB (8 N would fail every narrow kind by a factor of 2 or more).
Programs run under `systemd-run --user --scope -p MemoryMax=4G -p MemorySwapMax=0` (memcap rule).

  python3 firmiana-tests/g30/run.py --elm BIN [--elm-home DIR] [--n 8000000]
Exit status 1 when a check fails.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]

# kind: (module to import or None, C storage type, bytes, value at index 5, fill value, toInt/toFloat of an element, zero)
KINDS = [
    ("Int8", "int8_t", 1, "Int8.fromInt -128", "Int8.fromInt 3", "Int8.toInt", "0"),
    ("Int16", "int16_t", 2, "Int16.fromInt -32768", "Int16.fromInt 3", "Int16.toInt", "0"),
    ("Int32", "int32_t", 4, "Int32.fromInt -2147483648", "Int32.fromInt 3", "Int32.toInt", "0"),
    ("Word8", "uint8_t", 1, "Word8.fromInt 255", "Word8.fromInt 3", "Word8.toInt", "0"),
    ("Word16", "uint16_t", 2, "Word16.fromInt 65535", "Word16.fromInt 3", "Word16.toInt", "0"),
    ("Word32", "uint32_t", 4, "Word32.fromInt 4294967295", "Word32.fromInt 3", "Word32.toInt", "0"),
    ("Float32", "float", 4, "Float32.fromFloat -0.75", "Float32.fromFloat 0.5", "Float32.toFloat", "0"),
    ("Word64", "int64_t", 8, "Word64.fromInt 9", "Word64.fromInt 3", "Word64.toInt", "0"),
    ("Int", "int64_t", 8, "-7", "3", "identity", "0"),
    ("Float", "double", 8, "-0.75", "0.5", "identity", "0"),
]

SRC = """module Main exposing (main)

import Vector exposing (Vector)
{IMPORT}

n : Int
n =
    {N}


v : Vector {T}
v =
    Vector.repeat n ({FILL}) |> Vector.set 5 ({AT5}) |> Vector.set (n - 1) ({AT5})


main : Program () () ()
main =
    Platform.worker
        {{ init = \\_ -> let _ = Debug.log "sum" (Vector.foldl (\\x acc -> acc + {TO} x) {Z} v) in ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }}
"""

ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def expected_sum(kind, n):
    if n == 0: return "0"
    fill = {"Float32": 0.5, "Float": 0.5}.get(kind, 3)
    at5 = {"Int8": -128, "Int16": -32768, "Int32": -2147483648, "Word8": 255, "Word16": 65535, "Word32": 4294967295,
           "Float32": -0.75, "Word64": 9, "Int": -7, "Float": -0.75}[kind]
    k = 2 if n > 6 else 1
    s = fill * (n - k) + at5 * k
    if isinstance(s, float):
        return str(int(s)) if s == int(s) else repr(s)
    return str(s)


def build(elm, home, work, kind, n):
    mod, cty, size, at5, fill, to, zero = next(k for k in KINDS if k[0] == kind)
    d = os.path.join(work, "%s-%d" % (kind, n))
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    t = "Float" if kind == "Float" else ("Int" if kind == "Int" else kind)
    src = (SRC.replace("{IMPORT}", "" if kind in ("Int", "Float") else "import %s exposing (%s)" % (kind, kind))
           .replace("{N}", str(n)).replace("{T}", t).replace("{FILL}", fill).replace("{AT5}", at5)
           .replace("{TO}", to).replace("{Z}", zero)
           .replace("{{", "{").replace("}}", "}"))
    with open(os.path.join(d, "src", "Main.fmn"), "w") as fh: fh.write(src)
    with open(os.path.join(d, "elm.json"), "w") as fh: json.dump(ELM_JSON, fh)
    env = dict(os.environ, ELM_HOME=home, SAFE_TIMEOUT="300")
    p = subprocess.run([SAFE, elm, "make", "src/Main.fmn", "--output=main.c"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode != 0: return None, "compile failed: " + (p.stdout + p.stderr)[-600:]
    c = open(os.path.join(d, "main.c")).read()
    p = subprocess.run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "main.c", "-o", "main", "-lm"], cwd=d, capture_output=True, text=True)
    if p.returncode != 0: return None, "gcc failed: " + p.stderr[-600:]
    return (d, c), None


def run(d):
    p = subprocess.run(CAP + ["/usr/bin/time", "-f", "MAXRSS %M", "./main"], cwd=d, capture_output=True, text=True)
    m = re.search(r"MAXRSS (\d+)", p.stderr)
    out = re.search(r'sum: (\S+)', p.stdout + p.stderr)
    return p.returncode, (out.group(1) if out else None), (int(m.group(1)) * 1024 if m else None)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=None)
    ap.add_argument("--n", type=int, default=8000000)
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    work = tempfile.mkdtemp(prefix="g30-")
    home = a.elm_home or os.path.join(work, "home")
    if not a.elm_home:
        root = HERE
        while not os.path.isdir(os.path.join(root, "elm-home-difftest")) and root != "/": root = os.path.dirname(root)
        shutil.copytree(os.path.join(root, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
    fails = 0
    for kind, cty, size, *_ in KINDS:
        b0, e0 = build(elm, home, work, kind, 0)
        b1, e1 = build(elm, home, work, kind, a.n)
        if e0 or e1:
            print("FAIL %-8s %s" % (kind, e0 or e1)); fails += 1; continue
        (d0, _), (d1, c) = b0, b1
        news = set(re.findall(r"fmn_vector_new\([^;]*?\(uint32_t\)sizeof\(([a-z0-9_]+)\)", c))
        wide_bad = size < 8 and (news & {"int64_t", "double"})
        if cty not in news or wide_bad:
            print("FAIL %-8s C text: vectors made with sizeof(%s), expected sizeof(%s)" % (kind, ", ".join(sorted(news)), cty)); fails += 1; continue
        rc0, s0, m0 = run(d0)
        rc1, s1, m1 = run(d1)
        want = expected_sum(kind, a.n)
        if rc0 != 0 or rc1 != 0 or s1 != want or m0 is None or m1 is None:
            print("FAIL %-8s run: exit %s/%s, sum %s (expected %s)" % (kind, rc0, rc1, s1, want)); fails += 1; continue
        grow = m1 - m0
        lo, hi = 0.85 * a.n * size, 1.15 * a.n * size + (1 << 20)
        ok = lo <= grow <= hi
        print("%s %-8s sizeof(%s) = %d: peak +%.1f MB for %d elements (%.2f bytes each; expected %d)"
              % ("ok  " if ok else "FAIL", kind, cty, size, grow / 1048576.0, a.n, grow / float(a.n), size))
        fails += 0 if ok else 1
    shutil.rmtree(work, ignore_errors=True)
    print("g30: %d kinds, %d failed" % (len(KINDS), fails))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
