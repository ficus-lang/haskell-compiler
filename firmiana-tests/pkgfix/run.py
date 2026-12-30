#!/usr/bin/env python3
"""FIX-pkg1 (decision PKG-cov c, d): Regex.findAtMost/replaceAtMost/splitAtMost with a negative, zero and large n, and the dead ends
of an unclosed non-nestable multiComment, and Bytes.Decode.string on invalid UTF-8 (rev 374, 401; expected/BadUtf8.out is written by
gen_badutf8.js: Nothing or Just from elm0193, the characters from node's TextDecoder, where Elm gives other ones), on C and WASM.

Each program src/NAME.fmn is built by bin/elm0193 as NAME.elm (the reference, run under node) and by the Firmiana compiler to C (--no-rc,
--rc under ASan+UBSan with 0 live objects) and to WASM (wasmtime). The trace (node: stdout; C, WASM: stderr then stdout) must equal the
reference's byte for byte; a program with expected/NAME.out is compared with that file instead (a decided difference from Elm).

Static Html (static/src, rev 382, 383: custom property styles, textContent, form control state; static/expected for C where it differs) is compared with Elm's page in jsdom (firmiana-tools/dom).

  python3 firmiana-tests/pkgfix/run.py --elm B --elm-home H          WASM is skipped without WASI_SDK_PATH; exit 1 on any failure"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
RT = os.path.join(REPO, "targets", "c")
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
STATIC = ["CustomStyle", "CustomStyles", "TextContentProp", "Props", "Forms"]      # static Html mains (pkgfix/static)
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_STATS"]
PROGRAMS = ["AtMost", "Unclosed", "NotNestable", "Comments", "Closed", "BadUtf8"]


def run(cmd, cwd=None, env=None, limit=600):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=limit)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), FIRMIANA_HOME=os.path.abspath(a.elm_home))
    wasm = bool(os.environ.get("WASI_SDK_PATH"))
    wasmtime = os.environ.get("WASMTIME") or shutil.which("wasmtime") or os.path.expanduser("~/.wasmtime/bin/wasmtime")
    work = tempfile.mkdtemp(prefix="pkgfix-")
    ref, fmn = os.path.join(work, "elm"), os.path.join(work, "fmn")
    for d, ext in ((ref, ".elm"), (fmn, ".fmn")):
        os.makedirs(os.path.join(d, "src")); shutil.copy(os.path.join(HERE, "elm.json"), d)
        for p in PROGRAMS: shutil.copy(os.path.join(HERE, "src", p + ".fmn"), os.path.join(d, "src", p + ext))
    bad = total = 0

    def report(ok, what, detail=""):
        nonlocal bad, total
        total += 1; bad += 0 if ok else 1
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail))

    def same(what, r, want):
        got = r.stderr + r.stdout
        report(r.returncode == 0 and got == want, what, "exit %d\n--- got\n%s\n--- want\n%s" % (r.returncode, got.decode(errors="replace")[-1500:], want.decode()[-1500:]))

    for p in PROGRAMS:
        golden = os.path.join(HERE, "expected", p + ".out")
        if os.path.exists(golden):
            want = open(golden, "rb").read()
        else:
            js = os.path.join(work, p + ".js")
            b = run([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % p, "--output=" + js], cwd=ref, env=env)
            if b.returncode != 0: report(False, p + " reference builds", (b.stdout + b.stderr).decode()[-600:]); continue
            r = run(CAP + ["node", "-e", "require(process.argv[1]).Elm[process.argv[2]].init()", js, p])
            if r.returncode != 0 or not r.stdout: report(False, p + " reference runs", r.stderr.decode()[-600:]); continue
            want = r.stdout
        for flag in ("--no-rc", "--rc"):
            c = os.path.join(work, p + flag + ".c")
            b = run([elm, "make", "src/%s.fmn" % p, "--output=" + c, flag], cwd=fmn, env=env)
            if b.returncode != 0: report(False, "%s c %s compiles" % (p, flag), (b.stdout + b.stderr).decode()[-600:]); continue
            exe = c[:-2]
            b = run(["gcc", "-std=c99", "-ffp-contract=off", "-w"] + (SAN if flag == "--rc" else ["-O2"]) + ["-I", RT, c, "-o", exe, "-lm"])
            if b.returncode != 0: report(False, "%s c %s builds" % (p, flag), b.stderr.decode()[-600:]); continue
            r = run(CAP + [exe])
            if flag == "--rc":       # the FMN_STATS line is not part of the trace
                m = re.search(rb"FMN_STATS: [^\n]*\n", r.stderr)
                if not m or b" live 0 " not in m.group(0): report(False, p + " c --rc live 0", r.stderr.decode(errors="replace")[-600:]); continue
                r.stderr = re.sub(rb"FMN_STATS[^\n]*\n", b"", r.stderr)
            same("%s c %s" % (p, flag), r, want)
        if wasm:
            out = os.path.join(work, p + ".wasm")
            b = run([elm, "make", "src/%s.fmn" % p, "--target=wasm", "--output=" + out], cwd=fmn, env=env)
            if b.returncode != 0: report(False, p + " wasm builds", (b.stdout + b.stderr).decode()[-600:]); continue
            same(p + " wasm", run(CAP + [wasmtime, "run", out]), want)
    # static Html (rev 382): Elm's index.html in jsdom is the reference; the C program prints the same DOM, the WASM page the same trace
    sref, sfmn = os.path.join(work, "selm"), os.path.join(work, "sfmn")
    for d, ext in ((sref, ".elm"), (sfmn, ".fmn")):
        os.makedirs(os.path.join(d, "src")); shutil.copy(os.path.join(HERE, "static", "elm.json"), d)
        for p in STATIC: shutil.copy(os.path.join(HERE, "static", "src", p + ".fmn"), os.path.join(d, "src", p + ext))
    script = os.path.join(work, "script.json")
    with open(script, "w") as f: f.write('{"until": 1000}\n')

    def drive(d, html):
        return run(CAP + ["node", "--max-old-space-size=2048", DRIVE, "page", html, "-", script], cwd=d)

    for p in STATIC:
        html = p + ".html"
        b = run([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % p, "--output=" + html], cwd=sref, env=env)
        if b.returncode != 0: report(False, p + " reference builds", (b.stdout + b.stderr).decode()[-600:]); continue
        r = drive(sref, html)
        if r.returncode != 0: report(False, p + " reference runs (jsdom)", r.stderr.decode()[-600:]); continue
        trace = r.stdout
        body = (json.loads(trace)["snaps"][-1][1].split("\n\n") + [""])[1].strip()
        golden = os.path.join(HERE, "static", "expected", p + ".out")       # C only, where Elm's DOM has no HTML form (rev 383)
        if os.path.exists(golden): body = open(golden, encoding="utf-8").read().strip()
        for flag in ("--no-rc", "--rc"):
            c = os.path.join(work, p + flag + ".c")
            b = run([elm, "make", "src/%s.fmn" % p, "--output=" + c, flag], cwd=sfmn, env=env)
            if b.returncode != 0: report(False, "%s c %s compiles" % (p, flag), (b.stdout + b.stderr).decode()[-600:]); continue
            exe = c[:-2]
            b = run(["gcc", "-std=c99", "-ffp-contract=off", "-w"] + (SAN if flag == "--rc" else ["-O2"]) + ["-I", RT, c, "-o", exe, "-lm"])
            if b.returncode != 0: report(False, "%s c %s builds" % (p, flag), b.stderr.decode()[-600:]); continue
            r = run(CAP + [exe])
            ok = r.returncode == 0 and r.stdout.decode().strip() == body
            if flag == "--rc": ok = ok and re.search(rb"FMN_STATS: [^\n]* live 0 ", r.stderr) is not None
            report(ok, "%s c %s" % (p, flag), "exit %d\n--- got\n%s\n--- want\n%s\n%s" % (r.returncode, r.stdout.decode(), body, r.stderr.decode(errors="replace")[-600:]))
        if wasm:
            b = run([elm, "make", "src/%s.fmn" % p, "--target=wasm", "--output=" + html], cwd=sfmn, env=env)
            if b.returncode != 0: report(False, p + " wasm page builds", (b.stdout + b.stderr).decode()[-600:]); continue
            r = drive(sfmn, html)
            report(r.returncode == 0 and r.stdout == trace, p + " wasm page", "exit %d\n--- got\n%s\n--- want\n%s%s" % (r.returncode, r.stdout.decode()[-1500:], trace.decode()[-1500:], r.stderr.decode()[-600:]))
    shutil.rmtree(work, ignore_errors=True)
    print("pkgfix: %d checks, %d failed%s" % (total, bad, "" if wasm else " (WASM skipped: WASI_SDK_PATH is not set)"))
    return 1 if bad or not total else 0


if __name__ == "__main__":
    sys.exit(main())
