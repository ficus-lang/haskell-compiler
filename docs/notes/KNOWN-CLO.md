# KNOWN-CLO: captured values of known closures

Branch `fix/known-clo` from integ/dec33 db3dbd551. Module `Firmiana.Mono.KnownCaps`, called by `Firmiana.Mono.Known` and `Firmiana.Mono.Twin`.
Off with `FIRMIANA_NO_KNOWN_CAPS=1`: the C of the compiler before, byte for byte.

## The fault

    vclo i f = if i <= 0 then f 0 else let w = Vector.set (i - 1) i (f i) in vclo (i - 1) (\_ -> w)

With n = 4000, 3878 steps copied the vector and 3920 objects were alive at the end; with `FIRMIANA_NO_KNOWN=1` none, peak 50. Two causes:

1. **No loop.** Known makes a copy of `vclo` for the closure `\_ -> w`. The copy holds a copy of that closure, which counted as another
   known function, so it called a second copy, and so on: 32 copies (the budget per function), then the original with a closure object, and
   round again.
2. **No hand-over.** The call `f i` became a direct call of the lifted function with `w` as an extra argument. A lifted function borrows its
   captured variables, because a closure object can be called again. So it gave `w` a new count, `Vector.set` saw two owners and
   copied, and `w` was dropped after the recursive call, which was therefore no tail call: every `w` stayed alive and the stack grew. A
   closure object that nobody else holds hands its values over when it is called (S6, S7), so the program without Known had no copy.

## What was affected

Any value held in a closure that Known sees and that the closure returns or consumes:

| held in the closure | before | now |
|---|---|---|
| Vector; record or tuple with a Vector | a copy per step, all alive | in place, no closure object |
| List rebuilt, Dict inserted into | new cells per step (100 a step for a List of 100), all alive | cells reused |
| String | all alive | peak constant |
| Dict of Vectors, by `Dict.update` | all alive | peak constant; still one copy per step, as without Known |
| two loops that call each other | a copy per step, all alive | in place; stack 24 bytes a step, as without Known (see below) |
| a closure that returns a closure | stack grew | constant |
| two closures that change places; one closure over two values; a local loop | a copy per step, all alive | in place |
| no loop: `apply (\_ -> v) i` | one copy per call | in place |
| closures over one another, `\k -> h (f k)` | one copy per call of the chain | in place |
| a closure called twice | all alive | peak constant; the first call copies, as it must |

Not affected: a partial application of a top level function, and closures that only read what they hold. A loop that wraps its closure in a
new one each step (`\x -> k (x + n)`) builds a chain by its nature; it still gets its 32 copies, which save closure objects.

## The rules

**Lineage.** A lifted function that Known copies by renaming alone does the same as the one it was copied from, up to the names of its
captured variables. A specialization is also looked up by that first function, so the copy of `vclo` calls itself. A function that
captures a replaced parameter is a different function and starts its own lineage; one that `iterCase` changed leaves the lookup.

**Lifted captures.** A direct call of a known closure calls a version of its function with the captured variables as parameters, when the
caller can give one of them up: the function may consume it (itself or through another such call), the caller owns it (a parameter, a
let or a pattern variable) and does not use it afterwards. Borrow inference then finds what is consumed. Every other call stays as it was.
A caller's own captured variables are borrowed, except in its twin, the entry for a closure object that nobody else holds; so Twin
applies the rule to the bodies of the twins, and the ordinary entries keep their code. In the twins the rule covers every lifted function
that they call directly, also one that Known did not make.

A first version that used the lifted function at every call cost the program `state` 5.7% more instructions: a captured function that is only
called needs no count while it is borrowed.

## The C of the programs

62 programs of bench/ and of the workspace's bench/ (7 more do not compile with either compiler: missing packages): 13 change.
User cycles: the median over 8 random layouts of the same code (calc: 28), least of 4 to 5 runs each, base and new in turn, on a machine
with other work. Two builds that differ only in layout are up to 15% apart here, so a single build says little.

| program | instructions | cycles |
|---|---|---|
| calc | -0.6% | +0.8% |
| calc-adapted | -0.2% | +0.3% |
| parse_json | -4.0% | -2.5% |
| parse_json-adapted | -0.2% | -0.2% |
| unify | -10.9% | -8.7% |
| words_trie | -8.7% | -13.9% (12 M cycles in all); its C goes from 1.25 to 0.74 MB, 32 copies of a loop are one |
| state (bench/clo-ret) | -2.0% | -5.2% |
| regex-start | 0.0% | -1.5% |
| k-nucleotide, CountPrimes, CountSplit | 0.0% | equal within the noise (one layout) |
| CountPage, PageTrace | not run | the change is the one of CountPrimes |

The compiler's own C: `docs/notes/KNOWN-CLO/own.sh`, step of the job knownclo (sizes, and the self-hosted compiler with the rule off and on).

## Tests

`fbip_check.py`, rows `known-*` (program `firmiana-tests/fbip/known`): 15 shapes at n = 1000, 2000 and 4000, with bounds on copies, allocations,
peak and touched stack at each size, and the output compared with `FIRMIANA_NO_KNOWN=1`. With `FIRMIANA_NO_KNOWN_CAPS=1` every row fails.

Run on the branch before the job: fbip 66 ok, closure-n 30, borrowpath 23, k4 14, recabi 16, iter, t5, iterbid (238 compiles identical) and
a3b-identity (100 identical) pass. iterfuse has 8 failures, the same 8 as integ/dec33 (fusion missed in FuseChain, FuseCapture, FuseVector,
FuseNested, FuseCollect): not from this branch.

## Left open

Two functions that call each other and store with `Vector.set` use 24 bytes of stack a step with and without Known: the address of the
stored value is taken, so gcc does not make the call a jump.
