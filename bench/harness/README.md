# Benchmark harness and inventory (BENCH-0)

    python3 bench/harness/run.py [--runs 7] --name NAME [--expect FILE] --json r.json --md r.md -- CMD ARGS...
    python3 bench/harness/run.py --cases bench/harness/gourdon.json --dir DIR   # DIR holds countprimes
    python3 bench/harness/run.py --cases bench/clbg/cases.json --dir DIR   # DIR holds the Ficus ports
    add --dry to check without timing, --only a,b for some cases

A case can name `stdin` and `expect_file`, and `threads: [1, 8]` with `lang` (see `threads.py`):
each run is pinned to that many cores and the language's own setting is passed.

`"metric": "kernel"` times the program's own kernel (`kernel.py`): a `kernel_ms T` line on stderr, or
Morphic's report in `MORPHIC_PROFILE_PATH`. Median, spread and noise rules then apply to it.

Noise (`noise.py`): a run is noisy when other processes used more than `--noise` (5%) of one core; for a case on t > 1
threads the limit is max(`--noise`, 2% x t) (16% at 8 threads). Every row has the median CPU time (user + system) and
cores busy (CPU / wall). Tests: `python3 -B bench/harness/test_run.py`.

Gate steps (`gate.py`): `bench` builds and dry runs every Ficus program at a small size (no `bench/ref`
needed). `benchtime` times the cases of `benchtime.txt` once the machine is quiet (`quiet.sh`), results in the
workspace's `bench/results/<job>/`: `nq/submit.sh NAME WORKTREE COMMIT benchtime`, as a job of its own.

See the docstring of run.py for what is recorded. `gourdon.json` is the cases file of the prime counter.

## What exists

| where | what | runner |
|---|---|---|
| `bench/gourdon/` | prime counting, sieve, nth prime; threaded and web page variants | by hand (`web/check.mjs` for the page) |
| `bench/pagesieve/` | the port of the user's Haskell page sieve (FICUS-SIEVE, bench/notes/FICUS-RUST.md of the workspace; cases `pagesieve-*-ficushs`); `gen_kernels.py` writes `src/Kernels.fic` and `src/Dense.fic` | `run.py --cases bench/harness/gourdon.json` |
| `ficus-tests/bench/ann.py`, `curry/` | the 13 suite programs and 5 currying programs against Elm; `docs/BENCH-ANN.md` | `ann.py` (waits for load below 2) |

The gate steps `jsvec-bench` and `wasm-bench` are not covered here.

Reference programs on this machine (18 December 2026): primecount 8.6 and primesieve 12.15 (Fedora packages).
Newer upstream: primecount 9.1, primesieve 13.0.
