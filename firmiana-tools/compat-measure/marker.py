#!/usr/bin/env python3
"""marker.py -- does this compiler hold the repair of the lost flags (INTEG-42)? Before it, `Browser.document` and
`Browser.application` built for C or WebAssembly lost flags of every type but (). Three such programs are measured as
measure.py measures them, with flags given; exit status 0 when each page does what Elm's does.

  python3 firmiana-tools/compat-measure/marker.py --ws FiccusDevel --elm ELM0193 --fmn PREFIX/bin/fmn --state DIR"""

import argparse, json, os, shutil, sys, types

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import collect        # noqa: E402
import measure        # noqa: E402

DOCUMENT = """module Main exposing (main)

import Browser
import Html


main : Program %s String ()
main =
    Browser.document
        { init = \\flags -> ( %s, Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        , view = \\m -> { title = "T", body = [ Html.text ("got " ++ m) ] }
        }
"""

APPLICATION = """module Main exposing (main)

import Browser
import Html


main : Program { name : String } String ()
main =
    Browser.application
        { init = \\flags _ _ -> ( flags.name, Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        , view = \\m -> { title = "T", body = [ Html.text ("got " ++ m) ] }
        , onUrlRequest = \\_ -> ()
        , onUrlChange = \\_ -> ()
        }
"""

PROGRAMS = [("document, record", DOCUMENT % ("{ name : String }", "flags.name")),
            ("document, String", DOCUMENT % ("String", "flags")),
            ("application, record", APPLICATION)]


def main():
    ap = argparse.ArgumentParser()
    for a in ("--ws", "--elm", "--fmn", "--state"): ap.add_argument(a, required=True)
    a = ap.parse_args()
    run = measure.Run(types.SimpleNamespace(elm=a.elm, fmn=a.fmn, state=a.state, shard=None))
    top = os.path.join(os.path.abspath(a.state), "marker")
    bad = 0
    for name, text in PROGRAMS:
        shutil.rmtree(top, ignore_errors=True)
        tree, out = os.path.join(top, "tree"), os.path.join(top, "out")
        os.makedirs(out)
        collect.project(tree, text, {})
        r = {"id": "marker:" + name, "set": "marker"}
        measure.measure(run, {"project": ".", "entry": "src/Main.elm"}, tree, out, r)
        ok = r.get("page") == "same" and "flags" in r
        print("marker %-22s %s flags=%s page=%s" % (name, "ok" if ok else "FAILED", r.get("flags"), r.get("page")), flush=True)
        if not ok:
            bad += 1
            print(json.dumps(r)[:1500])
    shutil.rmtree(top, ignore_errors=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
