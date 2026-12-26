#!/usr/bin/env python3
"""pg_hash.py DIR --wasm-bytes N --commit C (PG-6b): DIR is the online page as page/build.sh assembles it; every file the page
loads is renamed to a name with the hash of its contents, and the names that refer to it are rewritten. Left with their names:
index.html (which now only loads entry.js), entry.js (written here from page/entry.js: the names, as `manifest`) and the
licence texts. So a page is made of one build's files only, and all but those two may be cached for ever. PG-7: the package
list bundle/pkg/index.json becomes bundle/pkg/index-BUILD.json, BUILD its `build` id (the hash of its bundles), named in the
manifest; so an open page reads its own build's list after a redeploy while the host keeps the earlier build's files.
docs/notes/PG-6b.md, PG-7.md."""
import argparse, hashlib, json, os, posixpath, re, sys, time

HASH = 12
# a relative module name in quotes: import, import(), new URL(.., import.meta.url)
SPECIFIER = re.compile(r"""(["'])(\.\.?/[A-Za-z0-9_./-]+\.mjs)\1""")
INDEX = "bundle/pkg/index.json"
# PG-7b: the icons too, so that index.html still names nothing of a build; a host must not serve them as immutable
KEEP = {"index.html", "entry.js", "firmiana-icon-32.png", "firmiana-icon-180.png"}
TEMPLATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "page", "entry.js")


def fail(why):
    sys.exit("pg_hash.py: " + why)


def digest(data):
    return hashlib.sha256(data).hexdigest()[:HASH]


class Tree:
    def __init__(self, root):
        self.root, self.names = root, {}

    def path(self, p):
        return os.path.join(self.root, *p.split("/"))

    def read(self, p):
        with open(self.path(p), "rb") as f:
            return f.read()

    def write(self, p, data):
        with open(self.path(p), "wb") as f:
            f.write(data)

    def rename(self, p, data=None):
        """gives p (with the contents `data`, when given) its hashed name, and returns it"""
        if p in self.names:
            return self.names[p]
        if data is None:
            data = self.read(p)
        else:
            self.write(p, data)
        folder, name = posixpath.split(p)
        stem, ext = (name[:-8], ".wasm.br") if name.endswith(".wasm.br") else os.path.splitext(name)
        new = posixpath.join(folder, "%s-%s%s" % (stem, digest(data), ext))
        os.replace(self.path(p), self.path(new))
        self.names[p] = new
        return new

    def module(self, p, above=()):
        """a JS module, after the modules it names: their hashed names go into it before it is hashed"""
        if p in self.names:
            return self.names[p]
        if p in above:
            fail("the modules import each other in a circle: " + " ".join(above + (p,)))

        def named(m):
            target = posixpath.normpath(posixpath.join(posixpath.dirname(p), m.group(2)))
            if target not in self.names and not os.path.isfile(self.path(target)):
                fail("%s names %s, which the page does not have" % (p, m.group(2)))
            new = posixpath.relpath(self.module(target, above + (p,)), posixpath.dirname(p))
            return m.group(1) + (new if new.startswith(".") else "./" + new) + m.group(1)

        return self.rename(p, SPECIFIER.sub(named, self.read(p).decode()).encode())

    def files(self):
        return sorted(os.path.relpath(os.path.join(d, n), self.root).replace(os.sep, "/")
                      for d, _, names in os.walk(self.root) for n in names)


def compact(value):
    return json.dumps(value, separators=(",", ":"), sort_keys=True).encode()


def once(text, pattern, replacement):
    out, n = re.subn(pattern, lambda _: replacement, text, flags=re.S)
    if n != 1:
        fail("index.html has %d of %s, expected one" % (n, pattern))
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument("dir")
    p.add_argument("--wasm-bytes", type=int, required=True, help="the size of the compiler before brotli")
    p.add_argument("--commit", default="unknown")
    a = p.parse_args()
    t = Tree(a.dir)

    manifest = {"wasmRawBytes": a.wasm_bytes}
    if os.path.isfile(t.path(INDEX)):
        index = json.loads(t.read(INDEX))
        for bundle in index["bundles"].values():
            bundle["file"] = posixpath.relpath(t.rename("bundle/pkg/" + bundle["file"]), "bundle/pkg")
        index["build"] = digest(compact(index["bundles"]))
        named = posixpath.join(posixpath.dirname(INDEX), "index-%s.json" % index["build"])   # PG-7
        t.write(named, compact(index))
        os.remove(t.path(INDEX))
        t.names[INDEX] = named
        manifest["packages"] = named
        manifest["packagesBuild"] = index["build"]
        manifest["base"] = index["base"]

    manifest["wasmBytes"] = os.path.getsize(t.path("fmn.wasm.br"))
    manifest["wasm"] = t.rename("fmn.wasm.br")
    manifest["home"] = t.rename("bundle/home-prebuilt.tar")
    manifest["project"] = t.rename("bundle/app.tar")
    manifest["config"] = t.rename("bundle/elm.json")
    examples = json.loads(t.read("examples/index.json"))
    for e in examples:
        e["file"] = posixpath.basename(t.rename("examples/" + e["file"]))
    manifest["examples"] = t.rename("examples/index.json", compact(examples))
    manifest["packageList"] = t.rename("packages.json")
    manifest["css"] = t.rename("style.css")
    manifest["editor"] = t.rename("vendor/codemirror.js")
    manifest["page"] = t.rename("page.js")
    for f in t.files():
        if f.endswith(".mjs") and f not in t.names.values():
            t.module(f)
    manifest["glue"] = t.names["js/glue.mjs"]

    # index.html: its inline script (the theme) and its three scripts go to entry.js, so that nothing in it belongs to a build
    html = t.read("index.html").decode()
    found = re.findall(r"<script>\n(.*?)</script>\n", html, flags=re.S)
    if len(found) != 1:
        fail("index.html has %d inline scripts, expected one" % len(found))
    theme = found[0]
    html = once(html, r"<script>\n.*?</script>\n", "")
    html = once(html, r'<link rel="stylesheet" href="style\.css">', '<script src="entry.js"></script>')
    for tag in (r'<script src="vendor/codemirror\.js"></script>\n', r'<script src="page\.js"></script>\n',
                r'<script type="module" src="js/glue\.mjs"></script>\n'):
        html = once(html, tag, "")
    t.write("index.html", html.encode())

    with open(TEMPLATE) as f:
        template = f.read()
    manifest["build"] = digest(compact(manifest) + theme.encode() + template.encode())
    manifest["commit"] = a.commit
    manifest["built"] = time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime())
    for mark in ("/*THEME*/\n", "/*MANIFEST*/"):
        if template.count(mark) != 1:
            fail("page/entry.js needs %s once" % mark.strip())
    entry = template.replace("/*THEME*/\n", theme).replace("/*MANIFEST*/", json.dumps(manifest, sort_keys=True))
    t.write("entry.js", entry.encode())

    hashed = set(t.names.values())
    left = [f for f in t.files() if f not in hashed and f not in KEEP and not (f.startswith("vendor/") and ("LICENSE" in f or f.endswith(".txt")))]
    if left:
        fail("no hash in the name of " + ", ".join(left))
    print("pg_hash: build %s, %d files with hashed names" % (manifest["build"], len(hashed)))


if __name__ == "__main__":
    main()
