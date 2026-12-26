#!/usr/bin/env python3
"""winpaths.py --compiler FIRMIANA --elm-home DIR [--work DIR]
WIN-D: firmiana-tools/t5/windows/T5/FilePath.fmn (the path functions of the self-hosted compiler on Windows) against
System.FilePath.Windows of GHC's filepath: every function on every sample, the ones with two arguments on every pair."""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600"]

TAILS = ["", ".", "..", "a", "a/", "a//", "a/b", "a\\b", "a//b", "a/b\\", "./a", ".\\a", "a/./b", "a/.", "a\\.", "./", "..\\a", "a.b", "a.b.c", ".a", "a.", "a..b", "a.b/c",
         "a.b\\c.d", "a/.b", "a/b/../c", "Foo\\Bar.Baz.elmi", "é/ü.x", "a b\\c d.e f", "A/B"]
HEADS = ["", "/", "\\", "//", "C:", "c:", "C:\\", "c:/", "C:\\\\", "\\\\server\\share\\", "\\\\?\\C:\\", "\\\\?\\UNC\\server\\share\\"]
MORE = ["1:x", "\\\\server", "//server/", "\\\\server\\share", "\\\\?\\", "\\\\?\\x\\y", "\\\\.\\NUL", "C:a", "C:a\\b.c", "elm-stuff\\0.19.3\\d.dat", "src\\Main.elm", "D:\\a", "é:\\a"]
SAMPLES = [h + t for h in HEADS for t in TAILS] + MORE
ONE = ["takeExtension", "dropExtension", "takeExtensions", "takeFileName", "dropFileName", "takeBaseName", "takeDirectory", "addTrailingPathSeparator",
       "dropTrailingPathSeparator", "normalise"]
PAIR = ["splitExtension", "splitFileName"]
MANY = ["splitPath", "splitDirectories"]
BOOL = ["isRelative", "isAbsolute", "hasTrailingPathSeparator"]
TWO = {"combine": "FP.</>", "addExtension": "FP.<.>", "replaceExtension": "", "replaceFileName": "", "makeRelative": ""}


def text(s):
    return '"' + s.replace("\\", "\\\\") + '"'


def haskell():
    two = ["show p ++ %s ++ show q ++ \" \" ++ show (%s)" % (text(" %s " % f), "p %s q" % op if op else "FP.%s p q" % f) for f, op in TWO.items()]
    one = (["show p ++ %s ++ show (FP.%s p)" % (text(" %s " % f), f) for f in ONE]
           + ["show p ++ %s ++ (let (a, b) = FP.%s p in show a ++ \" \" ++ show b)" % (text(" %s " % f), f) for f in PAIR]
           + ["show p ++ %s ++ unwords (map show (FP.%s p))" % (text(" %s " % f), f) for f in MANY]
           + ["show p ++ %s ++ show (FP.%s p)" % (text(" %s " % f), f) for f in BOOL]
           + ['show p ++ " joinPath " ++ show (FP.joinPath (FP.splitDirectories p))'])
    return "\n".join(["import Prelude hiding (show)", "import qualified Prelude", "import qualified System.FilePath.Windows as FP", "import System.IO",
                      "class S a where show :: a -> String", "instance S Bool where show = Prelude.show",
                      "instance {-# OVERLAPPING #-} S String where show s = \"<\" ++ s ++ \">\"",
                      "samples :: [FilePath]", "samples = [" + ", ".join(text(s) for s in SAMPLES) + "]",
                      "main :: IO ()", "main = do", "  hSetEncoding stdout utf8",
                      "  mapM_ putStrLn [l | p <- samples, l <- [" + ", ".join(one) + "]]",
                      "  mapM_ putStrLn [l | p <- samples, q <- samples, l <- [" + ", ".join(two + ['show p ++ " equal " ++ show q ++ " " ++ show (FP.equalFilePath p q)']) + "]]", ""])


def firmiana():
    two = ['show p ++ " %s " ++ show q ++ " " ++ show (FP.%s p q)' % (f, f) for f in TWO]
    one = (['show p ++ " %s " ++ show (FP.%s p)' % (f, f) for f in ONE] + ['show p ++ " %s " ++ pair (FP.%s p)' % (f, f) for f in PAIR]
           + ['show p ++ " %s " ++ String.join " " (List.map show (FP.%s p))' % (f, f) for f in MANY]
           + ['show p ++ " %s " ++ bool (FP.%s p)' % (f, f) for f in BOOL] + ['show p ++ " joinPath " ++ show (FP.joinPath (FP.splitDirectories p))'])
    return """module Main exposing (main)

import Cli
import Console
import T5.FilePath as FP
import Task


samples : List String
samples =
    [ %s ]


show : String -> String
show s =
    "<" ++ s ++ ">"


pair : ( String, String ) -> String
pair ( a, b ) =
    show a ++ " " ++ show b


bool : Bool -> String
bool b =
    if b then
        "True"

    else
        "False"


one : String -> List String
one p =
    [ %s ]


two : String -> String -> List String
two p q =
    [ %s ]


main : Cli.Program
main =
    Cli.program
        identity
        (Task.map (\\_ -> 0)
            (Console.print (String.join "\\n" (List.concatMap one samples ++ List.concatMap (\\p -> List.concatMap (two p) samples) samples) ++ "\\n"))
        )
""" % ("\n    , ".join(text(s) for s in SAMPLES), "\n    , ".join(one), "\n    , ".join(two + ['show p ++ " equal " ++ show q ++ " " ++ bool (FP.equalFilePath p q)']))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--work")
    a = ap.parse_args()
    work = a.work or tempfile.mkdtemp(prefix="winpaths."); os.makedirs(work, exist_ok=True)

    def run(cmd):
        p = subprocess.run(CAP + cmd, cwd=work, env=dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home)), capture_output=True)
        if p.returncode: print((p.stdout + p.stderr).decode(errors="replace")[-4000:]); sys.exit("FAIL winpaths: %s" % " ".join(cmd[:3]))
        return p.stdout.decode()

    os.makedirs(os.path.join(work, "src", "T5"), exist_ok=True)
    open(os.path.join(work, "Want.hs"), "w").write(haskell()); open(os.path.join(work, "src", "Main.fmn"), "w").write(firmiana())
    shutil.copy(os.path.join(ROOT, "firmiana-tools", "t5", "windows", "T5", "FilePath.fmn"), os.path.join(work, "src", "T5"))
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(work, "elm.json"), "w"))
    run(["ghc", "-v0", "-O0", "-XFlexibleInstances", "Want.hs", "-o", "want", "+RTS", "-M6g"])
    run([os.path.abspath(a.compiler), "make", "src/Main.fmn", "--output=got"])
    want, got = run(["./want"]).split("\n"), run(["./got"]).split("\n")
    bad = [(w, g) for w, g in zip(want, got) if w != g]
    for w, g in bad[:40]: print("FAIL winpaths: want %s\n                got %s" % (w, g))
    if len(want) != len(got): print("FAIL winpaths: %d lines, want %d" % (len(got), len(want)))
    print("winpaths: %d results, %d differ" % (len(want) - 1, len(bad)))
    sys.exit(1 if bad or len(want) != len(got) else 0)


if __name__ == "__main__":
    main()
