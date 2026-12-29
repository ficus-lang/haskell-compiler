#!/usr/bin/env python3
"""home.py [DEST] -- the package home that the Level 1 tests use, and Elm 0.19.3 as their reference.

Fetches the packages of packages.txt (the versions fixed there) from GitHub and the Elm binary from the npm registry,
checks every one against its sha256 and writes a registry.dat that lists exactly these packages.  Nothing else is read
from the network, and nothing of the user's own ~/.elm or ~/.firmiana is touched.

DEST (default: $LEVEL1_HOME, else ~/.cache/firmiana/level1) gets
  pkgs/0.19.3/packages/            a package home (ELM_HOME=pkgs)
  pkgs/0.19.3/0.19.3/packages/     the same one level down (for the tests that set ELM_HOME=pkgs/0.19.3)
  bin/elm0193                      Elm 0.19.3 (Linux x86-64)

  --record   write the hashes of what is fetched into packages.txt (for whoever changes the list)

A second run fetches only what is missing.  Exit status 1 when a hash differs or a download fails."""
import argparse, hashlib, io, os, platform, shutil, struct, sys, tarfile, urllib.request, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
LIST = os.path.join(HERE, "packages.txt")
ELM_URL = "https://registry.npmjs.org/@elm_binaries/linux_x64/-/linux_x64-0.19.3-0.tgz"
ELM_MEMBER = "package/elm"
KEEP = ("elm.json", "LICENSE", "README.md")       # and src/: what Elm itself keeps of a package


def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "firmiana-level1-tests"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def read_list():
    """lines `author/name version sha256` and `elm 0.19.3 sha256`"""
    out = []
    for line in open(LIST, encoding="utf-8"):
        f = line.split("#", 1)[0].split()
        if f:
            out.append((f[0], f[1], f[2] if len(f) > 2 else ""))
    return out


def package_files(data):
    """the kept files of a GitHub zipball, by path below its one top folder"""
    z = zipfile.ZipFile(io.BytesIO(data))
    files = {}
    for n in z.namelist():
        rel = n.split("/", 1)[1] if "/" in n else ""
        if rel and not rel.endswith("/") and (rel in KEEP or rel.startswith("src/")):
            if ".." in rel.split("/"):
                raise SystemExit("home.py: bad path in a package: %s" % n)
            files[rel] = z.read(n)
    return files


def tree_hash(files):
    h = hashlib.sha256()
    for rel in sorted(files):
        h.update(rel.encode() + b"\0" + str(len(files[rel])).encode() + b"\0" + files[rel])
    return h.hexdigest()


def dir_files(d):
    files = {}
    for top, _, names in os.walk(d):
        for n in names:
            rel = os.path.relpath(os.path.join(top, n), d).replace(os.sep, "/")
            if rel in KEEP or rel.startswith("src/"):
                files[rel] = open(os.path.join(top, n), "rb").read()
    return files


def write_tree(d, files):
    shutil.rmtree(d, ignore_errors=True)
    for rel, data in files.items():
        p = os.path.join(d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data)


def write_registry(path, packages):
    """builder/src/Deps/Registry.hs: i64 number of versions, u32 number of packages, then per package in name order:
    string8 author, string8 project, the newest version (3 x u8), u32 number of older ones, those versions"""
    by = {}
    for name, version, _ in packages:
        by.setdefault(tuple(name.split("/")), []).append(tuple(int(x) for x in version.split(".")))
    b = bytearray(struct.pack("<qI", sum(len(v) for v in by.values()), len(by)))
    for author, project in sorted(by):
        versions = sorted(by[(author, project)], reverse=True)
        for s in (author, project):
            b += bytes([len(s.encode())]) + s.encode()
        b += bytes(versions[0]) + struct.pack("<I", len(versions) - 1) + b"".join(bytes(v) for v in versions[1:])
    with open(path, "wb") as f:
        f.write(bytes(b))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("dest", nargs="?", default=os.environ.get("LEVEL1_HOME") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "firmiana", "level1"))
    ap.add_argument("--record", action="store_true")
    a = ap.parse_args()
    dest = os.path.abspath(a.dest)
    listed = read_list()
    packages = [x for x in listed if x[0] != "elm"]
    pk = os.path.join(dest, "pkgs", "0.19.3", "packages")
    os.makedirs(pk, exist_ok=True)
    got, bad, fetched = {}, [], 0
    for name, version, want in packages:
        d = os.path.join(pk, *name.split("/"), version)
        files = dir_files(d) if os.path.isdir(d) else {}
        if not files or (not a.record and tree_hash(files) != want):
            try:
                files = package_files(fetch("https://github.com/%s/zipball/%s/" % (name, version)))
            except OSError as e:
                bad.append("%s %s: %s" % (name, version, e))
                continue
            fetched += 1
        got[(name, version)] = h = tree_hash(files)
        if not a.record and h != want:
            bad.append("%s %s: sha256 %s, expected %s" % (name, version, h, want or "(none listed)"))
            continue
        if not os.path.isfile(os.path.join(d, "elm.json")) or tree_hash(dir_files(d)) != h:
            write_tree(d, files)

    elm = os.path.join(dest, "bin", "elm0193")
    want = next((h for n, _, h in listed if n == "elm"), "")
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        print("home.py: no Elm reference for %s %s: the tests that compare with Elm will not run" % (platform.system(), platform.machine()))
    else:
        data = open(elm, "rb").read() if os.path.isfile(elm) else b""
        if not data or (not a.record and hashlib.sha256(data).hexdigest() != want):
            try:
                data = tarfile.open(fileobj=io.BytesIO(fetch(ELM_URL)), mode="r:gz").extractfile(ELM_MEMBER).read()
                fetched += 1
            except (OSError, KeyError, tarfile.TarError) as e:
                bad.append("elm 0.19.3: %s" % e)
        if data:
            got[("elm", "0.19.3")] = h = hashlib.sha256(data).hexdigest()
            if not a.record and h != want:
                bad.append("elm 0.19.3: sha256 %s, expected %s" % (h, want or "(none listed)"))
            else:
                os.makedirs(os.path.dirname(elm), exist_ok=True)
                with open(elm, "wb") as f:
                    f.write(data)
                os.chmod(elm, 0o755)

    if a.record and not bad:
        head = [l for l in open(LIST, encoding="utf-8") if l.startswith("#")]
        with open(LIST, "w", encoding="utf-8") as f:
            f.write("".join(head) + "".join("%s %s %s\n" % (n, v, got.get((n, v), h)) for n, v, h in listed))
    for line in bad:
        print("home.py: FAIL " + line, file=sys.stderr)
    if bad:
        return 1
    write_registry(os.path.join(pk, "registry.dat"), packages)
    inner = os.path.join(dest, "pkgs", "0.19.3", "0.19.3", "packages")
    shutil.rmtree(inner, ignore_errors=True)
    shutil.copytree(pk, inner)
    print("home.py: %d packages in %s, %d fetched" % (len(packages), dest, fetched))
    return 0


if __name__ == "__main__":
    sys.exit(main())
