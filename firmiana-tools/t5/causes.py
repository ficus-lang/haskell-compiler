#!/usr/bin/env python3
"""causes.py BEFORE [AFTER] -- the UNMAPPED of `t5 preview` by cause (its file t5-unmapped.tsv), as one Markdown table.
What only other outputs and other commands need (T5.Reach: the column `need`) is one class of its own, whatever the cause."""
import collections, csv, sys

CELLS = {"Firmiana.Mono.Facts", "Firmiana.Mono.Modules", "Elm.Details", "Firmiana.ParserCompat", "Parse.ElmStrict", "Parse.RangeSugar", "Root", "Firmiana.JsonMode"}
COMPILE_TIME = {"Firmiana.Mono.Embed", "Firmiana.BuildGit", "Parse.Keyword_TH", "Develop.StaticFiles_TH"}

# (class, cause, test on (module, rule, what)); the first that fits
CAUSES = [
    ("rule", "embedded files, values of the build", lambda m, r, w: "embedFiles" in w or m in COMPILE_TIME or "Paths_elm" in w or "versionBranch" in w or "splice of fixed" in w),
    ("Haskell", "context of a fork: class Context, ContextException", lambda m, r, w: m.startswith("ThreadSafe.") or "instance Context" in w),
    ("T5-A5", "MVar, Chan, forkIO, timeout", lambda m, r, w: any(x in w for x in ("MVar", "Control.Concurrent.Chan", "forkIO", "timeout", "monad variable f"))),
    ("Haskell", "global cells (IORef, ThreadId)", lambda m, r, w: "IORef" in w or "Conc.Sync" in w or ("unsafePerformIO" in w and m in CELLS)),
    ("rule", "environment switches", lambda m, r, w: "unsafePerformIO" in w and m != "Firmiana.ResolveTrace"),
    ("rule", "Data.Graph, Data.Array, Data.Sequence", lambda m, r, w: any(x in w for x in ("Data.Graph", "Data.Tree", "Internal.Arr", "Data.Sequence")) or (r == "R6" and m in ("Graph", "Firmiana.Mono.Unbox"))),
    ("rule", "Text.Read", lambda m, r, w: "Text.Read" in w or w.startswith("read")),
    ("rule", "Identity", lambda m, r, w: "Identity" in w),
    ("rule", "bits and showHex at Integer", lambda m, r, w: w.endswith("at Integer") or "showHex" in w),
    ("rule", "deriving Enum and Bounded, `[minBound ..]`", lambda m, r, w: "deriving Enum" in w or "deriving Bounded" in w or w.endswith("at Sized")),
    ("kernel", "http-client", lambda m, r, w: "HTTP" in w or "Http" in w),
    ("kernel", "language-glsl, parsec", lambda m, r, w: "GLSL" in w or "Parsec" in w),
    ("kernel", "SHA-256", lambda m, r, w: "Digest" in w),
    ("kernel", "edit-distance", lambda m, r, w: "EditDistance" in w),
    ("Haskell", "Bool in keys, compared Bools", lambda m, r, w: r == "R17" and "Bool" in w),
    ("Haskell", "infinite lists, values that need themselves", lambda m, r, w: r == "R20"),
    ("Haskell", "GADT", lambda m, r, w: "GADT" in w),
    ("Haskell", "the command line replaced (withArgs)", lambda m, r, w: w == "withArgs"),
    ("Haskell", "exceptions at SomeException", lambda m, r, w: r == "R23" or "unknown monad" in w),
    ("Haskell", "trace file written by pure code", lambda m, r, w: m == "Firmiana.ResolveTrace"),
    ("Haskell", "refutable `a : b : cs =`", lambda m, r, w: r == "R7"),
    ("rule", "other single names (unsafeChr, isControl, zipWithM_ ..)", lambda m, r, w: True),
]


def cause(row):
    if row["need"] == "later": return ("later", "kernel that refuses for now (GLSL)")
    if row["need"] != "c": return ("not for C", "other outputs (JS, HTML, WASM, GUI)" if row["need"] == "make" else "other commands (repl, reactor, publish, test ..)")
    return next((k, c) for k, c, f in CAUSES if f(row["module"], row["rule"], row["what"]))


def read(path):
    return list(csv.DictReader(open(path, encoding="utf8"), delimiter="\t", quoting=csv.QUOTE_NONE))


def main():
    before, after = read(sys.argv[1]), read(sys.argv[2]) if len(sys.argv) > 2 else []
    n, left, mods = collections.Counter(map(cause, before)), collections.Counter(map(cause, after)), collections.defaultdict(collections.Counter)
    for r in before: mods[cause(r)][r["module"]] += 1
    order = ["rule", "kernel", "T5-A5", "Haskell", "later", "not for C"]
    print("| class | cause | before | now | modules |\n|---|---|---:|---:|---|")
    for k in sorted(set(n) | set(left), key=lambda k: (order.index(k[0]), -n[k])):
        ms = [m for m, _ in mods[k].most_common()]
        print("| %s | %s | %d | %d | %s |" % (k[0], k[1], n[k], left[k], ", ".join(ms[:4]) + (" + %d" % (len(ms) - 4) if len(ms) > 4 else "")))
    print("| | **all** | **%d** | **%d** | |" % (sum(r["need"] != "later" for r in before), sum(r["need"] != "later" for r in after)))
    print("| | **needed for C** | **%d** | **%d** | |" % (sum(r["need"] == "c" for r in before), sum(r["need"] == "c" for r in after)))
    left = collections.Counter(r["module"] for r in after if r["need"] == "c")
    print("\nNot complete, needed for C (%d): %s" % (len(left), ", ".join("%s %d" % x for x in left.most_common())))


if __name__ == "__main__":
    main()
