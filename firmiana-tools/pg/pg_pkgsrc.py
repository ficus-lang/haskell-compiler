"""PG-5b: where the sources of the curated packages come from, and an ELM_HOME made of them.

The curated set is firmiana-tools/pg/page/packages.json (pg_pkglist.py writes it). Sources are taken from the workspace's offline
package homes (no network): elm-home-difftest, then ~/.elm, then corpus/pkgs (only when its elm.json says the listed version).
Only elm.json, src/ and LICENSE are copied: no artifacts, no docs, no tests."""
import json, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
W = os.environ.get("FIRMIANA_W") or os.path.dirname(ROOT)          # the workspace: elm-home-difftest, corpus, bin
LIST = os.path.join(HERE, "page", "packages.json")
sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "attach"))
import mkhome

HOMES = [os.path.join(W, "elm-home-difftest", "0.19.3", "0.19.3", "packages"), os.path.join(W, "elm-home-difftest", "0.19.3", "packages"),
         os.path.expanduser("~/.elm/0.19.3/packages")]


def releases(path=LIST):
    """{name: {"version": v, "deps": [names]}}"""
    with open(path) as f:
        return json.load(f)["releases"]


def find(name, version):
    """the folder of the sources of name version, or None"""
    for home in HOMES:
        d = os.path.join(home, name, version)
        if os.path.isfile(os.path.join(d, "elm.json")) and os.path.isdir(os.path.join(d, "src")):
            return d
    d = os.path.join(W, "corpus", "pkgs", name)
    if os.path.isfile(os.path.join(d, "elm.json")) and os.path.isdir(os.path.join(d, "src")):
        with open(os.path.join(d, "elm.json")) as f:
            if json.load(f).get("version") == version:
                return d
    return None


def closure(rel, names):
    """names and everything they need, each after its dependencies (a topological order)"""
    order, seen = [], set()

    def go(n):
        if n in seen:
            return
        seen.add(n)
        for d in rel[n]["deps"]:
            go(d)
        order.append(n)

    for n in sorted(names):
        go(n)
    return order


def version_of(v):
    return bytes(int(x) for x in v.split("."))


def write_registry(packages, rel, names):
    """registry.dat of exactly these packages, one version each"""
    entries = [(n.split("/")[0].encode(), n.split("/")[1].encode(), version_of(rel[n]["version"]), []) for n in names]
    mkhome.write_registry(os.path.join(packages, "registry.dat"), len(entries), entries)


def make_home(dest, rel, names=None):
    """dest = an ELM_HOME with the sources of `names` (default all) and a registry.dat of them"""
    names = sorted(rel) if names is None else sorted(names)
    packages = os.path.join(dest, "0.19.3", "packages")
    shutil.rmtree(dest, ignore_errors=True)
    os.makedirs(packages)
    for n in names:
        src = find(n, rel[n]["version"])
        if src is None:
            raise SystemExit("pg_pkgsrc: no sources of %s %s" % (n, rel[n]["version"]))
        out = os.path.join(packages, n, rel[n]["version"])
        shutil.copytree(os.path.join(src, "src"), os.path.join(out, "src"))
        for f in ("elm.json", "LICENSE"):
            if os.path.isfile(os.path.join(src, f)):
                shutil.copy(os.path.join(src, f), os.path.join(out, f))
    write_registry(packages, rel, names)
    open(os.path.join(packages, "lock"), "w").close()
    return dest


def application(rel, direct):
    """the elm.json of an application with these direct dependencies (elm/json is always there)"""
    direct = set(direct)
    everything = closure(rel, direct | {"elm/core", "elm/json"})
    pick = lambda names: {n: rel[n]["version"] for n in sorted(names)}
    return {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": pick(direct | {"elm/core"}), "indirect": pick(set(everything) - direct - {"elm/core"})},
            "test-dependencies": {"direct": {}, "indirect": {}}}
