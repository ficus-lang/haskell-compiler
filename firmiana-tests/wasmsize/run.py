#!/usr/bin/env python3
"""The gate step `wasmsize` (WASM-SIZE-1, docs/notes/WASM-SIZE.md): page builds (NAME.mjs) built for size, with and without
--small. The sizes of the site's pages are the step `site`'s.

- deep recursion: a page whose start recurses DEPTH frames deep (allocating on the way) prints the same under node, default
  and --small;
- no wasm-opt (none on PATH, FIRMIANA_WASM_OPT unset): the build works, says nothing about wasm-opt, and gives the page;
- wasm-opt is ours and explicit, shown with stand-ins that record their calls and copy the module: one on PATH is run once by
  fmn with -Oz (clang's own run, -O2, is off), gives the page byte for byte and is named; FIRMIANA_WASM_OPT wins over PATH; a
  failing one is an error when FIRMIANA_WASM_OPT names it and a note when PATH does; a WASI command and --debug run none;
- a real wasm-opt, when FIRMIANA_WASM_OPT or PATH has one: the page prints the same and the module is smaller.

  run.py --elm BIN --elm-home DIR    env: WASI_SDK_PATH (required; without it SKIP)"""
import argparse, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DRIVER = os.path.join(HERE, "..", "wasmports", "run_wasm.mjs")
DEPTH = 6000        # frames of a non-tail recursion; node's default stack holds them in every build

ELM_JSON = """{ "type": "application", "source-directories": [ "src" ], "elm-version": "0.19.3",
  "dependencies": { "direct": { "elm/core": "1.0.5" }, "indirect": { "elm/json": "1.1.3" } },
  "test-dependencies": { "direct": {}, "indirect": {} } }
"""

MAIN = """module Main exposing (main)


type Tree
    = Leaf
    | Node Tree Int


build : Int -> Tree
build n =
    if n <= 0 then
        Leaf

    else
        Node (build (n - 1)) n


total : Tree -> Int
total tree =
    case tree of
        Leaf ->
            0

        Node rest v ->
            modBy 1000003 (total rest * 31 + v)


words : Int -> String
words n =
    if n <= 0 then
        ""

    else
        String.right 40 (words (n - 1) ++ String.fromInt n)


main : Program () () ()
main =
    Platform.worker
        { init =
            \\() ->
                let
                    _ =
                        Debug.log "deep" ( total (build %(depth)d), words %(depth)d )
                in
                ( (), Cmd.none )
        , update = \\_ model -> ( model, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""

STAND_IN = """#!/bin/sh
case "$1" in --version) echo "wasm-opt version 0 (stand-in %(tag)s)"; exit 0;; esac
echo "%(tag)s $*" >> "%(log)s"
%(body)s
"""
COPY = 'in=$1; out=; while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done; [ "$in" = "$out" ] || cp "$in" "$out"'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("wasmsize: SKIP (WASI_SDK_PATH is not set)")
        return 0
    elm = os.path.abspath(a.elm)
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"))
    os.makedirs(os.path.join(tmp, "p", "src"))
    with open(os.path.join(tmp, "p", "elm.json"), "w") as f:
        f.write(ELM_JSON)
    with open(os.path.join(tmp, "p", "src", "Main.elm"), "w") as f:
        f.write(MAIN % {"depth": DEPTH})

    # PATH without any wasm-opt: each directory that has one is replaced by links to its other programs
    path_dirs = []
    for i, d in enumerate(os.environ.get("PATH", "").split(os.pathsep)):
        if d and os.path.exists(os.path.join(d, "wasm-opt")):
            clean = os.path.join(tmp, "path%d" % i)
            os.makedirs(clean)
            for name in os.listdir(d):
                if name != "wasm-opt":
                    os.symlink(os.path.join(d, name), os.path.join(clean, name))
            d = clean
        path_dirs.append(d)
    clean_path = os.pathsep.join(path_dirs)
    real = os.environ.get("FIRMIANA_WASM_OPT") or shutil.which("wasm-opt")

    log = os.path.join(tmp, "calls")

    def stand_in(tag, body=COPY):
        d = os.path.join(tmp, "bin-" + tag)
        os.makedirs(d, exist_ok=True)
        prog = os.path.join(d, "wasm-opt")
        with open(prog, "w") as f:
            f.write(STAND_IN % {"tag": tag, "log": log, "body": body})
        os.chmod(prog, 0o755)
        return prog

    on_path, named, broken = stand_in("onpath"), stand_in("named"), stand_in("broken", "echo broken >&2; exit 3")

    checks, failed = 0, 0

    def check(ok, what, detail=""):
        nonlocal checks, failed
        checks += 1
        if not ok:
            failed += 1
            print("FAIL %s%s" % (what, ": " + " ".join(detail.split())[:400] if detail else ""))

    def build(out, flags=(), opt=None, path=None):
        """make; (exit status, its output, the calls of the stand-ins)"""
        env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), PATH=clean_path)
        env.pop("FIRMIANA_WASM_OPT", None)
        env.pop("FIRMIANA_HOME", None)
        if opt:
            env["FIRMIANA_WASM_OPT"] = opt
        if path:
            env["PATH"] = os.path.dirname(path) + os.pathsep + clean_path
        if os.path.exists(log):
            os.remove(log)
        p = subprocess.run([elm, "make", "src/Main.elm", "--output=" + os.path.join(tmp, out)] + list(flags),
                           cwd=os.path.join(tmp, "p"), env=env, capture_output=True, text=True, timeout=900)
        calls = open(log).read().splitlines() if os.path.exists(log) else []
        return p.returncode, p.stdout + p.stderr, calls

    def run(mjs):
        p = subprocess.run(["node", DRIVER, os.path.join(tmp, mjs)], capture_output=True, text=True, timeout=120)
        return p.returncode, p.stdout, p.stderr

    def data(name):
        with open(os.path.join(tmp, name), "rb") as f:
            return f.read()

    # no wasm-opt at all; deep recursion in both modes
    page, sizes = None, {}
    for mode, flags in (("default", []), ("small", ["--small"])):
        rc, said, _ = build(mode + "/main.mjs", flags)
        check(rc == 0, "%s build without wasm-opt" % mode, said)
        if rc != 0:
            continue
        check("wasm-opt" not in said, "%s build without wasm-opt says nothing of it" % mode, said)
        got = run(mode + "/main.mjs")
        check(got[0] == 0 and got[1].startswith("deep: ("), "%s page, recursion %d deep" % (mode, DEPTH), got[1][-200:] + got[2])
        if page is None:
            page = got[1]
        else:
            check(got[1] == page, "--small page prints what the default page prints", got[1])
        sizes[mode] = len(data(mode + "/main.wasm"))
    if len(sizes) == 2:
        check(sizes["small"] < sizes["default"], "--small gives a smaller module", str(sizes))

    if sizes.get("default"):
        rc, said, calls = build("onpath/main.mjs", path=on_path)
        check(rc == 0 and len(calls) == 1 and calls[0].startswith("onpath ") and " -Oz " in calls[0] and " -O2" not in calls[0],
              "a wasm-opt on PATH is run once, by fmn, with -Oz", said + " | " + " ; ".join(calls))
        check("with %s (wasm-opt version 0 (stand-in onpath))" % on_path in said, "the wasm-opt is named", said)
        if rc == 0:
            for name in ("main.wasm", "main.mjs"):
                check(data("onpath/" + name) == data("default/" + name), "a wasm-opt that copies gives the same %s" % name)

        rc, said, calls = build("named/main.mjs", ["--small"], opt=named, path=on_path)
        check(rc == 0 and len(calls) == 1 and calls[0].startswith("named "), "FIRMIANA_WASM_OPT wins over PATH",
              said + " | " + " ; ".join(calls))

        rc, said, _ = build("bad/main.mjs", opt=broken)
        check(rc != 0 and "WASM OPT FAILED" in said and broken in said, "a failing FIRMIANA_WASM_OPT is an error", said)
        rc, said, _ = build("badpath/main.mjs", path=broken)
        check(rc == 0 and "Note:" in said and broken in said, "a failing wasm-opt on PATH is a note", said)
        if rc == 0:
            check(data("badpath/main.wasm") == data("default/main.wasm"), "and the module is as clang made it")

        for out, flags, what in (("command.wasm", [], "a WASI command"), ("debug/main.mjs", ["--debug"], "--debug")):
            rc, said, calls = build(out, flags, opt=named, path=on_path)
            if flags and rc != 0 and "DEBUG WITH C OUTPUT" in said:
                continue        # --debug is refused for this output: nothing to run
            check(rc == 0 and not calls, "%s runs no wasm-opt" % what, said + " | " + " ; ".join(calls))

    if real and sizes.get("default"):
        for mode, flags in (("default", []), ("small", ["--small"])):
            rc, said, _ = build("opt-%s/main.mjs" % mode, flags, opt=real)
            check(rc == 0 and real in said, "%s build with %s" % (mode, real), said)
            if rc == 0:
                got = run("opt-%s/main.mjs" % mode)
                check(got[0] == 0 and got[1] == page, "%s page after wasm-opt prints the same" % mode, got[1][-200:] + got[2])
                size = len(data("opt-%s/main.wasm" % mode))
                check(size < sizes[mode], "%s module after wasm-opt is smaller" % mode, "%d, was %d" % (size, sizes[mode]))
                print("wasmsize: %s module %d bytes, %d after wasm-opt" % (mode, sizes[mode], size))

    shutil.rmtree(tmp, ignore_errors=True)
    print("wasmsize: %d checks, %d failed%s" % (checks, failed, "" if real else " (no real wasm-opt)"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
