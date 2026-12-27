# CS-9: one-thread work repeated in the passes

26 Dec 2026, perf/cs9 on perf/cs7 8256afd66. The result of every pass is the same, and so is the C.

## The 2.5 s of C generation outside every `gen:` row

The self-hosted compiler evaluates a `let` where it stands, so what `CGen.Program.generateFor` found before its first line was in no row:
the captured variables, the layouts, the managers, the loops of the stride guards, the static values and their closures. The Haskell
compiler evaluated the same things inside later rows. Each now has its row (`gen: captures`, `layouts`, `managers`, `fast loops`,
`static data`); on the own source all but 0.1 s of the C generation is in rows. A new table of `generateFor` or `program'` is made with
`made ROW size (\_ -> ...)`, not with a `let`.

## What was repeated

Sampled call graphs of the self-hosted compiler on its own source (`perf` is refused by the system's policy; a SIGPROF sampler with
`backtrace` instead), and timers in a copy of the Haskell compiler. Seconds over the whole compile; a Haskell timer includes the garbage
collection that falls into it, and what an earlier pass left unevaluated.

| Place | Cause | self-hosted | Haskell | |
|---|---|---|---|---|
| `Free.captures` | 21 times the whole program: every body read twice, all its references in two maps, rounds that start with every clone | 8.2 | 9.3 | repaired |
| `BorrowCalls.morePassed` (borrow inference) | a round reads the levels of the round before, so clones are read again; what every call passes goes through a map | 2.5 | 3.0 | repaired |
| `KnownCaps.lift` (known functions, twins) | the direct calls of every body found up to three times, all references of all clones in a map; `captures` is in it (0.8) | 1.9 | 3.3 | repaired |
| `Kernel.kernelSig`, `kernelArity` (420 000 calls) | lists searched by string; the self-hosted compiler also built the list for each call | 1.9 | 2.4 | repaired |
| `CGen.Pieces.wordsOf` | the text split by copying, four more searches for the whole lines; self-hosted: `take 3` made a list of the whole piece | 1.5 | 8.6 in 8 workers | repaired |
| `Ir.exprRefs` outside `captures` | a list of children at each node of the program, in most passes | 1.7 | not measured | left |
| `Type.Dump.render` (front end) | no repetition found, many small things | 1.3 | not measured | left |
| `Inline.table` without `captures` | three times the whole program, `quietClones` in it | 0.8 | not measured | left |
| `Unbox.wrapperUses` | made without FIRMIANA_UNBOX_STATS; a search through all workers for each clone | 0.5 | 0 (lazy) | left |
| `HoistCheck.nonRetaining` | every round filters the whole set | 0.6 | not measured | left |
| `ManagerTable.kernels` | three walks of the whole program | 0.5 | not measured | left |

Specialize, type check, lift constants and hoisting: nothing else over 0.5 s that is repeated; their time is spread over the
walk itself, the maps, and freeing the old program.

## The repairs (the slice ends after five)

1. `Firmiana.Mono.Captured`: each body read once; the sets are found from the last clone to the first, because a lifted clone comes after
   its owner, and again only where something grew. A clone that is not lifted captures nothing in a right program; if one does, all
   clones are in the search, as before. `Rc.Top` makes the table once for itself and the borrow inference.
2. The kernel tables are maps and values of their module.
3. `morePassed`: each clone sees what those before it raised. The fixed point is the least one, so the order does not matter.
4. `KnownCaps.lift`: one table of direct calls to the functions that may be lifted; only the references to clones that may go.
5. The digest of the C: `TextScan.after` gives the pieces as far as they are read; one search for the whole lines.

Trap: in the port `Set.minView`, `lookupMin` and `findMin` read the whole set (`firmiana-tools/t5/lib/T5/Set.fmn`, `Map.fmn`). A work list
with `minView` took 44 s there and nothing in the Haskell compiler.

## Measured

The compiler's own source to C, Ryzen 7840HS, medians of three rounds in turn, exclusive lock. Haskell: `+RTS -xn -A16m -M9g`, 8 workers.

| | Haskell CS-7 | CS-9 | self-hosted CS-7 | CS-9 |
|---|---|---|---|---|
| wall | 58.5 s | 51.9 s | 54.2 s | 46.6 s |
| CPU | 91.2 s | 78.3 s | 53.5 s | 46.0 s |
| peak | 2.32 GB | 2.36 GB | 0.90 GB | 0.90 GB |
| borrow inference | 5.0 s | 4.3 s | 5.3 s | 3.7 s |
| known functions | 5.6 s | 6.0 s | 5.4 s | 5.3 s |
| specialize | 10.4 s | 9.8 s | 5.1 s | 4.6 s |
| lift constants | 3.9 s | 3.5 s | 2.7 s | 2.5 s |
| hoisting | 2.6 s | 2.0 s | 2.7 s | 1.8 s |
| checkers | 2.0 s | 1.4 s | 2.9 s | 2.2 s |
| C generation | 6.7 s | 5.5 s | 7.4 s | 6.6 s |

The garbage collector of the Haskell compiler: 14.8 to 13.3 s of it.

## Tests

Binary: elmficCS9 (7dc5a0eca; later commits change only this note). Reference: elmficCS7, byte for byte.

- The own source: one hash (ea5d2cb99633ccb6) from both compilers, both before and after.
- The suite, the examples and the test and bench programs, native, WASM and JS: 977 the same, 65 refused by both, no difference.
- `captures` against the function before CS-9, in a copy of the compiler that makes both and stops at a difference, also with every clone in
  the search: the own source and 200 builds of the test programs, no difference.
- By hand through gates.sh, all passed: workers, borrowpath, readorder, inlineq, hoist1, csplit, iterfuse, once, k4, liftconst.
- Everything else is in the night queue's job `cs9` (all steps the branch affects).
