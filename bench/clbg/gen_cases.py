#!/usr/bin/env python3
"""gen_cases.py -- write cases.json: every program in Firmiana, C, Rust and Haskell, at 1 and 8 threads.

"{dir}" holds the Firmiana ports (check.py --build DIR), "{ref}" is the workspace's bench/ref.
The Haskell flags besides -N are those of the game's command lines.
"""
import json, os

PROGRAMS = {  # name: (argument, stdin, extra Haskell RTS flags)
    "binary-trees": ("21", None, ["-K128M", "-H"]),
    "fannkuch-redux": ("12", None, []),
    "n-body": ("50000000", None, []),
    "spectral-norm": ("5500", None, []),
    "mandelbrot": ("16000", None, []),
    "fasta": ("25000000", None, []),
    "k-nucleotide": (None, "fasta.txt", ["-K2048M"]),
    "reverse-complement": (None, "fasta-100000001.txt", []),
    "regex-redux": (None, "fasta-5000000.txt", ["-H250M"]),
    "pidigits": ("10000", None, []),
}
# What the reference programs use, shown in the result tables (the workspace's bench/notes/UNSAFE.md says why).
C_VECTORS = {"fannkuch-redux": "C, SIMD intrinsics", "n-body": "C, SIMD intrinsics", "spectral-norm": "C, SIMD intrinsics",
             "reverse-complement": "C, SIMD intrinsics", "mandelbrot": "C, SIMD vector types"}
RUST_UNSAFE = {"fannkuch-redux", "n-body", "spectral-norm", "fasta", "reverse-complement", "regex-redux"}
HASKELL_UNSAFE = {"fannkuch-redux", "n-body", "spectral-norm", "mandelbrot", "fasta", "reverse-complement", "regex-redux"}
HASKELL_LABEL = {"k-nucleotide": "Haskell, unchecked shifts"}
# The safe Rust references (workspace bench/ref/clbg/rust-safe): the number of the game's program in each.
RUST_SAFE = {"fannkuch-redux": 4, "fasta": 9, "n-body": 3, "regex-redux": 6, "reverse-complement": 2,
             "spectral-norm": 5}
BINARY = {"c": "{ref}/clbg/build/%s", "rust": "{ref}/clbg/build/rust-target/release/%s",
          "haskell": "{ref}/clbg/build/haskell-bin/%s"}


def label(name, lang):
    if lang == "c":
        return C_VECTORS.get(name, "C, no SIMD")
    if lang == "rust":
        return "Rust, unsafe" if name in RUST_UNSAFE else "Rust, safe"
    return HASKELL_LABEL.get(name, "Haskell, unsafe" if name in HASKELL_UNSAFE else "Haskell, safe")


def case(name, lang, exe, args, stdin, out):
    c = {"name": "clbg-%s-%s" % (name, lang), "lang": lang, "threads": [1, 8], "cmd": [exe] + args,
         "expect_file": "{ref}/clbg/out/%s.txt" % out}
    if stdin:
        c["stdin"] = "{ref}/clbg/out/" + stdin
    return c


def cases():
    for name, (arg, stdin, rts) in PROGRAMS.items():
        for lang in ("firmiana", "c", "rust", "haskell"):
            exe = "{dir}/" + name if lang == "firmiana" else BINARY[lang] % name
            args = [arg] if arg else ["0"] if lang != "firmiana" else []
            if lang == "c" and name == "fannkuch-redux":
                args = ["-t", "{threads}"] + args
            if lang == "haskell" and rts:
                args = args + ["+RTS"] + rts + ["-RTS"]
            c = case(name, lang, exe, args, stdin, name)
            if lang != "firmiana":
                c["label"] = label(name, lang)
            if lang == "rust" and name == "regex-redux":
                c["pool_min"] = 2     # waits on a channel inside rayon::scope: deadlocks in a pool of 1
            yield c
            if lang == "rust" and name in RUST_SAFE:
                safe = "{ref}/clbg/build/rust-safe-target/release/%s-safe" % name
                c = case(name, "rust", safe, args, stdin, name)
                c.update(name=c["name"] + "-safe", label="Rust, safe (#%d)" % RUST_SAFE[name])
                yield c
    yield case("mandelbrot-1px", "firmiana", "{dir}/mandelbrot-1px", ["16000"], None, "mandelbrot")
    yield case("pidigits-gmp", "firmiana", "{dir}/pidigits-gmp", ["10000"], None, "pidigits")


if __name__ == "__main__":
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "cases.json")
    with open(out, "w") as f:
        f.write("[\n" + ",\n".join(" " + json.dumps(c) for c in cases()) + "\n]\n")
