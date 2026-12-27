#!/usr/bin/env python3
"""rwparts.py IN_DIR OUT_DIR: rw.py for a divided program: the runtime part into program.h, the calls in every part"""
import os,re,shutil,sys
sys.argv,a=[sys.argv[0],"/dev/null","/dev/null"],sys.argv[1:]
src=open("/home/gordon/Documents/HaskellWork/FiccusDevel/ficcus-haskell-compiler-str4/firmiana-tests/strgrow/trial_rewrite.py").read()
W="/home/gordon/Documents/HaskellWork/FiccusDevel/ficcus-haskell-compiler-str4/runtime/"
# only the rewriting of the calls
body=src[src.index("n=dict("):src.index("# hand edits")].replace("s2=pat.sub(sub,s)","")
s=""; exec(body)
shutil.rmtree(a[1],ignore_errors=True); shutil.copytree(a[0],a[1],ignore=shutil.ignore_patterns("*.o"))
h=open(a[1]+"/program.h").read()
g=open(W+"fmn_strgrow.h").read().replace("static fmn_ref fmn_us_cs; ","/* */ ",1); u=open(W+"fmn_strgrow_us.h").read()
m=[m for m in re.finditer(r"^FMN_HID fmn_ref fmn_us_join\(fmn_ref sep, fmn_ref list\) ;\n\s*#endif\n",h,re.M)]; assert len(m)==1
h=h[:m[0].end()]+g+u+h[m[0].end():]; open(a[1]+"/program.h","w").write(h)
left=0
for f in sorted(os.listdir(a[1])):
    if f.startswith("part"):
        s=open(a[1]+"/"+f).read(); s=pat.sub(sub,s); left+=len(re.findall(r"\bfmn_str_append\(",s)); open(a[1]+"/"+f,"w").write(s)
print(n,"left borrowed",left)
