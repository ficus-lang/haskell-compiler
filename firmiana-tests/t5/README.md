# t5: the per module differential harness

`docs/T5-TRANSLATOR-DESIGN.md` section 5, steps 1 to 4 and 6. Every exposed function of the modules in `modules.txt` is called
on the same cases by the Haskell original and by the translation `firmiana-tools/t5` makes now (C output); the lines must be equal
byte for byte. Gate step `t5`.

    python3 firmiana-tests/t5/run.py --compiler ../bin/elmficHead            # the modules of modules.txt
    python3 firmiana-tests/t5/run.py --compiler ../bin/elmficHead Data.Bag   # some modules
    python3 firmiana-tests/t5/run.py --compiler ../bin/elmficHead --regen    # and write the cases into <Module>/

**A new module:** add its name to `modules.txt` (after the modules it imports and uses, which must be listed too), run with
`--regen`, commit `<Module>/`. Types are read from the Haskell sources (`hsread.py`): Int, Char, String, Bool, Ordering, (),
lists, pairs and triples, Maybe, Either, data, newtype, records, type synonyms, functions as arguments, `Eq`, `Ord`, `Num`,
`Integral` and `Show` constraints. A function with anything else is listed as `note ... not tested: why`; one the translator
leaves out as `note ... not translated: why` and counted as UNMAPPED. A derived `Ord` is tested as `compare_<Type>`.

**Cases** (`gen.py`): the limits first (Int 0, 1, -1, min, max, 2^31, 2^32; empty, one, two and 40 element lists; UTF-8 of 1 to 4
bytes, `\r`, tabs, keywords; every constructor), then random with a fixed seed, 120 per function. Function arguments are a
fixed set written in both languages: a hash of the printed arguments (so a wrong value or order shows), a small result (ties),
zero, a constant, the arguments themselves and their negations.

**Stored:** `<Module>/Cases.fmn`, `expected.txt` and `state.json` (hash of the sources, driver and cases; the functions
tested). With an equal hash `expected.txt` is used and no Haskell is compiled; otherwise the Haskell side is run again, in
the work directory only, with a note. A function that was tested and is not any more is a failure until `--regen`.

**Crashes:** Haskell prints `CRASH` for an exception; the Firmiana program dies, its case becomes `CRASH` and it is restarted at
the next case. Only the category is compared. No module of the list crashes in Haskell, so that side is untried.

**Programs:** without a list of modules the step also runs the whole programs of `firmiana-tools/t5/check` beside Haskell, with the
hand-written kernels: `check/io` (`IO`), `check/file` (files, processes, the lock, and `File`) and `check/doc` (`Kernel.Doc`).

**Not here:** step 5 (IO functions, function by function) and step 7 (the whole compiler), `Float`, `Map`, `Set`, tuples of four or more, and depth
10^5.

Differences from the design: the generator is Python beside the translator, not a `t5 harness` mode, and `state.json` stands
for the hash. The tested modules are copied with their export lists removed, so that cases can use every constructor.

**Kernels and pilots** (`pilots.py`, run by `run.py` when no module is named): the cases in `kernels/*.hs` are written once, in Haskell, in the
part of the language t5 translates. Both programs print the same lines; `want.txt` and `got.txt` are in `<work>/kernels`. A new case is one
more line in one of these modules. `pilots.py --compiler FIRMIANA --bench` also times larger cases (`KernelBench.hs`) at two sizes.

**P-result** (`presult.py`, run by `run.py` too, with a few projects): `Reporting.Result`, `Canonicalize.Pattern` and `Canonicalize.Type` on every
pattern and type of the modules of the typed corpus (`corpus/pkgs-sample`, `corpus/apps` in the workspace), as they are and changed in six ways that
give errors; the whole reports are compared. `presult.py --compiler FIRMIANA --elm-home COPY --all --bench 5`: the whole corpus, and the time.

**P-parser** (`pparser.py`, run by `run.py` too, with 60 files of each kind): the modules of `Parse/` on the typed corpus, the `.fmn` files and the type cases, as they are and changed in 28 ways that give errors; trees and whole error
texts are compared, for C and for JavaScript (other checks). `pparser.py --compiler FIRMIANA --all --bench 5`: the whole corpus (about an hour) and the time. `--files 2 --deep`: the least stack for nested and long inputs, against GHC.
