# Morphic paper benchmarks (MORPHIC-1)

Ports of groups 1 to 4 of `bench/notes/MORPHIC.md` (cfold, deriv, rbtree, rbtree_ck, nqueens_iterative, primes_sieve,
text_stats, calc, parse_json,
nqueens_functional, words_trie, unify, lisp: all 13) to Firmiana, with the paper's inputs and repetition counts, against Morphic (borrow inference and Perceus
modes) and the Koka originals. Morphic is built by `bench/notes/rebuild/morphic-build.sh`, Koka 3.2.9 by `koka.sh`.

    python3 bench/morphic/build.py --dir DIR          # inputs, Firmiana and Koka programs, outputs checked byte for byte
    python3 bench/harness/run.py --cases bench/morphic/cases.json --dir DIR [--dry]

## Roc (BENCH-ROC)

rbtree, deriv, parse_json, parse_json-adapted and json-comb (`../json-comb`) also have a Roc program (`NAME/roc/main.roc`,
shared modules in `common/roc`). `build.py` builds each three ways with `roc-build.sh` (`-roc`: Roc 0.1.0, x86-64
baseline; `-roc-native`; `-roc-nightly`) and skips a way whose compiler is not there; `roc.py` has the folders. The set
`roc` of `../harness/benchtime.txt` times each beside its Firmiana row; job `benchtime-roc`.

`build.py --golden` rewrites `*/expected.txt` from the Morphic borrow-inference output.

## Timing

The paper times only the profiled function. Every case has `"metric": "kernel"`, so `run.py` records that time, not the
process time: the Firmiana and Koka programs print `kernel_ms T` (all repetitions) on stderr, the Morphic programs write a
report to `MORPHIC_PROFILE_PATH` (they are built with `--profile`).

## Library adapted for Firmiana: calc-adapted, parse_json-adapted

calc and parse_json, the main rows, translate Morphic's parser library directly (`common/src/Parse.fmn`). The `-adapted`
rows are a second Firmiana port of the same grammars, with the library `common/src/ParseLoop.fmn`; they are labelled
"library adapted for Firmiana" and are not to be quoted without that label. Input, output and the Morphic programs beside
them are the same. What differs:

- Repetition (`many0Fold`, `many1Fold`, `sep0`, and what uses them) is a loop over one parser. Morphic's library returns,
  after each item, a new parser for the rest; its compiler turns those closures into direct calls, Firmiana allocates them.
- `guard` tests the result directly instead of through `andThen` with `pure` and `fail`.
- The recursive grammar rules are constants, tied by `Parse.lazy (\() -> expr)`, and are built once. In the main rows
  they are functions of `()`, and the bodies of `lazy` build their parsers at every use, as Morphic's sources do.

## Where the ports differ from the Morphic sources

- primes_sieve: Morphic's lazy `Iter` pipelines are recursive loops.
- text_stats: Morphic's byte-array strings are `String`; words are split with `String.words`; input is read at once.
- calc, parse_json: the parser library is `common/src/Parse.fmn`, `Array Byte` is `Vector Word8`. Top-level parsers are
  constants; those in a recursive group are functions of `()`. parse_json walks vectors by index in its state monad
  where Morphic walks a lazy `Iter`.
- nqueens_functional: `pop` is `get` and `slice` in the program (in place on an unshared vector).
- nql: the same program with lists, as Koka writes it (shared tails); a row of its own beside the vector port, Morphic and Koka
  (OUTLIERS-3). Compared with the same Morphic output.
- words_trie: the key of the trie is the bytes and a position where Morphic has a lazy iterator of nybbles.
- unify, lisp: iterators and `Array` helpers are index loops; `Array Byte` is `Vector Word8`; the hash map is
  `lisp/src/HashMap.fmn`. Where Morphic panics, the port gives a wrong value that the output check would catch.
- lisp: Morphic evaluates a debugging `match` on every result that does nothing; it is left out.
- Input is read with `Console.readAll`, not line by line.
- rbtree, nqueens: Koka uses `int32` (upstream), Morphic and Firmiana 64-bit Int. Koka's `int` in cfold, deriv and
  rbtree_ck is arbitrary precision.
