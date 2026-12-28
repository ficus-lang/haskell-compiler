#!/usr/bin/env python3
"""tails.py -- RANGE-3 review, S2: the C generator writes no jump to a loop's head that Firmiana.Mono.Tail does not list.

FIRMIANA_TAIL_MUTATE=NODE takes one entry out of that list (the one that RangeGuardCheck, HoistCheck and Hoist read; genRet's own walk is not
changed), so the C generator comes to a jump that nothing was proved for. Each entry is taken out once, on the programs that have such a
node on the way to a jump: the build must fail and name the missing position; with the whole list the same program builds. --no-rc: the
generator alone (no checker runs). --rc: for the nodes that only the Rc pass makes.
  python3 firmiana-tests/range3r/tails.py --elm BIN --elm-home DIR"""
import argparse, os, shutil, sys, tempfile
import run as R
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
SAYS = "that Firmiana.Mono.Tail does not list"
KNOWS = "that the check of the self tail calls does not know"        # Firmiana.Mono.RcCheck.tailCheck, which comes first with --rc
SRC = """module Main exposing (main)


type Shape
    = Dot Int String
    | Line Int Int String


move : Int -> List Shape -> List Shape -> List Shape
move by shapes acc =
    case shapes of
        [] ->
            acc

        shape :: rest ->
            case shape of
                Dot x name ->
                    let
                        y =
                            x + by
                    in
                    if y > 3 then
                        move by rest (Line y x name :: acc)

                    else
                        move by rest (Dot y (name ++ name) :: acc)

                Line _ _ name ->
                    move (by + 1) rest acc


pairs : Int -> ( List Int, String ) -> List String -> List String
pairs n state acc =
    case state of
        ( x :: xs, s ) ->
            if x > n then
                pairs n ( xs, s ) (s :: acc)

            else
                pairs n ( xs, s ++ "." ) acc

        ( [], _ ) ->
            acc


report : () -> List ()
report _ =
    [ show "move" (move 2 [ Dot 1 "a", Line 1 2 "b", Dot 5 "c" ] [])
    , show "pairs" (pairs 2 ( [ 1, 2, 3, 4 ], "s" ) [])
    ]


""" + R.MAIN % "(report ())"
UNPACK = open(os.path.join(HERE, "..", "hoist1", "cases", "R4Tuple.fmn")).read()     # a tuple taken apart on the way to the jump
NODES = {"MIf": "--no-rc", "MCase": "--no-rc", "MLetVal": "--no-rc", "MDup": "--rc", "MDrop": "--rc", "MUnpack": "--rc", "MSpec": "--rc", "MFreeTok": "--rc"}


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); a = ap.parse_args()
    work = tempfile.mkdtemp(prefix="range3r-tails-"); bad = 0
    for flag, src in (("--no-rc", SRC), ("--rc", SRC), ("--rc", UNPACK)):
        _, rc, msg = R.compile_c(a.elm, a.elm_home, work, "T%d" % len(src), "whole" + flag, src, None, [flag])
        if rc: bad += 1; print("FAIL the whole list, %s: %s" % (flag, msg[-800:]))
    for node, flag in NODES.items():
        _, rc, msg = R.compile_c(a.elm, a.elm_home, work, "T", node, UNPACK if node == "MUnpack" else SRC, {"FIRMIANA_TAIL_MUTATE": node}, [flag])
        where = "C generator" if SAYS in msg else "RcCheck" if KNOWS in msg else None
        if rc == 0 or not where: bad += 1; print("FAIL without %s: exit %d %s" % (node, rc, msg[-600:]))
        else: print("ok   without %-8s reported by the %s" % (node, where))
    shutil.rmtree(work, ignore_errors=True)
    print("range3r-tails: %d entries, %d failed" % (len(NODES), bad)); sys.exit(1 if bad else 0)


if __name__ == "__main__": main()
