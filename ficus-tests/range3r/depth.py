#!/usr/bin/env python3
"""depth.py -- RANGE-3 review (S1): how deep a recursion through a guarded loop gets (`far` of C17CallBack) before the stack ends, with the guard
on and off: WASM under wasmtime's default stack, and native. A report, no check.   python3 depth.py --elm BIN --elm-home DIR"""
import argparse, os, re, subprocess, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); a = ap.parse_args()
B = os.path.abspath(a.elm); HOME = os.path.abspath(a.elm_home)
import json, run as R
tmp = tempfile.TemporaryDirectory(prefix="range3r-depth-"); os.chdir(tmp.name); os.mkdir("src"); json.dump(R.ELM_JSON, open("elm.json", "w"))
src=open(os.path.join(HERE, "cases", "C17CallBack.fic")).read()
cap=lambda t:["systemd-run","--user","--scope","-q","-p","MemoryMax=10G","-p","MemorySwapMax=0","--","timeout",str(t)]
def put(n): open("src/Main.fic","w").write(re.sub(r"report _ =\n.*?\n    \]\n","report _ =\n    [ show \"far\" (far %d (vec 3))\n    ]\n"%n,src,flags=re.S))
def comp(g,out,*f): subprocess.run(cap(120)+[B,"make","src/Main.fic","--output="+out,"--rc",*f],env=dict(os.environ,ELM_HOME=HOME,FICUS_NO_RANGEGUARD=g),capture_output=True,check=True)
def bis(ok,lo,hi):
    while hi-lo>max(1,lo//100):
        m=(lo+hi)//2
        if ok(m): lo=m
        else: hi=m
    return lo
for g in "01":
    def w(n):
        put(n); comp(g,"m.wasm","--target=wasm"); return subprocess.run(cap(60)+["wasmtime","m.wasm"],capture_output=True).returncode==0
    print("wasm guard-off=%s deepest far: %d"%(g,bis(w,100,4000)),flush=True)
for cc,o in (("gcc","-O2"),("clang","-O2"),("gcc","-O0"),("tcc","")):
    r=[]
    for g in "01":
        put(7777777); comp(g,"n.c"); c=open("n.c").read(); assert c.count("7777777")>=1
        open("n2.c","w").write("#include <stdlib.h>\n"+c.replace("INT64_C(7777777)",'((int64_t)atoll(getenv("DEPTH")))'))
        subprocess.run([x for x in [cc,"-std=gnu99",o,"-w","n2.c","-o","n2","-lm","-lpthread"] if x],check=True)
        def nat(n): return subprocess.run(cap(60)+["./n2"],capture_output=True,env=dict(os.environ,DEPTH=str(n),FIC_STACK_MB="8")).returncode==0
        r.append(bis(nat,10,3000000))
    print("%s %s deepest far with the guard %d, without %d"%(cc,o,*r),flush=True)
