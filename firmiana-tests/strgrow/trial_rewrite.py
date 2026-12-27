#!/usr/bin/env python3
"""rw.py IN.c OUT.c: the compiler's part of STR-4 by hand: the runtime files of the worktree, and an operand of ++, cons, join that is dropped right after the call is consumed by it"""
import re, sys
W="/home/gordon/Documents/HaskellWork/FiccusDevel/ficcus-haskell-compiler-str4/runtime/"
s=open(sys.argv[1]).read()
# the check of fmn_rt.h
import subprocess
old=subprocess.run(["git","-C",W,"show","5ba440dda:runtime/fmn_rt.h"],capture_output=True,text=True,check=True).stdout
new=open(W+"fmn_rt.h").read()
i=old.index("static size_t fmn_check_object"); j=old.index("/* Call at the end of main (generated")
i2=new.index("/* STR-4: a string with room"); j2=new.index("/* Call at the end of main (generated")
if old[i:j] in s: s=s.replace(old[i:j],new[i2:j2])
else: print("rt.h part not found", file=sys.stderr)
def after(txt, fn, add):
    """add after the C function fn"""
    m=[m for m in re.finditer(r"^static [^\n;]*\b"+fn+r"\([^\n;]*\{", txt, re.M)]
    assert len(m)==1,(fn,len(m)); e=txt.index("\n}\n",m[0].end())+3
    return txt[:e]+add+txt[e:]
g=open(W+"fmn_strgrow.h").read(); u=open(W+"fmn_strgrow_us.h").read()
if "fmn_sv_suffix(fmn_ref s, int64_t from" in s: pass
s=after(s,"fmn_str_append",g)
if "static fmn_ref fmn_us_join(" in s: s=after(s,"fmn_us_join",u)
n=dict(l=0,r=0,lr=0,cons=0,join=0,kept=0)
norm=lambda e: re.sub(r"[()\s]","",e)
pat=re.compile(r"^(?P<ind> *)(?P<lhs>fmn_ref \w+ = )(?P<f>fmn_str_append|fmn_us_cons|fmn_us_join)\((?P<args>.*)\);\n(?P<drops>(?: *fmn_drop\([^\n]*\);\n)+)",re.M)
def split(a):
    d=0
    for k,c in enumerate(a):
        if c=="(":d+=1
        elif c==")":d-=1
        elif c=="," and d==0: return a[:k],a[k+1:].strip()
def alias(pos,v):
    """v = path of a struct, defined just above"""
    m=re.search(r"fmn_ref "+re.escape(v)+r" = (\([^\n;]*\)\.f\d+);\n",s[max(0,pos-400):pos]) if re.fullmatch(r"\w+",v) else None
    return norm(m.group(1)) if m else None
def sub(m):
    a,b=split(m["args"]); names=[(norm(x),y) for x,y in ((a,"l"),(b,"r"))]
    drops=m["drops"].splitlines(True); got=""; rest=[]
    al={norm(a):"l",norm(b):"r"}
    if norm(a)==norm(b): n["kept"]+=1; return m.group(0)
    for v,k in ((a,"l"),(b,"r")):
        p=alias(m.start(),v)
        if p: al[p]=k
    for d in drops:
        x=norm(re.match(r" *fmn_drop\((.*)\);",d).group(1)); k=al.get(x)
        if k and k not in got: got+=k
        else: rest.append(d)
    got="".join(sorted(got)); f=m["f"]
    if f=="fmn_us_cons": ok=got=="r"; name="fmn_us_cons_r"; key="cons"
    elif f=="fmn_us_join":
        if got!="r": ok=False
        else: ok=True
        name="fmn_us_join_l"; key="join"
    else: ok=got!=""; name="fmn_str_append_"+got; key=got
    if not ok: n["kept"]+=1; return m.group(0)
    n[key]+=1
    return m["ind"]+m["lhs"]+name+"("+m["args"]+");\n"+"".join(rest)
s2=pat.sub(sub,s)
# hand edits for the loops: the parameter becomes owned (the update rule, and concat inlined)
for a,b in [("f56_lambda","v_acc")]:
    k=s2.find("fmn_ref v_rc_003 = fmn_str_append_r(v_acc, v_rc_002);") if "Loops.lambda@43:17" in s2 else -1
    if k>=0:
        s2=s2.replace("fmn_ref v_rc_003 = fmn_str_append_r(v_acc, v_rc_002);","fmn_ref v_rc_003 = fmn_str_append_lr(v_acc, v_rc_002);")
        assert s2.count("      fmn_drop(v__lf_acc_k1);\n")==1
        s2=s2.replace("      fmn_drop(v__lf_acc_k1);\n","")
        o="  fmn_ref v_rc_001 = f59_concat(v_rc_000);\n  fmn_drop(v_rc_000);\n"; assert o in s2
        s2=s2.replace(o,"  fmn_ref v_rc_001 = fmn_us_join_l(((fmn_ref)&fmn_slit14695981039346656037), v_rc_000);\n")
open(sys.argv[2],"w").write(s2); print(n, "left borrowed", len(re.findall(r"= fmn_str_append\(|return fmn_str_append\(",s2)))
