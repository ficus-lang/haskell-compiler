#!/usr/bin/env python3
"""REUSE2-REV: one MT program (Concurrent.spawn), each setting of the REUSE-2 switches: gcc -O2 with FMN_WORKERS 0 and 4 (several
runs), ThreadSanitizer, ASan + UBSan + FMN_CHECK, and -DFMN_DROP_ALL (reported apart: PT1-REV found it stops MT programs of the
base compiler too). One output expected.   revmt.py SRC.fmn [--only all,off] [--runs N]"""
import argparse, os, shutil, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rev


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("src"); ap.add_argument("--only", default="all,noA,noB,off"); ap.add_argument("--runs", type=int, default=6)
    ap.add_argument("--elm", default=os.path.join(rev.W, "bin", "elmficREUSE2a"))
    a = ap.parse_args()
    mod = os.path.splitext(os.path.basename(a.src))[0]
    work = os.path.join(rev.S, "m_" + mod); shutil.rmtree(work, ignore_errors=True); os.makedirs(os.path.join(work, "src"))
    shutil.copy(a.src, os.path.join(work, "src")); open(os.path.join(work, "elm.json"), "w").write(rev.ELM_JSON)
    home = os.path.join(rev.S, "home"); rt = os.path.join(rev.R, "targets", "c")
    outs = {}; bad = 0; dropall = []
    for name in a.only.split(","):
        env = dict(os.environ, ELM_HOME=home, **rev.CONFIGS[name]); env.pop("FIRMIANA_HOME", None)
        c = os.path.join(work, name + ".c")
        p = subprocess.run([a.elm, "make", "src/" + mod + ".fmn", "--output=" + c, "--rc"], cwd=work, env=env, capture_output=True)
        if p.returncode != 0:
            print("FAIL %s: compiler: %s" % (name, (p.stdout + p.stderr).decode()[-500:])); bad += 1; continue
        text = open(c).read()
        if not text.startswith("#define FMN_RC 1\n#define FMN_MT 1") and "#define FMN_MT 1" not in text[:200]:
            print("FAIL %s: not an MT program" % name); bad += 1
        for tag, flags, workers, runs in (("o2", ["-O2"], ("0", "4"), a.runs), ("stats", ["-O2", "-DFMN_STATS"], ("4",), 1),
                                          ("tsan", ["-O1", "-g", "-fsanitize=thread", "-DFMN_NO_POOL"], ("4",), 3),
                                          ("tsanpool", ["-O1", "-g", "-fsanitize=thread"], ("4",), 3),
                                          ("asan", ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_CHECK"], ("0", "4"), 2),
                                          ("check", ["-O2", "-DFMN_CHECK"], ("4",), 3),
                                          ("dropall", ["-O2", "-DFMN_DROP_ALL"], ("0", "4"), 2)):
            exe = os.path.join(work, name + "_" + tag)
            b = subprocess.run(["gcc", "-std=c99", "-ffp-contract=off", "-w", *flags, "-I", rt, c, "-o", exe, "-lm", "-pthread"], capture_output=True)
            if b.returncode != 0:
                print("FAIL %s %s: gcc: %s" % (name, tag, b.stderr.decode()[-400:])); bad += 1; continue
            for w in workers:
                for i in range(runs):
                    try:
                        r = subprocess.run([exe], capture_output=True, timeout=600, env=dict(os.environ, FMN_WORKERS=w, ASAN_OPTIONS="detect_leaks=0"))
                    except subprocess.TimeoutExpired:
                        print("FAIL %s %s workers %s: timeout" % (name, tag, w)); bad += 1; continue
                    err = r.stderr.decode("utf-8", "replace")
                    lines = [l for l in err.splitlines() if not l.startswith(("FMN_STATS", "FMN_DROP_ALL"))]
                    if tag == "dropall":
                        dropall.append((name, w, r.returncode, [l for l in err.splitlines() if l.startswith("FMN_DROP_ALL")][-1:] ))
                        if r.returncode != 0: continue
                    elif r.returncode != 0:
                        print("FAIL %s %s workers %s: exit %d: %s" % (name, tag, w, r.returncode, err[-1200:])); bad += 1; continue
                    if tag == "stats" and i == 0: print("  %-4s %s" % (name, [l for l in err.splitlines() if l.startswith("FMN_STATS")][-1:]))
                    outs.setdefault(r.stdout.decode() + "\n".join(lines), []).append((name, tag, w))
            os.remove(exe)
    if len(outs) != 1:
        bad += 1; print("FAIL: %d outputs" % len(outs))
        for i, (o, who) in enumerate(outs.items()): open(os.path.join(work, "out%d.txt" % i), "w").write(o); print("  out%d.txt %s" % (i, sorted(set(who))[:8]))
    else: open(os.path.join(work, "out.txt"), "w").write(list(outs)[0])
    print("  FMN_DROP_ALL runs (name, workers, exit, last line): %s" % dropall)
    print("%s %s (MT): %d problems, %d runs with one output" % ("ok  " if bad == 0 else "BAD ", mod, bad, sum(len(v) for v in outs.values())))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
