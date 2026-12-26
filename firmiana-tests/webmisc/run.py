#!/usr/bin/env python3
"""WEB-misc (docs/WEB-KERNELS-AUDIT.md section 2): Url.percentEncode/percentDecode, Bytes.getHostEndianness, Time.here and getZoneName
on C, compared with Elm 0.19.3, and the refusal of --debug with --output=NAME.c.

Each program in webmisc/src/*.fmn is its own Elm reference: --goldens copies it to a scratch project as .elm, compiles it with the
reference compiler and runs it under node with effects2/ref/run.js in the case's environment; the output is expected/wm_<case>.out.
A check compiles the program --rc (gcc -O2, ASan + UBSan without the pool, -DFMN_DROP_ALL; FMN_STATS live 0) and --no-rc (-O2) and
compares stdout byte for byte. The zone cases use zones without daylight saving time, so the offset at FMN_TIME (C) equals the offset
now (node), and only zones whose IANA name node gives unchanged (C returns the IANA name; node 21.5 gives ICU's legacy names for
145 renamed zones, docs/WEB-KERNELS-AUDIT.md section 5).

  python3 firmiana-tests/webmisc/run.py --elm B --elm-home H [--only a,b]          exit 1 on any failure
  python3 firmiana-tests/webmisc/run.py --goldens --ref bin/elm0193 --elm-home H   writes expected/wm_*.out"""
import argparse, os, re, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
TESTS_DIR = os.path.dirname(HERE)
RT = os.path.join(TESTS_DIR, "..", "..", "targets", "c")
RUNJS = os.path.join(TESTS_DIR, "effects2", "ref", "run.js")
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
T = {"FMN_TIME": "1700000000000"}

# case: (program, environment, what it tests)
TESTS = {
    "url": ("WmUrl", {}, "percentEncode (reserved, unreserved, controls, non-ASCII, astral), percentDecode (valid, malformed %, invalid UTF-8: Nothing), round trips"),
    "endian": ("WmEndian", {}, "getHostEndianness = LE, a binding: the order of messages and logs equals Elm's"),
    "zone-utc": ("WmZone", dict(T, TZ="UTC"), "here and getZoneName, TZ=UTC"),
    "zone-etcutc": ("WmZone", dict(T, TZ="Etc/UTC"), "here and getZoneName, Etc/UTC gives \"UTC\" as under node"),
    "zone-colombo": ("WmZone", dict(T, TZ="Asia/Colombo"), "here and getZoneName, +05:30"),
    "zone-eucla": ("WmZone", dict(T, TZ="Australia/Eucla"), "here and getZoneName, +08:45"),
    "zone-regina": ("WmZone", dict(T, TZ="America/Regina"), "here and getZoneName, -06:00"),
    "zone-gmt5": ("WmZone", dict(T, TZ="Etc/GMT+5"), "here and getZoneName, Etc/GMT+5 (-05:00)"),
}
# goldens for the WASM reactor only (wasmports/run.py): the zone comes from the host's Intl, so a renamed zone gives ICU's name as in
# Elm; native C gives the IANA name (audit section 5) and does not run these
WASM_ONLY = {
    "zone-kolkata": ("WmZone", dict(T, TZ="Asia/Kolkata"), "WASM: here and getZoneName from Intl, \"Asia/Calcutta\" as Elm under node"),
}


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, **kw)


def golden_path(case):
    return os.path.join(TESTS_DIR, "expected", "wm_%s.out" % case)


def goldens(a, cases):
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    proj = os.path.join(tmp, "ref"); os.makedirs(os.path.join(proj, "src"))
    shutil.copy(os.path.join(HERE, "elm.json"), proj)
    bad = 0
    built = {}
    for case in cases:
        prog, env, _ = TESTS[case] if case in TESTS else WASM_ONLY[case]
        if prog not in built:
            shutil.copy(os.path.join(HERE, "src", prog + ".fmn"), os.path.join(proj, "src", prog + ".elm"))
            js = os.path.join(tmp, prog + ".js")
            p = run([os.path.abspath(a.ref), "make", "src/%s.elm" % prog, "--output=" + js], cwd=proj, env=dict(os.environ, ELM_HOME=a.elm_home))
            if p.returncode != 0:
                print("FAIL %s: the reference compiler: %s" % (case, (p.stdout + p.stderr).decode()[-400:])); bad += 1; continue
            built[prog] = js
        r = run(["node", RUNJS, built[prog], prog], env=dict(os.environ, **env), timeout=600)
        out = r.stdout.decode()
        open(golden_path(case), "w").write(out)
        print("golden %s: %d lines%s" % (case, out.count("\n"), "" if r.returncode == 0 else " (node exit %d)" % r.returncode))
    shutil.rmtree(tmp, ignore_errors=True)
    return bad


def check(a, cases):
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    d = os.path.join(tmp, "webmisc"); shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "__pycache__", "run.py"))
    menv = dict(os.environ, ELM_HOME=a.elm_home)
    bad = 0

    def report(ok, what, detail=""):
        nonlocal bad
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail)); bad += 0 if ok else 1

    exes = {}
    for case in cases:
        prog, env, _ = TESTS[case]
        want = open(golden_path(case)).read()
        for flag in ("--rc", "--no-rc"):
            c = os.path.join(tmp, prog + flag + ".c")
            if not os.path.exists(c):
                p = run([os.path.abspath(a.elm), "make", "src/%s.fmn" % prog, "--output=" + c, flag], cwd=d, env=menv)
                if p.returncode != 0:
                    report(False, "%s %s compiles" % (prog, flag), (p.stdout + p.stderr).decode()[-400:]); continue
            for tag, cf in ((("O2", ["-O2"]), ("san", SAN), ("dropall", ["-O1", "-DFMN_DROP_ALL"])) if flag == "--rc" else (("O2", ["-O2"]),)):
                exe = os.path.join(tmp, prog + flag + tag)
                if exe not in exes:
                    b = run(["gcc", "-std=c99", "-ffp-contract=off", "-w", *cf, "-DFMN_STATS", "-I", RT, c, "-o", exe, "-lm"])
                    exes[exe] = b
                b = exes[exe]
                if b.returncode != 0:
                    report(False, "%s %s %s builds" % (case, flag, tag), b.stderr.decode()[-300:]); continue
                r = run([exe], env=dict(os.environ, **env), timeout=600)
                out, err = r.stdout.decode(), r.stderr.decode()
                live = re.search(r"FMN_STATS: allocs \d+ live (\d+)", err)
                ok = r.returncode == 0 and out == want
                if flag == "--rc": ok = ok and live is not None and live.group(1) == "0"
                if tag == "dropall": ok = ok and re.search(r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free", err) is not None
                report(ok, "%s %s %s: output = Elm%s" % (case, flag, tag, ", live 0" if flag == "--rc" else ""),
                       "exit %d\n--- got\n%s\n--- stderr\n%s" % (r.returncode, out[-600:], err[-600:]))

    # --debug: refused with --output=NAME.c, kept for JavaScript (Elm's Debugger)
    if not a.only:
        p = run([os.path.abspath(a.elm), "make", "src/WmUrl.fmn", "--debug", "--output=" + os.path.join(tmp, "dbg.c")], cwd=d, env=menv)
        text = (p.stdout + p.stderr).decode()
        report(p.returncode != 0 and "DEBUG WITH C OUTPUT" in text and "only for JavaScript and HTML output" in text
               and not os.path.exists(os.path.join(tmp, "dbg.c")), "--debug --output=NAME.c refused", text[-400:])
        p = run([os.path.abspath(a.elm), "make", "src/WmUrl.fmn", "--debug", "--output=" + os.path.join(tmp, "dbg.js")], cwd=d, env=menv)
        report(p.returncode == 0 and os.path.exists(os.path.join(tmp, "dbg.js")), "--debug --output=NAME.js still builds (Elm's debug mode)", (p.stdout + p.stderr).decode()[-400:])
    shutil.rmtree(tmp, ignore_errors=True)
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm"); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--goldens", action="store_true"); ap.add_argument("--ref")
    ap.add_argument("--only")
    a = ap.parse_args()
    cases = [n for n in TESTS if not a.only or n in a.only.split(",")]
    bad = goldens(a, cases + [n for n in WASM_ONLY if not a.only or n in a.only.split(",")]) if a.goldens else check(a, cases)
    print("webmisc: %d cases, %s" % (len(cases), "%d failures" % bad if bad else "all ok"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
