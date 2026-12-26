#!/usr/bin/env python3
"""CASE-sw: generate the case benchmark CaseN.fmn for a Msg type with N constructors.

Constructor k has shape k % 4:  0 no argument, 1 an Int, 2 a Maybe Int (two branches: Just x / Nothing,
a nested pattern), 3 two Ints. The last N // 8 constructors (at least one) have no branch of their own and go to
the final wildcard, as in a large update function. `update` is folded over a list of 4096 messages from a 16 bit
LCG, `reps` times (reps * 4096 calls). The output is one Debug.log line; it is the same for Elm and Firmiana.

usage: gen.py N REPS OUTDIR [EXT [runs]]   (writes OUTDIR/src/CaseN.EXT, default fmn, and OUTDIR/elm.json)
`runs`: the constructor changes every 16 messages (a hash of k // 16) instead of every message: a stream a branch
predictor can follow, against the default uniformly random one
"""
import json, os, sys

def gen(n, reps, runs=False):
    shapes = [k % 4 for k in range(n)]
    ctor = ["C%d" % k for k in range(n)]
    args = {0: "", 1: " Int", 2: " (Maybe Int)", 3: " Int Int"}
    lines = ["module Case%d exposing (main)" % n, "", "",
             "type Msg"]
    for k in range(n):
        lines.append(("    = " if k == 0 else "    | ") + ctor[k] + args[shapes[k]])
    lines += ["", "", "update : Msg -> Int -> Int", "update msg m =", "    case msg of"]
    covered = n - max(1, n // 8)
    for k in range(covered):
        s = shapes[k]
        if s == 0:
            lines += ["        %s ->" % ctor[k], "            m + %d" % (k + 1), ""]
        elif s == 1:
            lines += ["        %s x ->" % ctor[k], "            m + x + %d" % k, ""]
        elif s == 2:
            lines += ["        %s (Just x) ->" % ctor[k], "            m + 2 * x + %d" % k, "",
                      "        %s Nothing ->" % ctor[k], "            m - %d" % (k + 3), ""]
        else:
            lines += ["        %s a b ->" % ctor[k], "            m + a - b + %d" % k, ""]
    lines += ["        _ ->", "            m + 7", "", ""]
    # mkMsg: index and a 16 bit value to a message
    lines += ["mkMsg : Int -> Int -> Msg", "mkMsg i v =", "    case i of"]
    for k in range(n):
        s = shapes[k]
        body = {0: ctor[k], 1: "%s v" % ctor[k],
                2: "%s (if modBy 3 v == 0 then Nothing else Just v)" % ctor[k],
                3: "%s v (v // 3)" % ctor[k]}[s]
        lines += ["        %d ->" % k if k < n - 1 else "        _ ->", "            " + body, ""]
    lines += ["",
              "msgs : Int -> Int -> List Msg -> List Msg",
              "msgs k s acc =",
              "    if k == 0 then",
              "        acc",
              "",
              "    else",
              "        let",
              "            s1 =",
              "                modBy 65536 (s * 25173 + 13849)",
              "",
              "            s2 =",
              "                modBy 65536 (s1 * 25173 + 13849)",
              "        in",
              "        msgs (k - 1) s2 (mkMsg (modBy %d %s) s2 :: acc)" % (n, "(modBy 65521 ((k // 16) * 40503))" if runs else "s1"),
              "",
              "",
              "run : Int -> List Msg -> Int -> Int",
              "run r ms m =",
              "    if r == 0 then",
              "        m",
              "",
              "    else",
              "        run (r - 1) ms (List.foldl update m ms)",
              "",
              "",
              "main : Program () () ()",
              "main =",
              "    Platform.worker",
              "        { init =",
              "            \\_ ->",
              "                let",
              "                    _ =",
              "                        Debug.log \"case%d\" (run %d (msgs 4096 1 []) 0)" % (n, reps),
              "                in",
              "                ( (), Cmd.none )",
              "        , update = \\_ _ -> ( (), Cmd.none )",
              "        , subscriptions = \\_ -> Sub.none",
              "        }", ""]
    return "\n".join(lines)

ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}

if __name__ == "__main__":
    n, reps, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
    os.makedirs(os.path.join(out, "src"), exist_ok=True)
    ext = sys.argv[4] if len(sys.argv) > 4 else "fmn"
    runs = len(sys.argv) > 5 and sys.argv[5] == "runs"
    with open(os.path.join(out, "src", "Case%d.%s" % (n, ext)), "w") as f: f.write(gen(n, reps, runs))
    with open(os.path.join(out, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
