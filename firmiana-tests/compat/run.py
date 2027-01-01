#!/usr/bin/env python3
"""COMPAT-a: programs that failed in COMPAT-try (third-party code), as small cases, and a few of the programs themselves
(firmiana-tests/compat/programs/NAME, below).

Each case (firmiana-tests/compat/cases/NAME: elm.json, Main.elm in src/ or in ".", script.json) is built by bin/elm0193 (Elm's
index.html) and loaded in jsdom by firmiana-tools/dom/drive.mjs (mode page); then
  - js: the .elm project built by Firmiana gives Elm's index.html byte for byte, or differs only as listed in
    firmiana-tests/jsid-expect.txt (compat/NAME);
  - page: the project with .fmn files, `make` (the embedded WASM page): the same trace as Elm's page;
  - native: the .fmn project, `make --output=out/prog.c` and gcc -O2 (production code; --optimize refuses Debug): it builds; a worker prints Elm's console lines, a static view prints Elm's
    DOM; a browser program is built only (no page natively); COMPAT-FIX1: one marked "gui" (elm/file: no native executable) is
    built as a native .gui app, linked with a stub gui-native directory (as the guiapp step does).
Cases with a module in `deny` must give Elm's MODULE NOT FOUND report in a .fmn project (C1: Parser.Advanced of elm/parser 1.0.0).
The programs are copies (RP5 added elm-ui-form: examples/app/Form.elm of mdgriffith/elm-ui with its src/ modules; markdown:
examples/src/ElmUi.elm and SimpleHtml.elm of dillonkearns/elm-markdown with its src/ modules; visualization-bar:
examples/app/BarChart.elm of gampleman/elm-visualization with the modules of its src/ that it imports): ellie-graphicsvg is the project owner's own Ellie program, graphicsvg-tick is
src/Tests/TransformationTests.elm of MacCASOutreach/graphicsvg 9.0.0, visualization-pie is examples/app/PieChart.elm of
gampleman/elm-visualization with the modules of its src/ that it imports, elmui-table is examples/app/Table.elm of
mdgriffith/elm-ui 1.1.8; each LICENSE is next to the sources it covers.
Their packages come from the ELM_HOME, like those of the cases."""

import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(HERE, ".."))
import jsid_diff      # noqa: E402

CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
# compiled test programs run with a memory cap (systemd-run --user --scope, when there is one)
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]

# name: (kind, entry directory[, entry module (default Main)[, "gui"]])
CASES = {"parser100": ("worker", "src"), "dotsrc": ("worker", "."), "workerinit": ("worker", "src"), "polysort": ("worker", "src"),
         "static": ("static", "src"), "staticeq": ("static", "src"), "wrapsandbox": ("browser", "src"), "wrapelement": ("browser", "src"), "wrapapp": ("browser", "src"),
         # COMPAT-FIX1 (results/compat-measure/findings): elm/file's decoder without commands (a sandbox, an element with Cmd.none),
         # a property whose value is not a string (elm/virtual-dom 1.0.2), flags {}, a root module named as an overlay module, a
         # root outside the source directories, a Program value besides main's
         "filesandbox": ("browser", "src", "Main", "gui"), "fileelement": ("browser", "src", "Main", "gui"), "propbool": ("static", "src"),
         "emptyflags": ("browser", "src"), "clockroot": ("static", "src", "Clock"), "outsideroot": ("static", ".", "Demo"), "twomain": ("browser", "src"),
         # COMPAT-FIX2: more than 255 references in one heap object; large constants; a record as the argument of a polymorphic custom
         # type, matched in a lambda; an accessor in a list of columns, keyed by an extensible record; an array read and set through a
         # match; Html.Lazy with records and tuples; a decoder's constant of a recursive type with one field
         "widerecord": ("static", "src"), "widecon": ("static", "src"), "widespill": ("static", "src"), "biginit": ("static", "src"),
         "polymemory": ("browser", "src"), "rowkey": ("static", "src"), "viewarray": ("static", "src"), "lazyrecord": ("browser", "src", "Main", "gui"),
         "jsonrecursive": ("static", "src"),
         # INTEG-44: a polymorphic view in Html.Lazy whose argument is a record of another shape each time
         "lazyshape": ("browser", "src")}

# COMPAT-FIX2: these are built with FMN_STRICT_CHECKS=1 (an internal check that fails is an error, not a build without the pass), gcc
# and the compiler have SECONDS each, and the C program runs again with FMN_DROP_ALL under the address sanitizer
STRICT = {"widerecord", "widecon", "widespill", "biginit", "polymemory", "rowkey", "viewarray", "lazyrecord", "jsonrecursive", "lazyshape"}
# INTEG-44: a browser program also steps natively under the address sanitizer: (steps, the line that each draw logs)
STEPPED = {"lazyshape": (12, "drawn: ()")}
SECONDS = 90

# programs that build to the WASM page and natively: (kind, project directory below programs/NAME, entry), or
# (kind, project directory, entry, programs/ directory, script file or None) when several share a directory or the script differs
PROGRAMS = {"ellie-graphicsvg": ("browser", ".", "src/Main"),                  # A: GraphicSVG gameApp
            "graphicsvg-tick": ("browser", ".", "src/Main"),                   # A: GraphicSVG appWithTick
            "visualization-pie": ("browser", "examples", "app/PieChart"),      # C2
            "elmui-table": ("static", ".", "src/Table"),                       # static `main : Html msg`, msg keyed exactly
            # RP5 (row polymorphism slice 5: record patterns on extensible records)
            "elm-ui-form": ("browser", "examples", "app/Form"),                                         # mdgriffith/elm-ui examples/app/Form.elm
            "markdown-elmui": ("static", "examples", "src/ElmUi", "markdown", None),                     # dillonkearns/elm-markdown examples
            "markdown-simplehtml": ("browser", "examples", "src/SimpleHtml", "markdown", "script-simplehtml.json"),
            "visualization-bar": ("static", "examples", "app/BarChart", "visualization-bar", None)}     # gampleman/elm-visualization

DENY = {"parser100": "Parser.Advanced"}


def sh(cmd, cwd, env=None, timeout=600):
    try: p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired: return 124, "", "stopped after %d s: %s" % (timeout, " ".join(cmd[:4]))
    return p.returncode, p.stdout, p.stderr


def copy(src, dst, fmn):
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns("elm-stuff", "node_modules", "out", "log", "log_*", "script.json"), symlinks=True)
    gen = os.path.join(dst, "gen.py")           # COMPAT-FIX2: a case whose src/Main.elm is generated
    if os.path.exists(gen):
        os.makedirs(os.path.join(dst, "src"), exist_ok=True)
        subprocess.run([sys.executable, "-B", "gen.py"], cwd=dst, check=True)
    if fmn:
        for base, _, files in os.walk(dst):
            for f in files:
                if f.endswith(".elm"): os.rename(os.path.join(base, f), os.path.join(base, f[:-4] + ".fmn"))


def drive(html, script, cwd):
    return sh(CAP + ["node", "--max-old-space-size=2048", DRIVE, "page", html, "-", script], cwd)


def console(trace):
    return [o[2] for o in json.loads(trace)["outs"] if o[1] == "console" and not o[2].startswith("Compiled in DEV mode")]


# COMPAT-FIX1: a stub gui-native directory for the native .gui builds (firmiana-tests/guiapp/run.py, R4b): its main only packs
STUB_GUI = r"""
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include "fmn_host.h"
void *stub_program[] = { (void *)fmn_rx_start, (void *)fmn_rx_tick, (void *)fmn_rx_send, (void *)fmn_rx_event_send, (void *)fmn_rx_stop };
int main(int argc, char **argv) {
  FILE *o;
  if (argc != 7 || strcmp(argv[1], "pack") || strcmp(argv[3], "-o")) return 64;
  o = fopen(argv[4], "wb");
  if (o == NULL) return 73;
  fputs(argv[6], o);
  fclose(o);
  return chmod(argv[4], 0755) ? 74 : 0;
}
"""


def gui_firmiana(elm, work):
    """a copy of the compiler under test with a stub share/firmiana/gui-native beside it, made once"""
    pre = os.path.join(work, "gui prefix")
    exe, nd = os.path.join(pre, "bin", "fmn"), os.path.join(pre, "share", "firmiana", "gui-native")
    if not os.path.exists(exe):
        os.makedirs(os.path.dirname(exe)); os.makedirs(nd)
        shutil.copy(elm, exe)
        shutil.copy(os.path.join(REPO, "runtime", "fmn_host.h"), nd)
        with open(os.path.join(work, "stub.c"), "w") as f: f.write(STUB_GUI)
        for c in (["gcc", "-std=c99", "-fPIE", "-D_DEFAULT_SOURCE", "-I" + nd, "-c", os.path.join(work, "stub.c"), "-o", os.path.join(work, "stub.o")],
                  ["ar", "rcs", os.path.join(nd, "libfmngui.a"), os.path.join(work, "stub.o")]):
            subprocess.run(c, check=True, capture_output=True)
        with open(os.path.join(nd, "link.txt"), "w") as f: f.write("{dir}/libfmngui.a -lm\n")
    return exe


def case(name, kind, tree, sub, entry, script, elm, home, work, native="exe"):
    w = os.path.join(work, name)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    limit = 600
    if name in STRICT: env["FMN_STRICT_CHECKS"] = "1"; limit = SECONDS
    de, dj, df = (os.path.join(w, k) for k in ("elm", "js", "fmn"))
    copy(tree, de, False); copy(tree, dj, False); copy(tree, df, True)
    de, dj, df = (os.path.normpath(os.path.join(d, sub)) for d in (de, dj, df))
    if not script:
        script = os.path.join(w, "script.json")
        with open(script, "w") as f: f.write('{"until": 1000}\n')
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", entry + ".elm", "--output=index.html"], de, env)
    if rc != 0: return ["elm0193 failed: " + (out + err)[-600:]]
    rc, exp, err = drive("index.html", script, de)
    if rc != 0: return ["jsdom (Elm) failed: " + err[-600:]]
    bad = []
    rc, out, err = sh([elm, "make", entry + ".elm", "--output=index.html"], dj, env)
    if rc != 0: bad.append("js: make failed: " + (out + err)[-600:])
    else:
        theirs, ours = os.path.join(de, "index.html"), os.path.join(dj, "index.html")
        if open(theirs, "rb").read() != open(ours, "rb").read() and not jsid_diff.reason("compat/" + name, "dev", theirs, ours):
            bad.append("js: not Elm's index.html, and not a difference listed in jsid-expect.txt")
    rc, out, err = sh([elm, "make", entry + ".fmn"], df, env, limit)
    if rc != 0: bad.append("page: make failed: " + (out + err)[-1500:])
    else:
        rc, got, err = drive("index.html", script, df)
        if rc != 0 or got != exp: bad.append("page: exit %d, TRACE DIFFERS\n--- fmn\n%s--- elm\n%s%s" % (rc, got[:2000], exp[:2000], err[-600:]))
    if native == "gui":
        rc, out, err = sh([gui_firmiana(elm, work), "make", entry + ".fmn", "--output=out/prog.gui"], df, env)
    else:
        rc, out, err = sh([elm, "make", entry + ".fmn", "--output=out/prog.c"], df, env)
        if rc == 0: rc, out, err = sh(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "out/prog.c", "-o", "out/prog", "-lm"], df, env, limit)
    if rc != 0: bad.append("native: make failed: " + (out + err)[-1500:])
    elif kind != "browser":
        rc, out, err = sh(CAP + [os.path.join(df, "out", "prog")], df, timeout=60)
        if kind == "worker":
            got, want = (err + out).splitlines(), console(exp)
        else:
            snap = json.loads(exp)["snaps"][-1][1]           # "[title, url] body [controls]"; the body may hold blank lines
            body = snap[json.JSONDecoder().raw_decode(snap)[1]:]
            got, want = out.strip(), re.sub(r" \[[^\n]*\]$", "", body).strip()
        if rc != 0 or got != want: bad.append("native: exit %d\n--- fmn\n%r\n--- elm\n%r" % (rc, got, want))
        if name in STRICT: bad += sanitized(df, env, want)
    if rc == 0 and name in STEPPED: bad += stepped(df, env, *STEPPED[name])
    if name in DENY:
        p = os.path.join(df, entry + ".fmn")
        text = open(p).read()
        with open(p, "w") as f: f.write(re.sub(r"^(import .*)$", r"import %s\n\1" % DENY[name], text, count=1, flags=re.M))
        rc, out, err = sh([elm, "make", entry + ".fmn", "--output=out/deny.c"], df, env)
        if rc == 0 or "MODULE NOT FOUND" not in out + err: bad.append("deny: import %s was not refused: %s" % (DENY[name], (out + err)[-600:]))
    return bad


def sanitized(df, env, want):
    """the program with the address sanitizer and FMN_DROP_ALL: the same output, no object left at the end"""
    rc, out, err = sh(["gcc", "-std=c99", "-ffp-contract=off", "-O1", "-fsanitize=address,undefined", "-DFMN_DROP_ALL", "out/prog.c", "-o", "out/san", "-lm"], df, env, 300)
    if rc != 0: return ["sanitizer: gcc failed: " + (out + err)[-600:]]
    rc, out, err = sh(CAP + [os.path.join(df, "out", "san")], df, dict(env, ASAN_OPTIONS="detect_leaks=1"), timeout=120)
    if rc != 0 or out.strip() != want or " 0 bad, 0 live" not in err: return ["sanitizer: exit %d\n%r\n%s" % (rc, out[:600], err[-1200:])]
    return []


def stepped(df, env, steps, line):
    """the browser program's own diff, without a page: the first draw and `steps` updates (message 1); every one of them draws"""
    rc, out, err = sh(["gcc", "-std=c99", "-w", "-ffp-contract=off", "-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_DROP_ALL",
                       "-DFMN_STEP_TEST=%d" % steps, "-DFMN_STEP_TEST_MSG=1", "out/prog.c", "-o", "out/step", "-lm"], df, env, 300)
    if rc != 0: return ["steps: gcc failed: " + (out + err)[-600:]]
    rc, out, err = sh(CAP + [os.path.join(df, "out", "step")], df, dict(env, ASAN_OPTIONS="detect_leaks=1"), timeout=120)
    drawn = (out + err).splitlines().count(line)
    if rc != 0 or drawn != steps + 1 or " 0 bad, 0 live" not in err: return ["steps: exit %d, drawn %d times, not %d\n%s" % (rc, drawn, steps + 1, err[-1200:])]
    return []


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="default: a copy of elm-home-difftest/0.19.3")
    ap.add_argument("--only", help="comma separated case names")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("compat: SKIP (WASI_SDK_PATH is not set)"); return 0
    elm = os.path.abspath(a.elm)
    want = a.only.split(",") if a.only else None
    work = tempfile.mkdtemp(prefix="compat.", dir=os.environ.get("TMPDIR"))
    try:
        def private(src, tag):
            h = os.path.join(work, tag)
            os.makedirs(h)
            subprocess.run(["cp", "-r", "--reflink=auto", src, h], check=True)
            return os.path.join(h, os.path.basename(src.rstrip("/")))
        home = a.elm_home or private(os.path.join(WS, "elm-home-difftest", "0.19.3"), "home")
        jobs = []
        for n, spec in CASES.items():
            kind, sub = spec[:2]
            mod = spec[2] if len(spec) > 2 else "Main"
            d = os.path.join(HERE, "cases", n)
            if not os.path.isdir(d): continue
            s = os.path.join(d, "script.json")
            jobs.append((n, kind, d, ".", mod if sub == "." else sub + "/" + mod, s if os.path.exists(s) else None, home, spec[3] if len(spec) > 3 else "exe"))
        for n, spec in PROGRAMS.items():
            kind, sub, entry = spec[:3]
            pdir, sname = spec[3:] if len(spec) == 5 else (n, "script.json")
            d = os.path.join(HERE, "programs", pdir)
            jobs.append((n, kind, d, sub, entry, os.path.join(d, sname) if sname else None, home, "exe"))
        failed = total = 0
        for n, kind, tree, sub, entry, script, h, native in jobs:
            if want and n not in want: continue
            bad = case(n, kind, tree, sub, entry, script, elm, h, work, native)
            total += 1; failed += 1 if bad else 0
            print(("FAIL %s: %s" % (n, "\n  ".join(bad))) if bad else "ok   %s" % n, flush=True)
        print("compat: %d cases, %d failed" % (total, failed))
        return 1 if failed else 0
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)


if __name__ == "__main__":
    sys.exit(main())
