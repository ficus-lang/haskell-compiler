# REV-5: final review (draft)

integ/jan43 07e3d0da7, `bin/elmficINTEG43` (sha256 2afbc223c1381b79), 1 January 2027.

Suspicions written down before the runs: (a) `callArgs` uses `fvNames`, not `neededAfter`; (b) the captures of a twin and its original are never
compared; (c) fields sorted by (length in characters, name) against the bytes of Name; (d) a wide object's spill cells are written through a pointer
type of their own and read as fmn_ref (aliasing without the flag); (e) lazyN's shape of one type against the box of another; (f) parts of a divided
initialiser: order of Debug.log; (g) results over 16 bytes through `fmn_out` with a take, a drop or a loop; (h) fmn_stop in a worker with a lock;
(i) Utf8 on slices and grown vectors; (j) NaN in the evaluator against run time.

## Findings

1. HIGH, old (9 November): (c). A record constructor sorts its arguments by characters, all else by bytes: `findings/FieldNames.elm` crashes.
