# Morphic paper benchmarks (MORPHIC-1)

Ports of groups 1 and 2 of `bench/notes/MORPHIC.md` (cfold, deriv, rbtree, rbtree_ck, nqueens_iterative, primes_sieve,
text_stats) to Ficus, with the paper's inputs and repetition counts, against Morphic (borrow inference and Perceus
modes) and the Koka originals. Morphic is built by `bench/notes/rebuild/morphic-build.sh`, Koka 3.2.9 by `koka.sh`.

    python3 bench/morphic/build.py --dir DIR          # inputs, Ficus and Koka programs, outputs checked byte for byte
    python3 bench/harness/run.py --cases bench/morphic/cases.json --dir DIR [--dry]

`build.py --golden` rewrites `*/expected.txt` from the Morphic borrow-inference output. `nqueens_functional` has only
the Koka program (it needs `Vector.pop` or a rewrite; group 4).

## Timing

The paper times only the profiled function; `run.py` times the whole process. The Ficus and Koka programs print
`kernel_ms T` (all repetitions) on stderr. Morphic programs write theirs when `MORPHIC_PROFILE_PATH` is set.
`run.py` records neither yet, so for text_stats in particular (5.6 MB read and split, untimed in the paper) the
process time is not the paper's number.

## Where the ports differ from the Morphic sources

- primes_sieve: Morphic's lazy `Iter` pipelines are recursive loops.
- text_stats: Morphic's byte-array strings are `String`; words are split with `String.words`; input is read at once.
- Input is read with `Console.readAll`, not line by line.
- rbtree, nqueens: Koka uses `int32` (upstream), Morphic and Ficus 64-bit Int. Koka's `int` in cfold, deriv and
  rbtree_ck is arbitrary precision.
