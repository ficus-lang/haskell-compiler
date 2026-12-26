#!/usr/bin/env python3
"""T5-A6: smallest -K (powers of two from 256k) at which the compiler compiles deliberately deep inputs.
deep.py --elm BIN --elm-home H --work DIR [--only a,b] [--targets js,c] [--scale 1,4]. A depth that grows with the
size is a recursion over the input (class a)."""
import argparse, os, shutil, subprocess, sys

ELMJSON = open(os.path.join(os.path.dirname(__file__), "../../firmiana-tests/fib/elm.json")).read()

def prog(defs, expr):
    return ("module Main exposing (main)\n\n" + defs + "\n\nmain : Program () () ()\nmain =\n    Platform.worker\n"
            "        { init = \\_ -> let _ = Debug.log (Debug.toString (" + expr + ")) () in ( (), Cmd.none )\n"
            "        , update = \\_ _ -> ( (), Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")

def one(body, expr="v"):
    return {"Main": prog(body, expr)}

R = range
CASES = {}   # name: (base size, n -> {module: source})
def case(n):
    def d(f): CASES[f.__name__] = (n, f); return f
    return d

@case(2500)
def list_lit(n): return one("v =\n    [ " + "\n    , ".join(map(str, R(n))) + "\n    ]", "List.sum v")
@case(2500)
def cons_chain(n): return one("v =\n    " + " :: ".join(map(str, R(n))) + " :: []", "List.sum v")
@case(500)
def pipe(n): return one("inc x = x + 1\n\nv =\n    0\n" + "        |> inc\n" * n)
@case(500)
def backpipe(n): return one("inc x = x + 1\n\nv =\n    " + "inc <| " * n + "0")
@case(500)
def compose(n): return one("inc x = x + 1\n\nf =\n    inc" + " >> inc" * n, "f 0")
@case(500)
def add_chain(n): return one("v =\n    " + " + ".join(["1"] * n))
@case(500)
def str_concat(n): return one("v =\n    " + " ++ ".join(['"a"'] * n), "String.length v")
@case(500)
def case_int(n): return one("f x =\n    case x of\n" + "".join(f"        {i} -> {i + 1}\n" for i in R(n)) + "        _ -> 0", "f 3")
@case(500)
def case_str(n): return one("f x =\n    case x of\n" + "".join(f'        "s{i}" -> {i}\n' for i in R(n)) + "        _ -> 0", 'f "s3"')
@case(500)
def case_ctor(n): return one("type T\n    = " + "\n    | ".join(f"C{i}" for i in R(n)) + "\n\nf x =\n    case x of\n" + "".join(f"        C{i} -> {i}\n" for i in R(n)), "f C3")
@case(100000)
def long_string(n): return one('v =\n    "' + "a" * n + '"', "String.length v")
@case(100000)
def long_comment(n): return one("{- " + "a\n" * n + "-}\nv = 1")
@case(200)
def let_nest(n): return one("v =\n    " + "".join(f"let x{i} = {i} in\n    " for i in R(n)) + "x0")
@case(500)
def let_flat(n): return one("v =\n    let\n        x0 = 1\n" + "".join(f"        x{i} = x{i - 1} + 1\n" for i in R(1, n)) + f"    in\n    x{n - 1}")
@case(500)
def if_chain(n): return one("f x =\n    " + "".join(f"if x == {i} then {i}\n    else " for i in R(n)) + "0", "f 3")
@case(200)
def if_nest(n): return one("f x =\n    " + "if x > 0 then " * n + "1" + " else 0" * n, "f 3")
@case(200)
def case_nest(n):
    t = "".join(f"{' ' * (4 + 2 * i)}case x of\n{' ' * (5 + 2 * i)}0 ->\n{' ' * (6 + 2 * i)}0\n{' ' * (5 + 2 * i)}_ ->\n" for i in R(n))
    return one("f x =\n" + t + " " * (4 + 2 * n) + "1", "f 3")
@case(200)
def paren_nest(n): return one("v =\n    " + "(1 + " * n + "1" + ")" * n)
@case(200)
def app_nest(n): return one("inc x = x + 1\n\nv =\n    " + "inc (" * n + "0" + ")" * n)
@case(100)
def list_nest(n): return one("v =\n    " + "[" * n + "1" + "]" * n, "List.length v")
@case(100)
def lambda_nest(n):
    e = "Just x0"
    for i in R(n - 1, -1, -1): e = f"Maybe.andThen (\\x{i} -> {e}) (Just {i})"
    return one("v =\n    " + e)
@case(500)
def defs_chain(n): return one("".join(f"f{i} x = f{i + 1} (x + 1)\n\n" for i in R(n)) + f"f{n} x = x", "f0 0")
@case(500)
def defs_rchain(n): return one("f0 x = x\n\n" + "".join(f"f{i} x = f{i - 1} (x + 1)\n\n" for i in R(1, n)), f"f{n - 1} 0")
@case(300)
def mutual_rec(n): return one("".join(f"f{i} x = if x > 9000 then x else f{(i + 1) % n} (x + 1)\n\n" for i in R(n)), "f0 0")
@case(500)
def defs_flat(n): return one("".join(f"v{i} = {i}\n\n" for i in R(n)) + "v = v0")
@case(200)
def record_wide(n): return one("v =\n    { " + "\n    , ".join(f"a{i} = {i}" for i in R(n)) + "\n    }", "v.a3")
@case(200)
def args_many(n): return one("f " + " ".join(f"a{i}" for i in R(n)) + " = a0", "f " + " ".join(["1"] * n))
@case(200)
def type_long(n): return one("f : " + "Int -> " * n + "Int\nf " + " ".join(f"a{i}" for i in R(n)) + " = a0", "f " + " ".join(["1"] * n))
@case(200)
def cons_pattern(n): return one("f xs =\n    case xs of\n        " + " :: ".join(f"a{i}" for i in R(n)) + " :: _ -> a0\n        _ -> 0", "f [ 1 ]")
@case(50)
def module_chain(n):
    m = {f"M{i}": f"module M{i} exposing (v)\n\nimport M{i + 1}\n\nv = M{i + 1}.v\n" for i in R(n)}
    m[f"M{n}"] = f"module M{n} exposing (v)\n\nv = 1\n"
    m["Main"] = prog("import M0", "M0.v")
    return m

def write(d, mods):
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d + "/src")
    open(d + "/elm.json", "w").write(ELMJSON)
    for m, s in mods.items():
        open(f"{d}/src/{m}.elm", "w").write(s)

def run(a, d, target, k):
    shutil.rmtree(d + "/elm-stuff", ignore_errors=True)
    env = dict(os.environ, ELM_HOME=a.elm_home, GHCRTS=f"-K{k}k -M4g")
    p = subprocess.run(["systemd-run", "--user", "--scope", "--quiet", "-p", "MemoryMax=6G", "-p", "MemorySwapMax=0", "timeout", "-k", "5",
                        str(a.timeout), a.elm, "make", "src/Main.elm", "--output=x." + target], cwd=d, env=env, capture_output=True, text=True, errors="replace")
    out = p.stdout + p.stderr
    if "Stack space overflow" in out or "stack overflow" in out: return "ovf", out
    if p.returncode == 0: return "ok", out
    if "Heap exhausted" in out or "heap overflow" in out: return "heap>4g", out
    if "does not match its scheme" in out: return "internal-error", out
    if p.returncode in (124, 137, -9): return "time/mem", out
    return "err", out

def least(a, d, target):
    k = 256
    while k <= 1 << 20:
        st, out = run(a, d, target, k)
        if st == "ok": return f"{k}k"
        if st != "ovf":
            print(out[-1500:], file=sys.stderr); return f"{st}@{k}k"
        k *= 2
    return ">1g"

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--elm", required=True); p.add_argument("--elm-home", required=True); p.add_argument("--work", required=True)
    p.add_argument("--only"); p.add_argument("--targets", default="js,c"); p.add_argument("--scale", default="1,4"); p.add_argument("--timeout", type=int, default=300)
    a = p.parse_args(); a.elm = os.path.abspath(a.elm)
    scales = [int(s) for s in a.scale.split(",")]
    for name, (base, f) in CASES.items():
        if a.only and name not in a.only.split(","): continue
        for t in a.targets.split(","):
            row = []
            for s in scales:
                d = f"{a.work}/{name}-{base * s}"
                write(d, f(base * s)); row.append(f"n={base * s}: {least(a, d, t)}")
            print(f"{name:14} {t:3} " + "  ".join(row), flush=True)

if __name__ == "__main__":
    main()
