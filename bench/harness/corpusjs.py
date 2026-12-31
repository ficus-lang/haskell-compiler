"""corpusjs.py -- the rows of compileset.py for the build to JavaScript of two applications of the corpus
(BENCH-SET5-PREP): `make` without --optimize by bin/elm0193, BIN and the self-hosted compiler, clean and after touching
one module.

The corpus is not changed: every run works on a copy, whose elm.json says elm-version 0.19.3 (the apps say 0.19.1,
which the compilers refuse). clean: no elm-stuff, and a package home without compiled artifacts, so the packages are
compiled too. touch: before the timed build, untimed, a full build by the same compiler and then a new modification
time on one module. No build has a network (nonet.py)."""
import json, os, re, shutil

import nonet

APPS = {  # case: (corpus folder, entry, module that is touched)
    "spa": ("elm-spa-example-master", "src/Main.elm", "src/Route.elm"),
    "elmc": ("elm-compiler-in-elm-main", "src/Test/Main.elm", "src/Compiler/Data/Name.elm"),
}
BUILT = re.compile(r"Compiled (?:in [^(]*)?(\d+) modules?")


def project(cs, out, name):
    folder = APPS[name][0]
    proj = os.path.join(out, name + "-project")
    shutil.rmtree(proj, ignore_errors=True)
    shutil.copytree(os.path.join(cs.WORK, "corpus", "apps", folder), proj, ignore=shutil.ignore_patterns("elm-stuff"))
    path = os.path.join(proj, "elm.json")
    with open(path) as f:
        j = json.load(f)
    j["elm-version"] = "0.19.3"
    with open(path, "w") as f:
        json.dump(j, f, indent=4)
    return proj


def rows(cs, out, compiler, name, case, fails):
    folder, entry, touched = APPS[name]
    proj = project(cs, out, name)
    home = cs.package_home(os.path.join(out, name + "-home"), cs.HOME_APPS)
    comps = [("elm", os.path.join(cs.WORK, "bin", "elm0193")), ("haskell", compiler), ("selfhost", cs.PINNED)]
    res, first = [], None
    for who, exe in comps:
        for kind in ("clean", "touch"):
            row = "compile-%s-%s-%s" % (name, who, kind)
            run = os.path.join(out, "runs", row)
            env = dict(nonet.ENV, ELM_HOME=os.path.join(run, "home"))
            make = [exe, "make", entry, "--output=out.js"]
            extra = {"build": nonet.PREFIX + make, "env": env, "touch": touched} if kind == "touch" else {}
            run, prepare = cs.spec(out, row, proj, home, extra)
            product = os.path.join(out, row + ".js")
            built = []
            def build():
                cs.sh(prepare, limit=case["timeout"])
                said = cs.sh(nonet.PREFIX + make, os.path.join(run, "project"), cs.clean_env(env), case["timeout"])
                m = BUILT.search(said)
                if not m:
                    raise cs.Failed("no count of compiled modules in: %s" % said[-300:])
                built.append(m[1])
                shutil.copy(os.path.join(run, "project", "out.js"), product)
            ok = fails.check(row, build)
            if who == "elm" and kind == "clean":
                first = product if ok else None
            if not ok:
                continue
            if who == "elm" and kind == "clean":
                same = "the reference"
            elif first is None:
                same = "not compared (elm0193's clean build failed)"
            else:
                same = "%s elm0193's clean build" % ("the same bytes as" if cs.filecmp.cmp(first, product, shallow=False)
                                                     else "OTHER bytes than")
            what = "clean build, packages too" if kind == "clean" else "after touching %s" % touched
            res.append({"name": row, "runs": case["runs"], "timeout": case["timeout"], "expect": "ok\n",
                        "prepare": prepare, "env": env,
                        "label": "to JavaScript, no --optimize; %s; modules compiled: %s; %s, sha8 %s; %s, entry %s, elm-version set to "
                                 "0.19.3 in the copy; JS %s; %s" % (what, built[0], os.path.basename(exe),
                                                              cs.sha8(os.path.realpath(exe)), folder, entry, same, nonet.LABEL),
                        "cmd": ["sh", "-c", nonet.SCRIPT, os.path.join(run, "project"), "out.js"] + make})
    return res
