#!/usr/bin/env python3
"""selftest.py -- the harness must be able to fail (COMPAT-measure2): measure.py on two small programs, once as they are and
then with a false result made by hand, which each time must be reported as a difference:
  page    the WebAssembly page is built from a source with a changed text;
  native  the native program is built from a source that prints one changed line;
  flags   the WebAssembly page is built from a source that ignores its flags;
  js      one statement of the program's own code in Firmiana's JavaScript is changed (outside the listed patches), in a way
          the page does not show: the file comparison alone must find it.

  python3 firmiana-tools/compat-measure/selftest.py --ws FiccusDevel --elm ELM0193 --fmn PREFIX/bin/fmn --state DIR
Exit status 0 when all of it holds. Uses DIR/selftest and the package home DIR/home."""

import argparse, json, os, shutil, sys, types

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import collect        # noqa: E402
import measure        # noqa: E402

# a page with a setter guard (so its JavaScript is not Elm's byte for byte), and a worker
VIEW = """module Main exposing (main)

import Html
import Html.Attributes


secret : Int -> Int
secret n =
    n + 12345


main =
    Html.div [ Html.Attributes.class "a" ] [ Html.text "plain text", Html.text (String.fromInt (Basics.min 1 (secret 1))) ]
"""

WORKER = """module Main exposing (main)


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( Debug.log "line" "first", Cmd.none ) |> (\\_ -> ( Debug.log "line" "second" |> always (), Cmd.none ))
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


# a page that shows its flags
FLAGS = """module Main exposing (main)

import Browser
import Html


main : Program Int Int ()
main =
    Browser.element
        { init = \\given -> ( given, Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        , view = \\m -> Html.text ("got " ++ String.fromInt m)
        }
"""


def change(path, old, new):
    text = open(path, encoding="utf-8").read()
    assert text.count(old) >= 1, "%s: no %r" % (path, old)
    with open(path, "w", encoding="utf-8") as f: f.write(text.replace(old, new, 1))


def source_tamper(target, old, new):
    """the source changed while Firmiana builds `target`, Elm's build being of the unchanged one"""
    def tamper(t, phase, proj, out):
        if t != target: return
        a, b = (old, new) if phase == "before" else (new, old)
        change(os.path.join(proj, "src", "Main.elm"), a, b)
    return tamper


def js_tamper(t, phase, proj, out):
    if t == "js": change(os.path.join(out, "fjs.html"), "n + 12345", "n + 54321")


def main():
    ap = argparse.ArgumentParser()
    for a in ("--ws", "--elm", "--fmn", "--state"): ap.add_argument(a, required=True)
    a = ap.parse_args()
    run = measure.Run(types.SimpleNamespace(elm=a.elm, fmn=a.fmn, state=a.state, shard=None))
    top = os.path.join(os.path.abspath(a.state), "selftest")

    def one(name, text, tamper):
        shutil.rmtree(top, ignore_errors=True)
        tree, out = os.path.join(top, "tree"), os.path.join(top, "out")
        os.makedirs(out)
        collect.project(tree, text, {})
        r = {"id": "selftest:" + name, "set": "selftest"}
        run.tamper = tamper
        measure.measure(run, {"project": ".", "entry": "src/Main.elm"}, tree, out, r)
        return r

    bad = []

    def expect(name, r, **want):
        got = {k: r.get(k) for k in want}
        ok = all(got[k] in want[k] for k in want)
        print("selftest %-22s %s %s" % (name, "ok" if ok else "FAILED", got), flush=True)
        if not ok: bad.append((name, r))

    expect("view as it is", one("view", VIEW, None), js=["listed"], jstrace=["same"], page=["same"], native=["same"])
    expect("worker as it is", one("worker", WORKER, None), js=["identical", "listed"], page=["same"], native=["same"])
    expect("page: changed text", one("page", VIEW, source_tamper("page", '"plain text"', '"plain test"')),
           page=["differs"], native=["same"])
    expect("native: changed line", one("native", WORKER, source_tamper("native", '"second"', '"secand"')),
           native=["differs"], page=["same"])
    expect("flags as they are", one("flags", FLAGS, None), flags=["3"], jstrace=["same"], page=["same"])
    expect("page: flags ignored", one("noflags", FLAGS, source_tamper("page", "( given, Cmd.none )", "( 0, Cmd.none )")),
           flags=["3"], page=["differs"])
    expect("js: changed statement", one("js", VIEW, js_tamper), js=["other"], jstrace=["same"])
    shutil.rmtree(top, ignore_errors=True)
    for name, r in bad: print(name, json.dumps(r)[:1500])
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
