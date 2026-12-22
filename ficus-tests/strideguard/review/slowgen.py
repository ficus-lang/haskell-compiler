#!/usr/bin/env python3
"""slowgen.py FANOUT SITES [DEPTH] -- PT1-REV (6): a program for the compile time of the stride guard: helpers DEPTH deep (default 4, the
depth that is followed), each binding FANOUT calls of the next one in `let`s, and one loop with SITES calls of the first. Every helper
stays under the size limit of 60 nodes for FANOUT <= 8."""
import sys


def program(fan, sites, depth=4):
    out = ["module Main exposing (main)", "", "import Vector exposing (Vector)", "", "",
           "at : Int -> Vector Int -> Int", "at i v =", "    Maybe.withDefault 1000 (Vector.get i v)", "", ""]
    for d in range(depth, 0, -1):
        out += ["h%d : Int -> Vector Int -> Int" % d, "h%d i v =" % d]
        if d == depth:
            out += ["    at i v + at (i + 1) v", "", ""]
            continue
        out += ["    let"]
        for k in range(fan): out += ["        a%d =" % k, "            h%d %s v" % (d + 1, "i" if k == 0 else "a%d" % (k - 1)), ""]
        out[-1:] = ["    in", "    a%d" % (fan - 1), "", ""]
    out += ["loop : Int -> Int -> Vector Int -> Int -> Int", "loop i end v acc =", "    if i >= end then", "        acc", "", "    else", "        let"]
    for k in range(sites): out += ["            s%d =" % k, "                h1 (i + %d) v" % k, ""]
    out[-1:] = ["        in", "        loop (i + 1) end v (modBy 1000003 (acc + %s))" % " + ".join("s%d" % k for k in range(sites)), "", ""]
    out += ["main : Program () () ()", "main =", "    Platform.worker",
            "        { init = \\_ -> ( always () (Debug.log \"loop\" (loop 0 3 (Vector.initialize 9 (\\i -> modBy 3 i)) 0)), Cmd.none )",
            "        , update = \\_ m -> ( m, Cmd.none )", "        , subscriptions = \\_ -> Sub.none", "        }"]
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    print(program(int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) > 3 else 4), end="")
