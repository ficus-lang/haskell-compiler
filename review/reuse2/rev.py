#!/usr/bin/env python3
"""REUSE2-REV: compile one .fmn program with every setting of the three REUSE-2 switches and run each C text
under ASan+UBSan and under FMN_CHECK + FMN_DROP_ALL + FMN_STATS; the outputs must be equal across the settings
(and to --expect FILE when given), no sanitizer report, 0 live objects.

  rev.py SRC.fmn [--mt] [--cc gcc,clang] [--only all,off] [--expect FILE] [--mutate nK] [--keep]
Run it inside one systemd-run scope (MemoryMax). Scratch: $S (default ~/claude-tmp/reuse2rev)."""
import argparse, hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
R = os.path.abspath(os.path.join(HERE, "..", ".."))
W = os.path.abspath(os.path.join(R, ".."))
S = os.environ.get("S") or os.path.expanduser("~/claude-tmp/reuse2rev")
CONFIGS = {
    "all": {},
    "noD": {"FIRMIANA_NO_VOLATILE_LOADS": "1"},
    "noA": {"FIRMIANA_NO_REUSE_TREES": "1"},
    "noB": {"FIRMIANA_BORROW_REUSE": "0"},
    "noAB": {"FIRMIANA_NO_REUSE_TREES": "1", "FIRMIANA_BORROW_REUSE": "0"},
    "off": {"FIRMIANA_NO_VOLATILE_LOADS": "1", "FIRMIANA_NO_REUSE_TREES": "1", "FIRMIANA_BORROW_REUSE": "0"},
}
ELM_JSON = open(os.path.join(R, "firmiana-tests", "reusetree", "elm.json")).read()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src"); ap.add_argument("--mt", action="store_true"); ap.add_argument("--cc", default="gcc,clang")
    ap.add_argument("--only", default=",".join(CONFIGS)); ap.add_argument("--expect"); ap.add_argument("--mutate")
    ap.add_argument("--elm", default=os.path.join(W, "bin", "elmficREUSE2a")); ap.add_argument("--keep", action="store_true")
    ap.add_argument("--no-san", action="store_true"); ap.add_argument("--args", default="")
    a = ap.parse_args()
    mod = os.path.splitext(os.path.basename(a.src))[0]
    work = os.path.join(S, "w_" + mod + ("_mt" if a.mt else ""))
    shutil.rmtree(work, ignore_errors=True); os.makedirs(os.path.join(work, "src"))
    shutil.copy(a.src, os.path.join(work, "src"))
    for extra in os.listdir(os.path.dirname(os.path.abspath(a.src))):
        if extra.endswith(".fmn") and extra != os.path.basename(a.src) and extra.startswith("Lib"):
            shutil.copy(os.path.join(os.path.dirname(os.path.abspath(a.src)), extra), os.path.join(work, "src"))
    open(os.path.join(work, "elm.json"), "w").write(ELM_JSON)
    home = os.path.join(S, "home")
    if not os.path.isdir(home):
        os.makedirs(home); subprocess.run(["cp", "-r", "--reflink=auto", os.path.join(W, "elm-home-difftest", "0.19.3"), home], check=True)
    rt = os.path.join(R, "targets", "c")
    bad = 0; outs = {}; stats = {}
    for name in a.only.split(","):
        env = dict(os.environ, ELM_HOME=home, **CONFIGS[name])
        env.pop("FIRMIANA_HOME", None)
        if a.mt: env["FIRMIANA_MT"] = "1"
        if a.mutate: env["FIRMIANA_RC_MUTATE"] = a.mutate
        c = os.path.join(work, name + ".c")
        p = subprocess.run([a.elm, "make", "src/" + mod + ".fmn", "--output=" + c, "--rc"], cwd=work, env=env, capture_output=True)
        if p.returncode != 0:
            print("FAIL %s %s: compiler exit %d: %s" % (mod, name, p.returncode, (p.stdout + p.stderr).decode()[-600:])); bad += 1; continue
        text = open(c, encoding="utf-8", errors="replace").read()
        body = text[text.rfind("fmn_format.h"):] if False else text
        stats[name] = {"vol": body.count(" volatile *)&"), "reuse": len(re.findall(r"if \(rc_\d+ != NULL\) \{", body)), "sha": hashlib.sha256(text.encode()).hexdigest()[:8]}
        for cc in a.cc.split(","):
            builds = [("chk", ["-O2", "-DFMN_CHECK", "-DFMN_DROP_ALL", "-DFMN_STATS"])]
            if not a.no_san:
                builds.append(("san", ["-O1", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL"] + (["-fuse-ld=bfd"] if cc == "clang" else ["-Wno-maybe-uninitialized"])))
            for kind, flags in builds:
                exe = os.path.join(work, "%s_%s_%s" % (name, cc, kind))
                b = subprocess.run([cc, "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", *flags, "-I", rt, c, "-o", exe, "-lm"] + (["-pthread"] if a.mt else []), capture_output=True)
                if b.returncode != 0 or b.stderr:
                    print("FAIL %s %s %s %s: C compiler: %s" % (mod, name, cc, kind, b.stderr.decode()[-500:])); bad += 1
                    if b.returncode != 0: continue
                try:
                    r = subprocess.run([exe] + a.args.split(), capture_output=True, timeout=300)
                except subprocess.TimeoutExpired:
                    print("FAIL %s %s %s %s: timeout" % (mod, name, cc, kind)); bad += 1; continue
                err = r.stderr.decode("utf-8", "replace")
                out = r.stdout.decode("utf-8", "replace") + "".join(l + "\n" for l in err.splitlines() if not l.startswith(("FMN_STATS", "FMN_DROP_ALL")) and kind == "chk")
                outs.setdefault(out if kind == "chk" else r.stdout.decode("utf-8", "replace") + "".join(l + "\n" for l in err.splitlines() if not l.startswith(("FMN_STATS", "FMN_DROP_ALL")) and "==" not in l[:3]), []).append((name, cc, kind))
                if r.returncode != 0:
                    print("FAIL %s %s %s %s: exit %d: %s" % (mod, name, cc, kind, r.returncode, err[-900:])); bad += 1; continue
                if kind == "chk":
                    if " 0 bad, 0 live" not in err:
                        print("FAIL %s %s %s: FMN_DROP_ALL: %s" % (mod, name, cc, err[-300:])); bad += 1
                    m = [l for l in err.splitlines() if l.startswith("FMN_STATS")]
                    if cc == "gcc" and m: stats[name]["stats"] = m[-1]
                    if m and " live 0 " not in m[-1]:
                        print("FAIL %s %s %s: live objects: %s" % (mod, name, cc, m[-1])); bad += 1
                os.remove(exe)
    if len(outs) > 1:
        bad += 1; print("FAIL %s: %d different outputs" % (mod, len(outs)))
        for i, (o, who) in enumerate(outs.items()):
            open(os.path.join(work, "out%d.txt" % i), "w").write(o); print("  out%d.txt: %s" % (i, who))
    if a.expect and outs:
        want = open(a.expect, encoding="utf-8").read()
        if any(o != want for o in outs):
            bad += 1; print("FAIL %s: output differs from %s" % (mod, a.expect))
    if outs: open(os.path.join(work, "out.txt"), "w").write(list(outs)[0])
    for name, st in stats.items():
        print("  %-5s C %s  volatile loads %3d  reuse sites %3d  %s" % (name, st["sha"], st["vol"], st["reuse"], st.get("stats", "")))
    print("%s %s%s: %s" % ("ok  " if bad == 0 else "BAD ", mod, " (MT)" if a.mt else "", "%d problems" % bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
