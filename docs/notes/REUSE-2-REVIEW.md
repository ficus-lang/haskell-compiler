# REUSE-2 part 1: soundness review (REUSE2-REV)

22 Dec 2026, review/reuse2 from perf/reuse2 bb773c84 (2d, 2a, 2b), `bin/elmficREUSE2a`. No compiler code changed, no build.
Scripts: `review/reuse2/`.

## Verdict

**Merge.** No unsound case found. Both measured losses come from a rule that is wider than its purpose (section 4); neither
is a soundness matter. Both fixes are small and belong before or in slice 2c.

## 1. What was run

Three attack programs, now gate cases:

- `reuserev` (steps `examples`, `rcfaults-big`): boxed records and tuples used after the reuse, closures capturing parts, let bound parts,
  aliases, three levels of cells, one cell under two parents, several tokens (one held across a call), lists of lists,
  strings, floats, functions in cells, a static tree; the owned scrutinee with callers that keep, lend, map or store.
- `reuserev2` (`examples`): views of an outer match live when the same value is matched again, a root with the same child
  twice, local functions and lambdas as owners.
- `F8Reuse` (`mtf1`): one tree and seven shapes shared by 8 workers and the parent.

Each function also runs on values whose first n levels (0 to 4) are new cells around a held value, so every cell of a
pattern is met unique and shared.

Six settings of the switches, gcc and clang, `-O2` with `FIC_CHECK`, `FIC_DROP_ALL`, `FIC_STATS`, and `-O1` with ASan and
UBSan: one output, equal to Elm 0.19.3's, 0 live objects, no report. tcc, and wasm32 under wasmtime: equal.

## 2. The questions

1. **A cell reused while something points into it: not found.** Pattern variables are loaded when the arm starts, before any
   count is tested. A view from an outer match of the same value has its own count by then, so its cell is seen as shared.
   A used alias refuses the pattern.
2. **Counts above 1, MT: sound.** One cell under two parents: the first test sees 2, the second 1. MT: a token is made only
   where `FIC_RC_READ(x) == 1`; a flagged count is never 1, and the crossing walk flags every cell two domains can reach. The
   claim holds: `fic_drop_shared` releases, it never makes a token. A cell moved to this domain is freed, not reused
   (`fic_reuse` compares the class byte, which has the crossed bit). F8Reuse: 112 runs (4 settings; `-O2`, ThreadSanitizer,
   ASan with `FIC_CHECK`; 0 and 4 workers), one output, no report.
3. **Owned scrutinee: sound.** Ownership is a choice of signature that the Rc pass and RcCheck follow. A scrutinee that is not
   a variable, or is a view, is not specialized.
4. **Volatile loads: correct.** Reading a plain object through a volatile lvalue is defined in C99; that the read is made as
   written is GCC and Clang practice, on which only the speed depends. wasm32 loads a 4-byte reference this way too:
   harmless. 1307 volatile loads in 7 C texts, none for a variable not named again.

## 3. Fault injection

- **Checker** (`FICUS_RC_MUTATE`): reuserev 187 tree faults and 365 others, reuserev2 79 and 142: all 773 refused.
- **The programs**: each uniqueness test in the generated C replaced by `if (1)`, one at a time, under ASan. Seen, in the
  programs' own functions: reuserev 95 of 99, reuserev2 27 of 33, F8Reuse 27 of 29; the rest are cells that are always new.
  Before the level sweeps: 41 of 88 and 20 of 34.

No fault kind swaps two field indices inside one cell (RcCheck has the check, in `specOf`): add it with the keep-set fault
of 2c.

## 4. The two losses

**lisp, 2b (+1.7% instructions).** `FIC_STATS`, 2b on against off: 17,168,730 more allocations and exactly as many fewer
reuse hits; 45,220,080 more dups and drops.

- *A parameter's token takes an application that a better token had.* `evalForm`: `SSymbol name -> case HashMap.get name env
  of Just value -> Ok value`. Before, the `Just` cell (always unique) became `Ok`. Now `form` is owned, its token is placed
  first and takes `Ok value`; the `Just` cell is freed. `form` is a node of the interpreted program, never unique: the
  tokens 2b added in lisp hit 0 times.
- *Owned with no caller that can pass a unique value* (`evalForm`, `quote`, `paramName`, `evalBinding`, `parseForm`): every
  argument is a view of a borrowed tree or a vector element.

Proposed: where two tokens fit one application, the token of a call result or new cell wins over a parameter's; the reuse
rule owns a parameter only if some call passes an owned value at its last use.

**deriv, 2d (+2.3% instructions).** All of it is in `count` (callgrind: 143.9 M to 159.7 M; `add`, `mul`, `d` equal or
lower), a read-only walk: `Add f g -> count f + count g`, where `g` must now be loaded before `count f`. No cell is built
there, so the stall that 2d removes cannot occur. Volatile loads taken out of functions that build no cell (C edit):

| instructions | off | 2d | 2d only where a cell is built |
|---|--:|--:|--:|
| deriv | 659.25 M | 674.46 M | 658.71 M |
| rbtree | 17.395 G | 16.480 G | 16.464 G |

Proposed: a volatile load only in an arm that stores pattern variables into a new cell. "Only neighbouring fields" (design
question 3) does not help: 675.00 M.

## 5. Older than REUSE-2

`-DFIC_DROP_ALL` with worker threads stops ("free of an object that is not live") in every setting, all off included, as
PT1-REV found; with `FIC_WORKERS=0` it passes.

## 6. Not done

Cycles were not measured again (loaded machine; instruction counts are exact). The proposed rules are measured by C edits
only. The new cases have not run inside their gate steps yet (nq job `reuse2rev`).
