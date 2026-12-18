# Benchmark harness and inventory (BENCH-0)

    python3 bench/harness/run.py [--runs 7] --name NAME [--expect FILE] --json r.json --md r.md -- CMD ARGS...
    python3 bench/harness/run.py --cases bench/harness/gourdon.json --dir DIR   # DIR holds countprimes
    python3 bench/harness/run.py --cases bench/clbg/cases.json --dir DIR   # DIR holds the Ficus ports
    add --dry to check without timing, --only a,b for some cases

A case can name `stdin` and `expect_file`, and `threads: [1, 8]` with `lang` (see `threads.py`):
each run is pinned to that many cores and the language's own setting is passed.

See the docstring of run.py for what is recorded. `gourdon.json` is the cases file of the prime counter.

## What exists

| where | what | runner |
|---|---|---|
| `bench/gourdon/` | prime counting, sieve, nth prime; threaded and web page variants | by hand (`web/check.mjs` for the page) |
| `ficus-tests/bench/ann.py`, `curry/` | the 13 suite programs and 5 currying programs against Elm; `docs/BENCH-ANN.md` | `ann.py` (waits for load below 2) |

Gate steps with "bench" in the name (`jsvec-bench`, `wasm-bench`) are not covered here.

Reference programs on this machine (18 December 2026): primecount 8.6 and primesieve 12.15 (Fedora packages).
Newer upstream: primecount 9.1, primesieve 13.0.
