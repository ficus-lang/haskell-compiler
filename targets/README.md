# Firmiana target programs (5 Nov 2026)

Elm sources are in `elm/` (elm.json says 0.19.1 here; change it to 0.19.3 for your toolchain),
C in `c/`. Build every C program with
`gcc -std=c99 -pedantic -Wall -Wextra -O2 prog.c -o prog` (clang works too).

| program | C file | expected output |
|---|---|---|
| Fibonacci | `fibonacci.c` | Found 79 Fibonacci numbers to 9007199254740991 inclusive. |
| Hamming (records are structs) | `hamming.c` | Found 7715 Hamming numbers to 9007199254740991 inclusive. |
| Hamming (records on the heap) | `hamming_heap.c` (+ `ficrt_heap.h`) | same |
| Hamming (growable vector, three cursors, no thunks) | `hamvec.c` | same |
| Hamming (user's non-duplicating min-heap, loop and lazy stream) | `hamheap.c` | same |
| Binary trees (bulk allocation/drop, sharing, map in place vs copy) | `bintree.c` | same |
| Incremental sieve, closure streams with tree merge (user) | `sievestream.c` | same |
| Incremental sieve with a min heap and a stream (user) | `sievepq.c` | same |
| N-body (Array of seven-Float records, get/set in place, sqrt only; build with `-ffp-contract=off -lm`) | `nbody.c` | same, with `optimized/` for timing |
| Mandelbrot (Float records, nested vectors, Float printing; build with `-ffp-contract=off -lm`) | `mandel.c` | same, with `optimized/` for timing |
| Fannkuch-redux (Array Int permutations, rotation, flips; copy on write of the shared permutation; Int only) | `fannkuch.c` | `elm/fannkuch` |
| Spectral-norm (Array Float, nested loops, sqrt only; build with `-ffp-contract=off -lm`) | `spectral.c` | `elm/spectral` |
| Word frequency (UTF-8 strings, red-black Dict, merge sort) | `wordfreq.c` | same; `optimized/` is the same program with a port instead of Debug.log, for `elm make --optimize` timing |
| Sieve, your hand-unrolled code | `primebench.c` | 23000 primes up to 262146 with the default 16 KB buffer |
| Sieve, plain algorithm as the compiler would emit it | `sieve_plain.c` | same; add `-DHOIST` for the variant that tests uniqueness once per loop |

Sieve options: `-DBUFBYTES=262144L -DNUMLOOPS=1000` (256 KB: 295947 primes up to 4194306;
512 KB: 564163 primes up to 8388610). In `Sieve.elm` change `bufBytes` to the same value.

## Licence of the Fannkuch-redux program

Fannkuch-redux (`elm/fannkuch`, `c/fannkuch.c` and its versions in `rust/`, `scaled/` and `vec/`) is a program of the Computer
Language Benchmarks Game, under the Revised (3-clause) BSD licence of the Benchmarks Game, copyright Brent Fulgham and Isaac
Gouy; the game's sources name their contributors (https://benchmarksgame-team.pages.debian.net/benchmarksgame/). The versions
here are new code that follows the same algorithm.

## Allocator

`ficrt.h` has a size class allocator (8 byte classes from 16 to 256 bytes, free lists, 1 MB slabs; larger objects use malloc). The class is a byte in the object header, so a free needs no size. Build with `-DFIC_NO_POOL` for plain malloc/free. Under AddressSanitizer the free objects are poisoned, so use after free is still caught. `c/poolbench.py` builds every program both ways, checks the outputs are the same and prints the timings. (`ficrt_heap.h`, used only by `hamming_heap.c`, is the older variant and has no pool.)

## Regression suite: `run_all.py`

One command builds and checks every Elm/C pair (`suite.json` lists them):

```
./run_all.py                       # all tests, gcc and clang; reference output from golden/ (or from Elm if `elm` is found)
./run_all.py --elm elm --update-golden --large   # regenerate golden/ from Elm (needs node), including the 10^8 sieves
./run_all.py --check-elm           # also run Elm and flag any difference from golden/ (use after changing Elm version)
./run_all.py --only bintree,nbody --repeat 5     # subset, best of 5 timings
./run_all.py --san                 # also AddressSanitizer + UBSan builds, pool and malloc (skipped as n/a if no compiler here has the runtime)
./run_all.py --large               # the 10^8 sieves too (C: 5 and 9 s; Elm: 19 and 32 s)
./run_all.py --save-baseline       # remember this run in results/baseline.json
./run_all.py --compare results/baseline.json     # exit status 1 on any regression
../firmiana-tests/runall/run.sh path/to/fmn       # the same, and Firmiana compiles each test's .fmn source (the "fmn" fields of runall/suite.json), its C checked the same way
```

A test passes when the C output equals the reference (Elm output with the `: ()` of Debug.log removed;
C statistics lines in parentheses are ignored), the process exits 0 (the programs return non-zero when
objects are still live, i.e. leaks) and, with `--san`, the sanitizers are silent. Per test it records time
per run (best of `--repeat`), allocations per run, compiler warnings and the Elm run time, in
`results/latest.json`, a timestamped copy and `results/report.md`. `--compare` reports: a test that passed
and now fails, any increase in allocations per run (deterministic, exact), a slowdown of more than
`--tolerance` (default 25 percent, and more than 20 ms in total, so timer noise is ignored); decreases are
reported as IMPROVED/FASTER. `golden/*.txt` are the reference outputs, written from Elm 0.19.1; `build/` and
the run files in `results/` are scratch (see `.gitignore`); save your own baseline on your own machine,
timings are machine specific.
