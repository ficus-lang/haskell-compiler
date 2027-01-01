#!/usr/bin/env python3
"""collect.py -- the programs of the compat measure (COMPAT-measure): write OUT/programs.json and OUT/left-out.json.

  python3 firmiana-tools/compat-measure/collect.py --ws FiccusDevel --elm-lang CLONE --guide CLONE --state DIR --out OUT

Sets: apps (corpus/apps), pkgs (every examples/ program of corpus/pkgs with an application elm.json of its own), elmlang
(examples/*.elm of github.com/elm/elm-lang.org, BSD-3: copied to OUT/sources/elm-lang.org with its LICENSE), guide (the whole
programs in the code blocks of github.com/evancz/guide.elm-lang.org, CC BY-NC-ND 4.0: extracted into DIR only, never into OUT).
Of elmlang and guide only programs whose direct dependencies are elm/*.
A program is an .elm file that defines `main` at the start of a line. Whether its dependencies resolve is not decided here: Elm
decides it in measure.py."""

import argparse, glob, json, os, re, shutil

SKIP = {"elm-stuff", "node_modules", ".git"}
MAIN = re.compile(r"^main\b(?!')", re.M)


def walk(top):
    for base, dirs, files in os.walk(top):
        dirs[:] = sorted(d for d in dirs if d not in SKIP)
        yield base, dirs, sorted(files)


def read(p):
    return open(p, encoding="utf-8", errors="replace").read()


def read_json(p):
    try: return json.load(open(p, encoding="utf-8"))
    except Exception: return None


def nearest_project(start, stop):
    d = start
    while True:
        if os.path.exists(os.path.join(d, "elm.json")): return d
        if os.path.abspath(d) == os.path.abspath(stop): return None
        d = os.path.dirname(d)


def corpus(ws, programs, left):
    def out(set_, path, why): left.append({"set": set_, "file": os.path.relpath(path, ws), "why": why})

    for app in sorted(glob.glob(os.path.join(ws, "corpus", "apps", "*"))):
        for base, _, files in walk(app):
            for f in files:
                p = os.path.join(base, f)
                if not f.endswith(".elm") or not MAIN.search(read(p)): continue
                if "tests" in os.path.relpath(p, app).split(os.sep): out("apps", p, "a test module"); continue
                proj = nearest_project(base, app)
                j = proj and read_json(os.path.join(proj, "elm.json"))
                if not j or j.get("type") != "application": out("apps", p, "no application elm.json of its own"); continue
                programs.append({"set": "apps", "root": app, "project": os.path.relpath(proj, app), "entry": os.path.relpath(p, proj)})
    for pkg in sorted(glob.glob(os.path.join(ws, "corpus", "pkgs", "*", "*"))):
        ex = os.path.join(pkg, "examples")
        if not os.path.isdir(ex): continue
        for base, _, files in walk(ex):
            for f in files:
                p = os.path.join(base, f)
                if not f.endswith(".elm"): continue
                if not MAIN.search(read(p)): out("pkgs", p, "no main (a module of an example)"); continue
                proj = nearest_project(base, pkg)
                j = proj and read_json(os.path.join(proj, "elm.json"))
                if not j or j.get("type") != "application": out("pkgs", p, "no application elm.json of its own"); continue
                programs.append({"set": "pkgs", "root": pkg, "project": os.path.relpath(proj, pkg), "entry": os.path.relpath(p, proj)})


VERSIONS = {"elm/browser": "1.0.2", "elm/core": "1.0.5", "elm/html": "1.0.0", "elm/json": "1.1.3", "elm/time": "1.0.0",
            "elm/url": "1.0.0", "elm/virtual-dom": "1.0.2", "elm/random": "1.0.0", "elm/svg": "1.0.1", "elm/http": "2.0.0",
            "elm/file": "1.0.5", "elm/bytes": "1.0.8", "elm/regex": "1.0.0", "elm/parser": "1.1.0"}


def app_json(direct):
    """an application elm.json for these direct dependencies (name -> version), with the indirect ones elm/* needs"""
    d = {"elm/browser": VERSIONS["elm/browser"], "elm/core": VERSIONS["elm/core"], "elm/html": VERSIONS["elm/html"], **direct}
    need = ["elm/json", "elm/time", "elm/url", "elm/virtual-dom"]
    if "elm/http" in d: need += ["elm/bytes", "elm/file"]
    if "elm/file" in d: need += ["elm/bytes"]
    return {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": d, "indirect": {n: VERSIONS[n] for n in need if n not in d}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def project(dir_, text, direct):
    os.makedirs(os.path.join(dir_, "src"), exist_ok=True)
    with open(os.path.join(dir_, "src", "Main.elm"), "w") as f: f.write(text)
    with open(os.path.join(dir_, "elm.json"), "w") as f: json.dump(app_json(direct), f, indent=4)


def normal(text):
    """a program's text without comments, the module line and blank space, to find the same program twice"""
    text = re.sub(r"\{-.*?-\}", "", text, flags=re.S)
    text = re.sub(r"--[^\n]*", "", text)
    text = re.sub(r"^(port )?module .*?exposing\s*\([^)]*\)", "", text, flags=re.M | re.S)
    return re.sub(r"\s+", "", text)


def elm_lang(clone, out, programs, left, seen):
    dst = os.path.join(out, "sources", "elm-lang.org")
    os.makedirs(dst, exist_ok=True)
    shutil.copy(os.path.join(clone, "LICENSE"), dst)
    for p in sorted(glob.glob(os.path.join(clone, "examples", "*.elm"))):
        name = os.path.basename(p)[:-4]
        deps = read_json(p[:-4] + ".json") or {}
        direct = deps.get("direct", {})
        other = sorted(d for d in direct if not d.startswith("elm/"))
        if other:
            left.append({"set": "elmlang", "file": name + ".elm", "why": "needs more than elm/*: " + ", ".join(other)}); continue
        dir_ = os.path.join(dst, name)
        project(dir_, read(p), {n: VERSIONS.get(n, v) for n, v in direct.items()})
        seen[normal(read(p))] = name
        programs.append({"set": "elmlang", "root": dir_, "project": ".", "entry": "src/Main.elm", "name": name})


IMPORTS = {"Http": "elm/http", "Random": "elm/random", "Time": "elm/time", "Json.Decode": "elm/json", "Json.Encode": "elm/json",
           "Url": "elm/url", "Url.Parser": "elm/url", "Svg": "elm/svg", "Svg.Attributes": "elm/svg", "File": "elm/file"}


def guide(clone, state, programs, left, seen):
    count = {}
    for md in sorted(glob.glob(os.path.join(clone, "book", "**", "*.md"), recursive=True)):
        for block in re.findall(r"^```elm[^\n]*\n(.*?)^```", read(md), flags=re.M | re.S):
            if not re.search(r"^main\s*=", block, re.M): continue
            page = os.path.relpath(md, os.path.join(clone, "book"))[:-3].replace(os.sep, "-")
            count[page] = count.get(page, 0) + 1
            name = "%s-%d" % (page, count[page])
            key = normal(block)
            if key in seen:
                left.append({"set": "guide", "file": name, "why": "the same program as " + seen[key]}); continue
            direct = {IMPORTS[m]: VERSIONS[IMPORTS[m]] for m in re.findall(r"^import ([\w.]+)", block, re.M) if m in IMPORTS}
            dir_ = os.path.join(state, "guide", name)
            project(dir_, block, direct)
            seen[key] = name
            programs.append({"set": "guide", "root": dir_, "project": ".", "entry": "src/Main.elm", "name": name})


def main():
    ap = argparse.ArgumentParser()
    for a in ("--ws", "--elm-lang", "--guide", "--state", "--out"): ap.add_argument(a, required=True)
    a = ap.parse_args()
    ws, state, out = (os.path.abspath(x) for x in (a.ws, a.state, a.out))
    programs, left, seen = [], [], {}
    corpus(ws, programs, left)
    elm_lang(os.path.abspath(a.elm_lang), out, programs, left, seen)
    guide(os.path.abspath(a.guide), state, programs, left, seen)
    for p in programs:
        if p["set"] in ("apps", "pkgs"):
            rel = os.path.relpath(p["root"], os.path.join(ws, "corpus", p["set"]))
            p["name"] = "/".join(x for x in (rel, p["project"] if p["project"] != "." else "", p["entry"]) if x)
        p["id"] = p["set"] + ":" + p["name"]
        p["root"] = "$S/" + os.path.relpath(p["root"], state) if p["set"] == "guide" else os.path.relpath(p["root"], ws)
    for name, data in (("programs.json", programs), ("left-out.json", left)):
        with open(os.path.join(out, name), "w") as f: json.dump(data, f, indent=1)
    for s in ("apps", "pkgs", "elmlang", "guide"):
        print(s, "programs", sum(p["set"] == s for p in programs), "left out", sum(l["set"] == s for l in left))


if __name__ == "__main__":
    main()
