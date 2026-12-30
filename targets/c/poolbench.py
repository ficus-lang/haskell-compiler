import subprocess,re,sys,os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
progs=['fibonacci','hamming','hamvec','hamheap','bintree','sievestream','sievepq','wordfreq','mandel','nbody']
W="-std=c99 -pedantic -Wall -Wextra -Wno-unused-function -ffp-contract=off -O2".split()
def ms(txt):
    m=re.findall(r'(\d+) milliseconds',txt)
    return sum(int(x) for x in m) if m else None
rows=[]
for p in progs:
    res={}
    for var,flags in (('malloc',['-DFIC_NO_POOL']),('pool',[])):
        exe=f'/tmp/pb_{p}_{var}'
        r=subprocess.run(['gcc']+W+flags+[p+'.c','-o',exe,'-lm'],capture_output=True,text=True)
        if r.returncode: print(p,var,'BUILD FAIL',r.stderr[:300]); continue
        best=None; out=None
        for _ in range(3):
            o=subprocess.run([exe],capture_output=True,text=True)
            if o.returncode: print(p,var,'rc',o.returncode)
            t=ms(o.stdout)
            lines=[l for l in o.stdout.replace('\r','').split('\n') if not (l.startswith('(') and 'milliseconds' in l)]
            if t is not None and (best is None or t<best): best=t
            out=lines
        res[var]=(best,out,o.stdout.strip().split('\n')[-1])
    if len(res)==2:
        same=res['malloc'][1]==res['pool'][1]
        rows.append((p,res['malloc'][0],res['pool'][0],same))
print(f"{'program':12} {'malloc ms':>10} {'pool ms':>9} {'speedup':>8}  same output")
for p,a,b,s in rows:
    print(f"{p:12} {str(a):>10} {str(b):>9} {(a/b if a and b else 0):8.2f}  {s}")
