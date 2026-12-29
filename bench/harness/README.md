# Benchmark harness and inventory (BENCH-0)

    python3 bench/harness/run.py [--runs 7] --name NAME [--expect FILE] --json r.json --md r.md -- CMD ARGS...
    python3 bench/harness/run.py --cases bench/harness/gourdon.json --dir DIR   # DIR holds countprimes
    python3 bench/harness/run.py --cases bench/clbg/cases.json --dir DIR   # DIR holds the Firmiana ports
    add --dry to check without timing, --only a,b for some cases

A case can name `stdin` and `expect_file`, and `threads: [1, 8]` with `lang` (see `threads.py`):
each run is pinned to that many cores and the language's own setting is passed.

`"metric": "kernel"` times the program's own kernel (`kernel.py`): a `kernel_ms T` line on stderr, or
Morphic's report in `MORPHIC_PROFILE_PATH`. Median, spread and noise rules then apply to it.

Noise (`noise.py`): a run is noisy when other processes used more than `--noise` (5%) of one core; for a case on t > 1
threads the limit is max(`--noise`, 2% x t) (16% at 8 threads). Every row has the median CPU time (user + system) and
cores busy (CPU / wall). Tests: `python3 -B bench/harness/test_run.py`.

Gate steps (`gate.py`): `bench` builds and dry runs every Firmiana program at a small size (no `bench/ref`
needed). `benchtime` times the cases of `benchtime.txt` once the machine is quiet (`quiet.sh`), results in the
workspace's `bench/results/<job>/`: `nq/submit.sh NAME WORKTREE COMMIT benchtime`, as a job of its own.

See the docstring of run.py for what is recorded. `gourdon.json` is the cases file of the prime counter.

## What exists

| where | what | runner |
|---|---|---|
| `bench/gourdon/` | prime counting, sieve, nth prime; threaded and web page variants | by hand (`web/check.mjs` for the page) |
| `bench/pagesieve/` | the port of the user's Haskell page sieve (FIRMIANA-SIEVE, bench/notes/FIRMIANA-RUST.md of the workspace; cases `pagesieve-*-firmianahs`); `gen_kernels.py` writes `src/Kernels.fmn` and `src/Dense.fmn` | `run.py --cases bench/harness/gourdon.json` |
| `firmiana-tests/bench/ann.py`, `curry/` | the 13 suite programs and 5 currying programs against Elm; `docs/BENCH-ANN.md` | `ann.py` (waits for load below 2) |

The gate steps `jsvec-bench` and `wasm-bench` are not covered here.

Reference programs on this machine (18 December 2026): primecount 8.6 and primesieve 12.15 (Fedora packages).
Newer upstream: primecount 9.1, primesieve 13.0.

## Layouts, JavaScript and compile time (BENCH-PREP)

    nq/submit.sh benchtime-js WORKTREE COMMIT benchtime        # also benchtime-compile, benchtime-layouts
    python3 -B bench/harness/gate.py benchtime --set js --elm BIN --work DIR --results DIR [--dry]
    python3 -B bench/harness/test_layouts.py
    python3 -B bench/harness/test_fmnflags.py

`--dry`: one run per row (per layout), outputs checked, no times, no wait for a quiet machine.

Where the harness compiles Firmiana's C itself, the flags are those of `fmnflags.py`, as `fmn make --optimize` has them;
`test_fmnflags.py` reads the compiler's sources and fails when they differ.

- `layouts=K` on a line of `benchtime.txt` (a Firmiana program of the suites, or a clbg C reference): K code layouts,
  interleaved, at least 3 runs each; median and spread are over the layouts' median wall times. Other rows are one layout.
- `[js]` (`jsset.py`): the programs of `ann.py` as `ann-NAME-{elm-js,firmiana-js,firmiana-wasm,firmiana-native}`; needs Node,
  `bin/elm0193`, wasi-sdk (`WASI_SDK_PATH`, default /opt/wasi-sdk).
- `[compile]` (`compileset.py`): `compile-CASE-{haskell,selfhost}` is the time to C by BIN and by the pinned
  `PINNED`; `compile-CASE-{gcc,clang,tcc}` that C to an executable. Peak RSS is the largest process. `MODES` and `CASES`
  at the top are the data: a new mode is one line. Mode `dev`: `--dev` C, then the C compiler of a development build.
  `compile-self-{gcc,clang}` compile the divided C as `fmn make --optimize` does (`ccdivided.py`: parts, -O2, its number
  of jobs; peak of all C compilers together); `compile-self-gcc-onefile` is one file, gcc -O1.
  `compile-{spa,elmc}-{elm,haskell,selfhost}-{clean,touch}` (`corpusjs.py`): two corpus applications to JavaScript.
  `PINNED` is set at the merge. `submit-set5.sh COMMIT BIN` queues the sets gate8, clbg, morphic, js, compile.
  `dry-set5.sh` runs the same five with `--dry` as one job, with the minutes of each set's builds and runs.
