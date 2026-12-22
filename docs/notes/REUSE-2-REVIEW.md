# REUSE-2 part 1: soundness review (REUSE2-REV)

22 Dec 2026, review/reuse2 from perf/reuse2 bb773c84 (2d, 2a, 2b), `bin/elmficREUSE2a`. No compiler change, no build.
Scripts: `review/reuse2/`.

## Verdict

**Merge.** No unsound case found. Each measured loss comes from a rule wider than its purpose, not from an
unsound one; both fixes are small and fit slice 2c.

## What was run

Three attack programs, now gate cases:

- `reuserev` (steps `examples`, `rcfaults-big`): boxed records and tuples used after the reuse, closures capturing parts,
  aliases, three levels of cells, one cell under two parents, several tokens, a static tree; the owned scrutinee with callers that keep, lend, map or store.
- `reuserev2` (the same steps): views of an outer match live when the value is matched again, a root with the same child
  twice, lambdas as owners.
- `F8Reuse` (step `mtf1`): one tree and seven shapes shared by 8 workers and the parent.

Each function also runs with the first 0 to 4 levels of its argument new, so every cell of a pattern is met unique and
shared.

Six switch settings, gcc and clang, `-O2` with `FIC_CHECK`, `FIC_DROP_ALL`, `FIC_STATS`, and `-O1` with ASan and
UBSan: one output, equal to Elm 0.19.3's, 0 live objects, no report. tcc and wasm32: equal.

## The questions

1. **A cell reused while something points into it: not found.** Pattern variables are loaded when the arm starts, before any
   count is tested. A view from an outer match has its own count, so its cell is seen as shared.
2. **Counts above 1, MT: sound.** A token is made only
   where `FIC_RC_READ(x) == 1`; a flagged count is never 1, and the crossing walk flags every cell two domains can reach. The
   claim holds: `fic_drop_shared` releases, it never makes a token. A cell moved to this domain is freed, not reused
   (`fic_reuse` sees the crossed bit). F8Reuse: 112 runs (`-O2`, ThreadSanitizer, ASan with `FIC_CHECK`; 0 and 4 workers),
   one output, no report. `-DFIC_DROP_ALL` with workers stops on a double free in every setting, all
   off included: older than REUSE-2, as PT1-REV found; with `FIC_WORKERS=0` it passes.
3. **Owned scrutinee: sound.** Ownership is a choice of signature that the Rc pass and RcCheck follow. A scrutinee that is
   not a variable, or is a view, is not specialized.
4. **Volatile loads: correct.** Reading a plain object through a volatile lvalue is defined in C99; only the speed depends on
   the compiler making the read as written. 1307 volatile loads in 7 C texts, none for a
   variable not named again.

## Fault injection

- **Checker**: reuserev 187 tree faults and 365 others, reuserev2 79 and 142: all 773 refused.
- **The programs**: each uniqueness test in the C replaced by `if (1)`, one at a time, under ASan. Seen, own functions: reuserev 95 of 99, reuserev2 27 of 33, F8Reuse 27 of 29; the rest are cells that are always new.

Missing fault kind: two field indices of one cell swapped (RcCheck checks it); add it in 2c.

## The two losses

**lisp, 2b (+1.7% instructions).** `FIC_STATS`, 2b on against off: 17,168,730 more allocations and as many fewer
reuse hits; 45,220,080 more dups and drops.

- *A parameter's token takes an application that a better token had.* `evalForm`, `Just value -> Ok value` on the result
  of `HashMap.get`: the `Just` cell (always unique) used to become `Ok`; now the token of `form`, placed first, takes it and the
  `Just` cell is freed. `form` is never unique: the tokens 2b added hit 0 times.
- *Owned with no caller that can pass a unique value* (`evalForm`, `quote`, `paramName`, `evalBinding`, `parseForm`): every
  argument is a view of a borrowed tree or a vector element.

Proposed: where two tokens fit one application, the token of a call result or new cell wins over a parameter's; the reuse
rule owns a parameter only if some call passes an owned value at its last use.

**deriv, 2d (+2.3% instructions).** All of it is in `count` (callgrind: 143.9 M to 159.7 M), a read-only walk: `Add f g -> count f + count g`, where `g` must now be loaded before `count f`. No cell is built
there, so the stall that 2d removes cannot occur. Instructions off, with 2d, and with the volatile loads taken out of
functions that build no cell (a C edit): deriv 659.25, 674.46, 658.71 M; rbtree 17.395, 16.480, 16.464 G.

Proposed: a volatile load only in an arm that stores pattern variables into a new cell. "Only neighbouring fields" (design
question 3) does not help: 675.00 M.

## Not done

Cycles were not measured again (loaded machine). The 2d rule is measured by a C edit only, the 2b
rules not at all. The new cases have not run inside their gate steps yet (nq job `reuse2rev`).
