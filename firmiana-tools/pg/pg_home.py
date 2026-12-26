#!/usr/bin/env python3
"""pg_home.py DEST [--artifacts] -- PG-MEASURE: the ELM_HOME of a Browser program (elm/browser 1.0.2 and what it needs, the versions
of `elm init`), copied from elm-home-difftest with a registry.dat of just these packages. Without --artifacts the artifacts.dat and
artifacts-firmiana.dat files are left out (a cold cache: the compiler builds the packages); with it they are kept as they are (made by
the Haskell compiler: a check that the self-hosted one reads them is part of the measurement)."""
import os, shutil, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "firmiana-tests", "attach"))
import mkhome

SET = [("elm", "browser", "1.0.2"), ("elm", "core", "1.0.5"), ("elm", "html", "1.0.0"), ("elm", "json", "1.1.3"),
       ("elm", "time", "1.0.0"), ("elm", "url", "1.0.0"), ("elm", "virtual-dom", "1.0.3")]


def make(dest, artifacts=False):
    pk = os.path.join(dest, "0.19.3", "packages")
    shutil.rmtree(dest, ignore_errors=True); os.makedirs(pk)
    skip = () if artifacts else ("artifacts.dat", "artifacts-firmiana.dat")
    for a, n, v in SET:
        shutil.copytree(os.path.join(mkhome.SRC, a, n, v), os.path.join(pk, a, n, v), ignore=shutil.ignore_patterns(*skip, "docs.json"))
    count, entries = mkhome.read_registry(os.path.join(mkhome.SRC, "registry.dat"))
    want = {(a.encode(), n.encode()) for a, n, _ in SET}
    entries = [e for e in entries if (e[0], e[1]) in want]
    mkhome.write_registry(os.path.join(pk, "registry.dat"), len(entries), entries)
    return dest


if __name__ == "__main__":
    make(os.path.abspath(sys.argv[1]), "--artifacts" in sys.argv[2:])
