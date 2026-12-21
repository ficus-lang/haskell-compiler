#!/usr/bin/env python3
"""redeploy_b.py --wasm ficus.wasm --bundle DIR --out DIR --work DIR (PG-6b): a second build of the online page for
pg_redeploy_test.mjs, in which every file differs from the build made of the same --wasm and --bundle: the page's sources are
copied to --work with something added to each, the compiler gets a custom section, and the bundles are packed again. It is built
by the copy's page/build.sh, as any build is. ELMFIC as for build.sh."""
import argparse, gzip, os, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
PG = os.path.dirname(os.path.dirname(HERE))


def add(path, text):
    with open(path, "ab") as f:
        f.write(text)


def main():
    p = argparse.ArgumentParser()
    for name in ("--wasm", "--bundle", "--out", "--work"):
        p.add_argument(name, required=True)
    a = p.parse_args()
    work = os.path.abspath(a.work)
    shutil.rmtree(work, ignore_errors=True)
    pg = os.path.join(work, "ficus-tools", "pg")
    page = os.path.join(pg, "page")
    os.makedirs(os.path.join(pg, "web"))
    shutil.copytree(os.path.join(PG, "page"), page, ignore=shutil.ignore_patterns("node_modules", "dist", "test"))
    shutil.copy(os.path.join(PG, "pg_hash.py"), pg)
    shutil.copy(os.path.join(PG, "web", "pg_wasi.mjs"), os.path.join(pg, "web"))
    for d in ("js", "vendor"):
        for f in os.listdir(os.path.join(page, d)):
            if f.endswith((".mjs", ".js")):
                add(os.path.join(page, d, f), b"\n// build B\n")
    add(os.path.join(pg, "web", "pg_wasi.mjs"), b"\n// build B\n")
    add(os.path.join(page, "style.css"), b"\n/* build B */\n")
    add(os.path.join(page, "packages.json"), b"\n")
    for f in os.listdir(os.path.join(page, "examples")):
        if f.endswith((".elm", ".fic")):
            add(os.path.join(page, "examples", f), b"\n-- build B\n")
    main_elm = os.path.join(page, "src", "Main.elm")
    with open(main_elm) as f:
        source = f.read()
    changed = source.replace("The project as a .zip", "The whole project as a .zip")
    assert changed != source
    with open(main_elm, "w") as f:
        f.write(changed)

    wasm = os.path.join(work, "ficus.wasm")
    shutil.copy(a.wasm, wasm)
    name = b"buildB"
    add(wasm, bytes([0, len(name) + 1, len(name)]) + name)

    bundle = os.path.join(work, "bundle")
    shutil.copytree(a.bundle, bundle)
    for d, _, names in os.walk(bundle):
        for n in names:
            path = os.path.join(d, n)
            if n.endswith(".tgz"):
                with open(path, "rb") as f:
                    tar = gzip.decompress(f.read())
                with open(path, "wb") as f:
                    f.write(gzip.compress(tar + bytes(512), 9, mtime=1))
            elif n.endswith(".tar"):
                add(path, bytes(512))

    env = dict(os.environ, WASM=wasm, BUNDLE=bundle, OUT=os.path.abspath(a.out))
    subprocess.run(["sh", os.path.join(page, "build.sh")], env=env, check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
