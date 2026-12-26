#!/usr/bin/env python3
"""REUSE2-REV: are the attack programs able to see a wrong uniqueness test? In the C of one program (all switches on) each
`if (X->rc == 1) {` of a drop specialization is replaced by `if (1) {` (a shared cell taken for a unique one), one site at a time;
the mutant is built with ASan + UBSan and run. Seen = it stops or prints something else. A site that is not seen is a cell
that the program never reaches while it is shared.    mutc.py SRC.fmn [--inner-only] [--step N]"""
import argparse, os, re, shutil, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rev


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("src"); ap.add_argument("--inner-only", action="store_true"); ap.add_argument("--step", type=int, default=1); ap.add_argument("--fn", help="only the tests in functions whose comment line matches this regular expression")
    ap.add_argument("--elm", default=os.path.join(rev.W, "bin", "elmficREUSE2a"))
    a = ap.parse_args()
    mod = os.path.splitext(os.path.basename(a.src))[0]
    work = os.path.join(rev.S, "c_" + mod); shutil.rmtree(work, ignore_errors=True); os.makedirs(os.path.join(work, "src"))
    shutil.copy(a.src, os.path.join(work, "src")); open(os.path.join(work, "elm.json"), "w").write(rev.ELM_JSON)
    env = dict(os.environ, ELM_HOME=os.path.join(rev.S, "home")); env.pop("FIRMIANA_HOME", None)
    c = os.path.join(work, "x.c")
    subprocess.run([a.elm, "make", "src/" + mod + ".fmn", "--output=" + c, "--rc"], cwd=work, env=env, check=True, capture_output=True)
    lines = open(c).read().split("\n")
    sites = [i for i, l in enumerate(lines) if re.match(r"^\s*if \(v_\w+->rc == 1\) \{$", l) and (not a.inner_only or "v__ct" in l)]
    if a.fn: sites = [i for i in sites if re.search(a.fn, next((lines[j] for j in range(i, 0, -1) if lines[j].startswith("/* c")), ""))]
    rt = os.path.join(rev.W, "targets", "c")
    flags = ["gcc", "-std=c99", "-ffp-contract=off", "-w", "-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-I", rt]

    def run(text, tag):
        p = os.path.join(work, tag + ".c"); open(p, "w").write(text); exe = os.path.join(work, tag)
        b = subprocess.run(flags + [p, "-o", exe, "-lm"], capture_output=True)
        if b.returncode != 0: return None
        try: r = subprocess.run([exe], capture_output=True, timeout=120)
        except subprocess.TimeoutExpired: return ("timeout", "")
        os.remove(exe); os.remove(p)
        return (r.returncode, r.stdout.decode("utf-8", "replace") + "".join(l + "\n" for l in r.stderr.decode("utf-8", "replace").splitlines() if "==" not in l[:3] and not l.startswith(("    #", "SUMMARY", "  ", "0x", "Shadow", "freed by", "previously", "READ", "WRITE"))))
    ref = run("\n".join(lines), "ref")
    if ref is None or ref[0] != 0: print("BAD: the unchanged program fails"); return 1
    seen = 0; missed = []
    chosen = sites[::a.step]
    for i in chosen:
        m = list(lines); m[i] = re.sub(r"if \(v_\w+->rc == 1\) \{", "if (1) {", m[i])
        got = run("\n".join(m), "m%d" % i)
        if got is not None and got != ref and (got[0] != 0 or got[1] != ref[1]): seen += 1
        else:
            fn = next((lines[j] for j in range(i, 0, -1) if lines[j].startswith("/* c")), "?")
            missed.append((i + 1, lines[i].strip(), fn[:70]))
    for x in missed: print("NOT SEEN line %d %s in %s" % x)
    print("%s: %d uniqueness tests (%d inner cells), %d tried, %d seen, %d not seen" % (mod, len(sites), sum(1 for i in sites if "v__ct" in lines[i]), len(chosen), seen, len(missed)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
