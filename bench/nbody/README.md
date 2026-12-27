# BENCH-NBODY (27 December 2026): variants that were not kept

Sources tried in place of `bench/clbg/n-body/src/Main.fmn` (build them in that folder's place):
`A.fmn` two partners of one body at once, `B.fmn` five bodies written out with the 10 distances first,
`C.fmn` any number of bodies with the magnitudes in a second vector. `record-call.fmn` shows the gcc
cost of a record passed to a function that is not inlined. Figures: the workspace's
`bench/notes/PERF-OUTLIERS.md`.
