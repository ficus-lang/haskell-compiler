#!/usr/bin/env python3
"""expect_haskell.py [--sidecars DIR] [MODULE ...]
T5-EXPECT: runs the expectations of a sidecar (firmiana-tools/t5/expect/A/B.expect) against the HASKELL module A.B with runghc, so that
an expected value is never written from a translation. The Elm syntax of the expressions is turned into Haskell by a few word
substitutions (Ok/Err, String.toList, identity, Word32.toInt); an expression that needs more is not a case for this oracle.
Prints one line per expectation and the counts; exit code 1 when one fails. Runs under systemd-run like every program of the session."""
import argparse, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DIR = os.path.join(ROOT, "firmiana-tools", "t5", "expect")
sys.path.insert(0, os.path.join(ROOT, "firmiana-tools", "t5", "check"))
import kernels

# Haskell module of the Firmiana module (the translated modules are named Compiler.*, Builder.*, Terminal.*)
def haskell_module(firmiana): return firmiana.split(".", 1)[1]

SUBST = [(r"\bOk\b", "Right"), (r"\bErr\b", "Left"), (r"String\.toList ", ""), (r"\bidentity\b", "id"),
         (r"Word32\.toInt", "fromIntegral"), (r"\bnegate\b", "negate")]


def pragmas(text):
    out = []
    for m in re.finditer(r"\{-#\s*EXPECT\b(.*?)#-\}", text, re.S):
        line_start = text.rfind("\n", 0, m.start()) + 1
        if text[line_start:m.start()].strip().startswith("--"): continue
        out.append(" ".join(m.group(1).split()))
    return out


def hs(expr):
    for a, b in SUBST: expr = re.sub(a, b, expr)
    return expr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sidecars", default=DIR)
    ap.add_argument("modules", nargs="*")
    a = ap.parse_args()
    found = []
    for p, _, fs in os.walk(a.sidecars):
        for f in fs:
            if f.endswith(".expect"):
                found.append(os.path.relpath(os.path.join(p, f), a.sidecars)[:-7].replace("/", "."))
    mods = sorted(a.modules or found)
    bad = 0
    for m in mods:
        text = open(os.path.join(a.sidecars, m.replace(".", "/") + ".expect")).read()
        es = pragmas(text)
        hm = haskell_module(m)
        src = ("{-# LANGUAGE StandaloneDeriving, ExtendedDefaultRules #-}\nmodule Main (main) where\nimport Prelude\nimport qualified Data.List\nimport %s\n"
               "import System.Exit\nimport Data.Word\n\n"
               "t :: Int -> String -> Bool -> IO Bool\nt i l ok = putStrLn ((if ok then \"ok   \" else \"FAIL \") ++ show i ++ \" \" ++ l) >> return ok\n\n"
               "main :: IO ()\nmain = do\n  rs <- sequence\n    [ %s\n    ]\n  putStrLn (show (length (filter id rs)) ++ \" of \" ++ show (length rs) ++ \" hold (%s)\")\n"
               "  if and rs then exitSuccess else exitFailure\n") % (
            hm + (" hiding (foldl)" if m.endswith("List.Utils") else ""), "\n    , ".join(
                'fmap id (t %d "%s" (%s))' % (i, e.replace("\\", "\\\\").replace('"', '\\"'), hs(e)) for i, e in enumerate(es)), m)
        if m == "Compiler.Elm.Version": src = src.replace("import Prelude\n", "import Prelude hiding (max)\n")
        if m == "Compiler.Data.Index":
            src = src.replace("import Data.Word\n", "import Data.Word\nderiving instance Eq a => Eq (VerifiedList a)\n")
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as d:
            open(os.path.join(d, "Check.hs"), "w").write(src)
            # cabal's generated module, which Elm.Version reads the compiler's version from
            open(os.path.join(d, "Paths_elm.hs"), "w").write("module Paths_elm (version) where\nimport Data.Version\nversion :: Version\nversion = makeVersion [0,19,3]\n")
            cmd = ["runghc", "-w", "-i" + ":".join([d] + [os.path.join(ROOT, x) for x in ("compiler/src", "builder/src", "src/utils", "src/sequential", "terminal/impl", "terminal/src")])] \
                  + kernels_pkg() + [os.path.join(d, "Check.hs")]
            r = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600"] + cmd,
                               cwd=ROOT, capture_output=True, text=True)
            print("== %s (Haskell %s)" % (m, hm))
            print(r.stdout + r.stderr[-3000:])
            bad += r.returncode != 0
    return 1 if bad else 0


def kernels_pkg():
    version = subprocess.run(["ghc", "--numeric-version"], capture_output=True, text=True).stdout.strip()
    import glob
    dbs = [x for d in ("~/.cabal/store", "~/.local/state/cabal/store") for x in sorted(glob.glob(os.path.expanduser("%s/ghc-%s*/package.db" % (d, version))))]
    if not dbs: return []
    # the store can hold one package twice (two builds of the same version): the first of each is named, or ghc calls the module ambiguous
    ids = [l.split()[1] for l in subprocess.run(["ghc-pkg", "--package-db=" + dbs[0], "--no-user-package-db", "field", "*", "id"], capture_output=True, text=True).stdout.splitlines() if l.startswith("id:")]
    first = {}
    for i in ids: first.setdefault(re.sub(r"-[0-9a-f]{20,}$", "", i), i)
    dup = [i for k, i in first.items() if sum(1 for j in ids if re.sub(r"-[0-9a-f]{20,}$", "", j) == k) > 1]
    return ["--ghc-arg=-package-db", "--ghc-arg=" + dbs[0]] + ["--ghc-arg=-package-id=" + i for i in dup]


if __name__ == "__main__":
    sys.exit(main())
