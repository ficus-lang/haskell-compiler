#!/usr/bin/env python3
"""oneliners.py -- H22-3 review, finding 2: 34 programs of one top level value each (a String, Vector, List, Maybe or Dict function), built and
run with and without FIRMIANA_NO_CTE=1; prints the ones that fail or differ.
  python3 firmiana-tests/cte/review/oneliners.py ELM_HOME WORK BIN..."""
import json, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import run as cterun  # noqa: E402
HOME, W = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
BINS=[os.path.abspath(b) for b in sys.argv[3:]]
CASES={
 "vinit":("Vector Int","Vector.initialize 3 (\\i -> i * i)"),
 "vmap":("Vector Int","Vector.map (\\i -> i * i) (Vector.fromList [ 1, 2 ])"),
 "vfilter":("Vector Int","Vector.filter (\\i -> i > 1) (Vector.fromList [ 1, 2 ])"),
 "vfoldl":("List Int","[ Vector.foldl (+) 0 (Vector.fromList [ 1, 2 ]) ]"),
 "vindexed":("Vector Int","Vector.indexedMap (\\i x -> i * x) (Vector.fromList [ 1, 2 ])"),
 "vupdate":("Vector Int","Vector.update 0 (\\x -> x + 1) (Vector.fromList [ 1, 2 ])"),
 "vsortby":("Vector Int","Vector.sortBy negate (Vector.fromList [ 1, 2 ])"),
 "vfrom":("Vector Int","Vector.fromList [ 1, 2 ]"),
 "vsort":("Vector String","Vector.sort (Vector.fromList [ \"b\", \"a\" ])"),
 "smap":("String","String.map Char.toUpper \"abc\""),
 "sfilter":("String","String.filter Char.isDigit \"a1\""),
 "sany":("List Bool","[ String.any Char.isDigit \"a1\" ]"),
 "sfoldl":("List Int","[ String.foldl (\\c n -> Char.toCode c + n) 0 \"a1\" ]"),
 "supper":("String","String.toUpper \"abc\""),
 "swords":("List String","String.words \"a b\""),
 "sjoin":("String","String.join \"-\" [ \"a\", \"b\" ]"),
 "srepeat":("String","String.repeat 3 \"ab\""),
 "spad":("String","String.padLeft 5 ' ' \"ab\""),
 "sslice":("String","String.slice 1 -1 \"abcd\""),
 "ssplit":("List String","String.split \",\" \"a,b\""),
 "srev":("String","String.reverse \"abc\""),
 "sindexes":("List Int","String.indexes \"a\" \"aba\""),
 "strim":("String","String.trim \" a \""),
 "stoint":("Maybe Int","String.toInt \"12\""),
 "suncons":("Maybe ( Char, String )","String.uncons \"ab\""),
 "lmap":("List Int","List.map (\\i -> i * i) [ 1, 2 ]"),
 "lfilter":("List Int","List.filter (\\i -> i > 1) [ 1, 2 ]"),
 "lfoldl":("List Int","[ List.foldl (+) 0 [ 1, 2 ] ]"),
 "lindexed":("List ( Int, Int )","List.indexedMap Tuple.pair [ 1, 2 ]"),
 "lsort":("List Int","List.sort [ 2, 1 ]"),
 "lsortby":("List Int","List.sortBy negate [ 2, 1 ]"),
 "mmap":("Maybe Int","Maybe.map (\\i -> i * i) (Just 2)"),
 "fround":("List Int","List.map round [ 1.5, 2.5 ]"),
 "dict":("List ( String, Int )","Dict.toList (Dict.fromList [ ( \"a\", 1 ) ])"),
}
def one(a):
    b,n=a; ty,ex=CASES[n]; d=f"{W}/oneliners/{os.path.basename(b)}/{n}"; os.makedirs(d+"/src",exist_ok=True)
    open(d+"/src/Main.fmn","w").write(f"""module Main exposing (main)

import Dict
import Vector exposing (Vector)


value : {ty}
value =
    {ex}


main : Program () () ()
main =
    Platform.worker
        {{ init = \\_ -> ( Debug.log "value" value |> (\\_ -> ()), Cmd.none )
        , update = \\_ _ -> ( (), Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }}
""")
    json.dump(cterun.ELM_JSON, open(d+"/elm.json","w"))
    res=[]
    for off in "10":
        env={k:v for k,v in os.environ.items() if not k.startswith("FIRMIANA_")}; env.update(ELM_HOME=HOME,FIRMIANA_NO_CTE=off)
        p=subprocess.run(["timeout","100",b,"make","src/Main.fmn","--output=o%s.c"%off],cwd=d,env=env,capture_output=True,text=True)
        if p.returncode: res.append("MAKE "+(p.stdout+p.stderr)[-300:]); continue
        g=subprocess.run(["gcc","-std=c99","-ffp-contract=off","-w","-O0","o%s.c"%off,"-o","x"+off,"-lm"],cwd=d,capture_output=True,text=True)
        if g.returncode: res.append("GCC FAILS: "+next((l for l in g.stderr.splitlines() if "error" in l),"?")); continue
        r=subprocess.run(["timeout","20","./x"+off],cwd=d,capture_output=True,text=True); res.append((r.stdout+r.stderr).strip()+" exit %d"%r.returncode)
    return b,n,res
with ThreadPoolExecutor(2) as ex:
    for b,n,res in ex.map(one,[(b,n) for b in BINS for n in CASES]):
        if len(set(res))>1 or "FAILS" in res[0] or "MAKE" in res[0]: print(b,n,"| off:",res[0][:120],"| on:",res[1][:170])
    print("done", BINS, len(CASES))
