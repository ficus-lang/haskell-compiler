#!/usr/bin/env python3
"""assets.py --compiler FIRMIANA --out FILE.c [--work DIR]
WIN-D4b3 (docs/notes/WIN-D4B.md): the files of `reactor`'s own pages as C arrays for the self-hosted compiler (t5_asset in
kernel/Terminal/Develop/StaticFiles.fmn), so that `fmn` stays one file. As the Haskell compiler's Template Haskell
(Develop.StaticFiles, Develop.StaticFiles_TH): the four files of reactor/assets, and elm.js, reactor/src (NotFound, Errors, Index)
made by FIRMIANA with --optimize in a copy of reactor/ (the same bytes as Generate.prod: checked by reactorcmds.py). The packages of
reactor/elm.json come from the package home of the environment (ELM_HOME or FIRMIANA_HOME, else ~/.firmiana), as for the Haskell build.
The order of FILES is the number in StaticFiles.fmn. e1build.py, winbuild.py and fixedpoint.py link the file.
PG-3: then the files of `playground`'s page (PLAYGROUND, from firmiana-tools/pg/local; numbers 5 on, as in
kernel/Terminal/Playground/Assets.fmn and terminal/src/Playground/Assets.hs)."""
import argparse, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
REACTOR = os.path.join(ROOT, "reactor")
FILES = ["assets/favicon.ico", "elm.js", "assets/styles.css", "assets/source-code-pro.ttf", "assets/source-sans-pro.ttf"]
PLAYGROUND_DIR = os.path.join(HERE, "..", "pg", "local")
PLAYGROUND = ['index.html', 'style.css', 'page.js', 'vendor/codemirror.js', 'js/glue.mjs', 'js/backend.mjs', 'js/run.mjs', 'js/share.mjs', 'js/store.mjs', 'js/files.mjs', 'js/zip.mjs', 'js/disk.mjs', 'examples/index.json', 'examples/counter.elm', 'examples/vector.fmn', 'examples/type-error.elm', 'js/guard.mjs', 'firmiana-icon-32.png', 'firmiana-icon-180.png']


def build_elm_js(compiler, work):
    d = os.path.join(work, "reactor")
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(REACTOR, d, ignore=shutil.ignore_patterns("elm-stuff"))
    out = os.path.join(work, "elm.js")
    if os.path.exists(out): os.remove(out)
    p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "900",
                        os.path.abspath(compiler), "make", "--optimize", "src/NotFound.elm", "src/Errors.elm", "src/Index.elm", "--output=" + out],
                       cwd=d, capture_output=True, text=True, errors="replace")
    if p.returncode or not os.path.exists(out):
        sys.exit("assets.py: the front end of reactor did not compile (exit %d):\n%s" % (p.returncode, (p.stdout + p.stderr)[-4000:]))
    return out


def c_string(data):
    """a C string literal in lines of about 100 bytes: printable ASCII as it is, the rest octal"""
    lines, line = [], []
    width = 0
    for i, b in enumerate(data):
        if b in (34, 92): s = "\\" + chr(b)
        elif 32 <= b < 127 and b != 63: s = chr(b)     # no '?' (trigraphs)
        else: s = "\\%03o" % b                          # always three digits: a digit after it is not a part of it
        line.append(s); width += len(s)
        if width >= 100:
            lines.append('"' + "".join(line) + '"'); line, width = [], 0
    if line or not lines: lines.append('"' + "".join(line) + '"')
    return "\n  ".join(lines)


def write_c(contents, out):
    parts = ["/* Written by firmiana-tools/t5/assets.py (WIN-D4b3, PG-3): the files of reactor's and playground's pages. Do not edit. */",
             "#include <stddef.h>", "#include <stdint.h>", '#include "fmn_ffi.h"', "",
             "fmn_ffi_vec t5_io_to_vector(const uint8_t *data, size_t len);", ""]
    for n, (name, data) in enumerate(contents):
        parts.append("/* %s, %d bytes */" % (name, len(data)))
        parts.append("static const char asset%d[%d] =\n  %s;" % (n, len(data) + 1, c_string(data)))
        parts.append("")
    parts.append("fmn_ffi_vec t5_asset(int64_t which) {")
    parts.append("  switch (which) {")
    for n, (_, data) in enumerate(contents):
        parts.append("  case %d: return t5_io_to_vector((const uint8_t *)asset%d, %d);" % (n, n, len(data)))
    parts.append("  default: return t5_io_to_vector(NULL, 0);")
    parts.append("  }")
    parts.append("}")
    tmp = out + ".tmp"
    open(tmp, "w").write("\n".join(parts) + "\n")
    os.replace(tmp, out)


def make(compiler, out, work):
    os.makedirs(work, exist_ok=True)
    js = build_elm_js(compiler, work)
    contents = [(f, open(js if f == "elm.js" else os.path.join(REACTOR, f), "rb").read()) for f in FILES]
    contents += [("playground/" + f, open(os.path.join(PLAYGROUND_DIR, f), "rb").read()) for f in PLAYGROUND]
    write_c(contents, out)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--work", default=None)
    a = ap.parse_args()
    out = os.path.abspath(a.out)
    make(a.compiler, out, a.work or os.path.join(os.path.dirname(out), "assets-work"))
    print("assets.py: %s" % out)


if __name__ == "__main__":
    main()
