# CLO-RET: closure calls that return structs (design, 21 December 2026)

No compiler change. Branch `design/clo-ret` from c7768bc0, compiler `bin/elmficINTEG27b`, trial scripts in
`bench/clo-ret/`. "Slots" is the flat struct of rule 2 (W7a, `Firmiana.Mono.Unbox`): tag plus field leaves.

## Recommendation

Keep the entry that returns `fmn_word` and add a typed one that the call tests for:

```c
typedef struct fmn_code { void (*fn)(void); unsigned arity; void (*own)(void);
                          unsigned rsig; void (*fnr)(void); void (*ownr)(void); } fmn_code;

const fmn_code *c = FMN_CLO(f)->code;
if (c->rsig == RSIG_2_pie) s = ((fmn_s_pie (*)(fmn_ref, fmn_word, fmn_word))c->fnr)(f, a0, a1);
else                       s = unflat_pie(fmn_ap2(f, mask, a0, a1).p);
```

`fnr` returns the slots of a custom type, or the C struct of a tuple or record; arguments stay `fmn_word`; `ownr` is
the typed twin of `own`. `rsig` is a number per (arity, result type constructor, classes of its arguments), 0 for no
typed entry. A typed-only convention is not possible: the runtime, and callers that see the result as a variable,
need `fn`. The test removes any proof of which closure reaches which call.

**1. The cases.**

| case | what happens |
|---|---|
| partial application | a known one is already a lifted closure (`_pa`/`_pb`, Spec/Resolve) with a typed entry; a `fmn_mkpap` object has `rsig` 0: fallback |
| over-application | `rsig` includes the arity: fallback |
| closures of the runtime and FFI, chains over 9 parameters | their initialisers stop before `rsig`: 0 |
| the runtime calling a closure (task callbacks, JSON decoders) | `fn`: no gain, no change |
| static closures (H22-2) | they point at the same descriptor |

**2. Type variables.** Clones are keyed by class, so a variable inside the result (`Maybe ( Int, a )`) has the same
class on both sides and the ids agree. A caller whose whole result is a variable of class reference (`apply f x`)
calls `fn`. A callee whose whole result is one (`always`, `<<`) has `rsig` 0, and the caller falls back. A variable
of struct class is typed like a tuple.

**3. Ownership.** Function and arguments as today; both entries come from one stub. The slots are owned: each
reference slot holds one count, an unused one the counted sentinel `fmn_nul0`, as for a worker. RcCheck must verify
that a slots call is an unknown call whose value is taken apart exactly once, by the unpack of a `case` or as the
whole result of a worker with the same layout, and is never stored, captured or duplicated. A structure check must
verify that the worker behind `fnr` has the canonical layout of its result type and that `fn` is `box(fnr)`. The
generated `box` and `unflat` are outside RcCheck; the live-object count and `FMN_UNBOX_CHECK` cover them.

**4. Targets.** gcc, clang, TinyC and WASM (closure-maybe only) pass the trial. The call casts `fnr` to its exact
type, as WASM's indirect call requires. The trial's 24 byte structs are returned through memory.
Under `FMN_MT` only the uniqueness test of the consuming call changes (`FMN_RC_READ`); not measured. Size: calc's
text +5% with one shared dispatch, +9% with the test at each call.

**5. Specialising higher-order functions instead.** Known already does it: most of calc is direct calls. It cannot
reach a parser chosen at run time (the repro), recursion through `lazy`, parsers built by `andThen` continuations
(14.5 M closures in calc) or closures held in data, and it costs code (H22-2: own C +20%). It helps `String.map` and
list functions with literal lambdas; CLO-RET helps what is left: parser and decoder values, state functions
`s -> ( a, s )`, `Result` chains. Do both.

## What calc-adapted also needs

A typed entry needs a worker behind it, and rule 2 refuses 33 of calc's parser clones: 16 in a call cycle
(version B), 5 for a variable leaf (`found -> found`), 5 for a tail closure call, 7 for a refused tail callee.
CLO-RET itself solves only the tail closure call. Layouts are per worker family; closures need one per type.
`Maybe.andThen` and `Maybe.map` take their `Maybe` boxed.

## Soundness

1. `fn(args) = box(fnr(args))` by construction, so either path gives the same value.
2. Equal `rsig` means equal arity, type constructor and classes: one C type, one meaning of every slot.
3. Class keying makes both sides see the same result classes; where the callee knows less, `rsig` is 0.
4. The fallback is the present call followed by the present field reads.

Trial: both paths give the reference output, no live object, no sentinel drift; calc is clean under ASan and UBSan.

## Measured

User-space cycles and instructions (G), lowest of 3 pinned runs, one at a time.

closure-maybe, 20 M items:

| | gcc | clang | TinyC | WASM, wasmtime |
|---|--:|--:|--:|--:|
| as generated | 0.60 | 0.87 | 7.56 | 1.76 |
| typed entry, tested call | 0.15 | 0.16 | 2.92 | 0.73 |
| tested call, no typed entry (fallback) | 0.62 | 0.89 | 7.46 | 1.72 |

calc-adapted, full size:

| | allocations (M) | gcc cycles | gcc instructions | clang cycles | text (KB) |
|---|--:|--:|--:|--:|--:|
| as generated | 121.8 | 4.15 | 10.86 | 4.46 | 117.2 |
| library with `case` for `Maybe.andThen`, `Maybe.map` (source edit) | 97.1 | 3.86 | 8.10 | 3.97 | 115.5 |
| + slots in all known calls, closures boxed | 76.6 | 3.70 | 8.52 | 4.32 | 114.5 |
| + typed entries, one shared dispatch | 32.3 | 2.84 | 4.79 | 2.49 | 121.8 |
| + test and call inlined at each site | 32.3 | 2.10 | 4.51 | 2.23 | 125.9 |

The shared dispatch is one indirect call for all sites and mispredicts (28% of the time). Remaining allocations:
14.5 M closures, 11.9 M `Just` of `Vector.get`, 4.0 M `Expr` nodes, 1.9 M tuples boxed as closure arguments. TinyC:
43.7 to 26.3 (the first run takes 12 s). calc does not build for WASM (it reads stdin). parse_json was not edited:
it needs more layouts than the script has.

## Slices

| slice | content | sessions |
|---|---|--:|
| CR-1 | `fmn_code` fields, `gen_closure.py`; typed entries and tested calls for tuple and record results; new module `CGen/ClosureRet.hs` | 1 |
| CR-2 | canonical layout per type; workers for closure clones; `case f x of` and tail closure calls as slots sites; `box`/`unflat`; RcCheck and structure rules; new module `Mono/UnboxClosure.hs` | 2 |
| CR-3 | rule 2 version C: call cycles, variable leaves, clones below Known's base | 2 |
| CR-4 | inline `Maybe.andThen`, `Maybe.map` on a call result; built as a general rule, any small function that takes a call's result apart (`Mono/InlineMatch.hs`) | 1 |

INTEG-35: `InlineMatch` leaves a type with one constructor and a function field alone (`Mono/Recipe.hs`). It had put `Iter.foldl`, `find`, `nth` and `toVector` in place before `Known` ran, so `Known` no longer saw a call at an Iter position and did not fuse the loop (two cells for each element in iterfuse FuseCapture).

CR-1 alone serves state functions; calc and parse_json need CR-2 and CR-3 together. Each slice: full gates, and the
own sources (fixedpoint) for size and heap.

## Questions

1. Order CR-1, CR-2, CR-3, or CR-3 first (alone it gains little: 3.86 to 3.70)?
2. Test inlined at every call (text +9%, cycles -26% on calc) or shared (+5%)? I recommend inlined.
3. Keep rule 2's limit of 8 words for closure results?
4. Typed arguments too (structs are boxed there as well)? I would wait for CR-3.
