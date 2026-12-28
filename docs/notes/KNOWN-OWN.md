# KNOWN-OWN: the pass Known keeps its result on every program

Branch `fix/known-own` from feat/check-fallback 8a2ba0652, with fix/post56 f64d0a7d5.

Known checks at its end that the program is closed (`Known.checkClosed`) and otherwise goes on with the program that it was given. It did so
in silence on the compiler's own source and on 15 of the test programs. A lifted clone finds its captured variables by name where
it is referred to; `mdLifted` names its owner, the clone that binds them.

## Causes

| Example | What happened | The refused program | Repair |
|---|---|---|---|
| `decoders_1` in `Json.Decode.oneOf` (known18) | Rule 1b (`spineCase`) replaces the head and tail of a static list in the branch, not in the lambdas of the branch that capture them | not closed: the pass was wrong | `KnownScope.bindCaptured`: a variable that a lifted clone captures stays bound by a `let` |
| `args` in `Mono.ContainerMembers` (known19) | InlineMatch writes a lambda out in its owner. A lambda inside it is copied with the owner's family, but its owner is not in the family, and the copy got the owner of the whole copy | closed, but the copy's owner was wrong | `KnownScope.ownerIn`: the copy of the nearest owner that was copied |
| `chunk` in `JsOverlay.console` (known20) | Cte writes the result of a value in place of its body. The lambdas of the body are dead and their variables gone | closed: nothing reaches the lambda | `KnownOwners.settleOwners`, before Known: it is dropped, with the dead clones lifted out of it |
| `view = page picture` (dom/keyed KStale, graphicsvg) | BrowserProgram moves an argument of `main` into the program's `view`; its lambda still named `main` as owner | closed, but the owner was wrong | `settleOwners`: the clone that refers to it and binds the variables becomes the owner |

`checkClosed` is unchanged. In Cte's verify mode the lambdas of an initialiser now belong to the copy that keeps it.

## The compiler's own source

FMN_STRICT_CHECKS=1 accepts it; before, the check listed 149 errors. The same translated source for both compilers (feat/check-fallback 9e040fe0f), so "before" is the
program without the result of Known:

| | before | after |
|---|---|---|
| Haskell compiler, `+RTS -N1 -A64m`: instructions | 341.6 and 343.1 billion | 404.0 and 404.7 billion |
| the same: peak memory | 2.14 to 2.18 GB | 2.24 to 2.62 GB |
| C | 97.7 MB | 117.8 MB |
| C step (e1build): peak | 2,589 MB | 2,421 MB |
| gcc -O1, one file: CPU, peak | 219.9 s, 9,267 MB | 259.1 s, 9,963 MB (the cap is 10,240 MB) |
| executable | 35.1 MB | 40.6 MB |
| self-hosted compiler, known15 to C: instructions | 1.792 billion | 1.665 billion (-7.1%) |
| self-hosted compiler, its own source to C: instructions | 430.7 billion | 398.5 billion (-7.5%) |

The growth is what Known always did on this source (170,606 nodes added before the repair, 170,642 after); its result was thrown away.

## The C step in several files

`e1build.py` and `fixedpoint.py` compile the compiler's own C as CS-2 divides it: `FIRMIANA_SPLIT_C=1` makes `--output=x.c` write `x.parts/` beside `x.c`
(NativeSplit.writeBeside), and `firmiana-tests/t5/ccparts.py` compiles the 32 parts, the kernels and the pages' files (46 files), at most 4 at a time
(FIRMIANA_CC_JOBS), and measures all compilers together. `x.c` is as before, and the fixed point compares it. `--one-file` or `E1_ONE_FILE=1`: one file.

Decided (28 Dec): the parts are compiled at -O2, one file at -O1; e1build prints which. **Speed figures of self-hosted compilers before this commit are of
one file, -O1**, and are not to be compared with those of a build in parts.

| the same 118 MB of C, gcc | one file, -O1 | 46 files, -O1 | 46 files, -O2 |
|---|---|---|---|
| peak memory, together | 9,963 MB | 1,859 MB | 1,814 MB |
| elapsed | about 260 s | 73 s | 147 s |
| the resulting compiler, known15 to C: instructions | 1.665 billion | 1.714 billion (+3.0%) | 1.407 billion (-15.5%) |

At -O1 gcc no longer inlines what is in another file. The step by hand (-O1): three stages equal, 1,853 and 1,857 MB. The builds with clang stay one file:
winself (-O0) 4,140 MB, pgwasm (-Oz) 6,688 MB, of 10,240 MB; pgpkgs takes pgwasm's module. winself --full (-O1, by hand) was not measured.

## Every test program, to C, under FMN_STRICT_CHECKS=1

The test folders, bench, targets, corpus/apps, ElmFiccusSamples and compat-try (703 programs): 596 with the C of the compiler before, byte for byte, 11 that fell back
before and changed, 96 that neither compiler takes to C. The programs of eco-native (1,469): 1,105, 4 and 360 (348 of them expect a compile error). No
internal checker refuses one, and no program changed in which Known had not fallen back. The packages of `typed` have no `main`, so no C.
