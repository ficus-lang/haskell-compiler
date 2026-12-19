# STACK-1: the stack depth of the self-hosted compiler (19 Dec 2026, fix/stack1 from integ/dec22 a2cec6cb, `bin/elmficSTACK1`)

Also carries PG-1's `Kernel/Builder.fic` (7216da62), needed by the WASM build.

**Measuring.** Native: an LD_PRELOAD probe sizes the program thread's stack (the sweep; `ulimit -s` does not reach that thread),
reads its touched pages (exact peak), samples call stacks. WASM: pg_check (node, 4 MB stack); before: PG-1/PG-2.

| peak stack | native before | kernel loops | + Spine | WASM before | loops | + Spine |
|---|---|---|---|---|---|---|
| Vector program | 580 KB | 580 KB | 56 KB | 2,097 KB | traps | 161 KB |
| counter, cold packages | 524 KB | 224 KB | 32 KB | 1,881 KB | 766 KB | 96 KB |
| elm-spa-example cold | 364 KB | 224 KB | 48 KB | 1,295 KB | 766 KB | 166 KB |
| elm-compiler-in-elm cold | 15,336 KB | 252 KB | 72 KB | 56 MB | | 185 KB |

Sweep: all pass at 96 KB after; at 512 KB counter and Vector failed before.

**The recursions.** All were binds of the store monad (`Persistent.chain`): its last call is not a C tail call (the pair is
boxed again) and WASM has none, so every bind keeps its frame until the chain ends.
1. Loops over lists (`forM_`, `mapM_`, `foldM`, `mapM`; t5: `Persistent.forEach`, `foldl`, `traverse`): a frame an element.
   Deepest: `generalize`/`poolToRankTable` over a pool, about 100,000 in elm-compiler-in-elm. Fix: the four are self tail
   recursive (C loops) in `kernel/Compiler/Type/Store/Persistent.fic`; same actions, same order. No Haskell change.
2. The solver's chain of `let`s (`CLet ... subCon`; a module's top level is one): about 14 frames a definition, 290 levels in
   the Vector overlay. Fix: `Type/Spine.hs` (new) goes down the chain in `Store.loop`, keeps the work after each `subCon` in a
   list, then does it innermost first with `foldM`. `Solve.solveLet` holds the two `CLet` cases, moved, the recursive call
   replaced by `Spine.Descend`. `Store.loop` is new in `Type/Store/{Persistent,Mutable}.hs`, `Store.hs`, and a loop in
   `Persistent.fic`; `check/store/Main.hs` runs it 1,000,000 rounds at 256 KB. Store operations and their order are unchanged.

**Cost** (instructions:u, T5-SO's perfmeasure.py, medians of 3; "suite": `make` of counter, the 13 runall programs and spa):

| | self-hosted before / loops / + Spine | Haskell before / after |
|---|---|---|
| test1 cold | 17.257 / 16.886 / 16.899 G | 25.433 / 25.438 G |
| dx0 cold | 7.340 / 6.942 / 6.958 G | 3.661 / 3.663 G |
| dx0 warm | 4.870 / 4.591 / 4.600 G | 2.319 / 2.321 G |
| suite cold | 20.063 / 19.200 / 19.260 G | 4.220 / 4.229 G |
| spa cold | 5.055 / 4.801 / 4.816 G | 1.090 / 1.092 G |

Self-hosted 3 to 6 % faster; Spine costs 0.1 to 0.3 %; Haskell under 0.3 %.

**Tests.** tests/types, exit code and text of all 287: Haskell before = after (but the known 1897 flake);
self-hosted before = after; self-hosted = Haskell but GLSL. pg_check `--elmc` (4 MB, node's default V8 stack): 17 of 17 same.
PG-2's browser test, headless Chrome and Firefox, this branch's WASM at 4 MB, `project.tar` replaced by the bare app.tar: 13 of 13
each; also with a home of sources only (packages built cold in the Worker): 13 of 13 each. t5, fixedpoint, winself, types,
effects-e2/e3: nq job `stack1`.

**Open.** PG-2's prebuilt project bundle is no longer needed (feat/pg2, not changed here). A runaway unification still uses
about 1 MB native a slice (T5-SO's 1000 steps).
