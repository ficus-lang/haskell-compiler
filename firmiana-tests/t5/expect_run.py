#!/usr/bin/env python3
"""expect_run.py --compiler FIRMIANA --translated DIR [--work DIR] [--sidecars DIR] [MODULE ...]
T5-EXPECT: runs the expectations of the sidecars (firmiana-tools/t5/expect/A/B.expect) on the TRANSLATED modules. DIR is the output of
`t5 translate --expect firmiana-tools/t5/expect ...` (e1build.py passes it): each module with a sidecar has an exported
`expectCases : List ( String, Bool )` that sees the module's private names. The program ExpectMain imports those modules, compiles
to C with FIRMIANA (native, with the hand-written kernels of firmiana-tools/t5/kernel), and prints one line per case. The same
sidecars run against the Haskell modules with expect_haskell.py, which is what the expected values are written from.
Every program runs under systemd-run (MemoryMax=10G, no swap) and timeout."""
import argparse, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TOOL = os.path.join(ROOT, "firmiana-tools", "t5")
sys.path.insert(0, os.path.join(TOOL, "check"))
import kernels


def run(cmd, cwd, env, limit=1800):
    r = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", str(limit)] + cmd,
                       cwd=cwd, env=env, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


MAIN = """module ExpectMain exposing (main)

-- written by expect_run.py: the expectCases of the modules that have a sidecar (T5-EXPECT)

import Cli
import Console
import Task exposing (Task)
%(imports)s

modules : List ( String, List ( String, Bool ) )
modules =
    [ %(list)s
    ]


line : Int -> ( String, Bool ) -> String
line i ( label, ok ) =
    (if ok then "ok   " else "FAIL ") ++ String.fromInt i ++ " " ++ label


report : ( String, List ( String, Bool ) ) -> ( List String, Int )
report ( name, cases ) =
    let
        failed =
            List.length (List.filter (\\( _, ok ) -> not ok) cases)
    in
    ( ("== " ++ name) :: List.indexedMap line cases ++ [ String.fromInt (List.length cases - failed) ++ " of " ++ String.fromInt (List.length cases) ++ " hold (" ++ name ++ ")" ], failed )


run : Task String Int
run =
    let
        reports =
            List.map report modules
    in
    Console.printLine (String.join "\\n" (List.concatMap Tuple.first reports))
        |> Task.map (\\_ -> List.sum (List.map Tuple.second reports))


main : Cli.Program
main =
    Cli.program identity run
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--translated", required=True)
    ap.add_argument("--lib")
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-expect"))
    ap.add_argument("--sidecars", default=os.path.join(TOOL, "expect"))
    ap.add_argument("modules", nargs="*")
    a = ap.parse_args()
    mods = []
    for p, _, fs in os.walk(a.sidecars):
        for f in fs:
            if f.endswith(".expect"): mods.append(os.path.relpath(os.path.join(p, f), a.sidecars)[:-7].replace("/", "."))
    mods = sorted(a.modules or mods)
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    d = kernels.project(os.path.join(work, "project"), [x for x in (os.path.abspath(a.translated), a.lib and os.path.abspath(a.lib)) if x])
    for m in mods:
        if "expectCases" not in open(os.path.join(d, "src", m.replace(".", "/") + ".fmn")).read():
            print("%s: the translated module has no expectCases (translate with --expect %s)" % (m, a.sidecars)); return 1
    open(os.path.join(d, "src", "ExpectMain.fmn"), "w").write(MAIN % {
        "imports": "\n".join("import " + m for m in mods),
        "list": "\n    , ".join('( "%s", %s.expectCases )' % (m, m) for m in mods)})
    env = dict(os.environ, ELM_HOME=os.path.join(work, "home-bytes") if os.path.isdir(os.path.join(work, "home-bytes")) else kernels.home(work), CC="gcc", FIRMIANA_SELFHOST="1")
    env.pop("FIRMIANA_HOME", None)
    rc, out = run([os.path.abspath(a.compiler), "make", "src/ExpectMain.fmn", "--output=main.c"], d, env)
    if rc: print(out[-6000:]); print("make failed"); return 1
    rc, out = run(["gcc", "-O1", "-w", "-ffp-contract=off", "-ffunction-sections", "-Wl,--gc-sections", "-I", os.path.join(ROOT, "runtime"), "main.c"] + kernels.sources() + ["-o", "main", "-lm", "-lpthread", "-lz"], d, env)
    if rc: print(out[-6000:]); print("gcc failed"); return 1
    rc, out = run([os.path.join(d, "main")], d, env, 300)
    print(out)
    print("expect_run: %d failed" % rc if rc else "expect_run: all hold")
    return 1 if rc else 0


if __name__ == "__main__":
    sys.exit(main())
