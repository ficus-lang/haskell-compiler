# ANN-jsfeat: Vectors and Iterators on the JavaScript back end

Announcement claim 5. Measured 2026-12-11 at d2557145 with `bin/elmficHead`, node v21.5.0, gcc -O2.
Reproduce: `python3 firmiana-tests/jsfeat.py --elm BIN [--time]` (gate step `jsfeat`).

## Result

95 Iter and Vector test programs, each built to C and to JavaScript, stdout compared byte for byte.

| outcome | programs |
|---|---:|
| same output | 85 |
| different output | 2 |
| refused by the JavaScript back end (a clear compile error) | 8 |

Vectors and Iterators work on JavaScript. None of the 10 exceptions is a wrong result from a Vector or Iter operation:

| program | outcome | cause |
|---|---|---|
| iter/Numeric | differs (3 lines) | `Int64` is a JavaScript number: ranges at the 64 bit limits are rounded above 2^53 |
| iterfuse/RangeEdges | differs (4 lines) | the same, for `Int` and its ranges |
| iter/Selectors | refused | `where` lines over `toIter` / `fromIter`: not attached on JavaScript yet |
| a4br/cases/own-stress | refused | `derive` lines are not supported on JavaScript |
| a4br/cases/ops-paths | refused | the same |
| attach/a4b-containers | refused | the same |
| attach/a4b-hash | refused | the same |
| attach/a4b-sort | refused | the same |
| attach/a4c-unshowable | refused | the same |
| attach/sized-misc | refused | a `comparable` variable used at `Int8` (slice JS-e) |

Also run, both clean: the 40 generated Vector cases of step `jsc` (jsc2-*, vfuzz-*, vfuzz64-*: 39 same, 1 known, a `Float32`
in a polymorphic vector) and step `jsvec-ports` (141 cases, 0 failed).

Not covered: reject cases; `extern` programs (C only by design); programs that need their own port driver (covered by
`jsvec-ports` for JavaScript, not compared with C here).

One host-visible difference that the comparison normalises: a `Vector Int` sent through a port reaches JavaScript as a typed array
(`JSON.stringify` gives `{"0":1,...}`), where the C binary prints `[1,...]`.

## Speed ("slowly")

Only four programs run long enough in C (about 10 ms or more) for a ratio of compute time to mean anything. Two runs, best of 3,
node's startup subtracted, on a machine that was also running other jobs (load 8 to 10 on 16 cores):

| program | what it does | JS / C, run 1 | JS / C, run 2 |
|---|---|---:|---:|
| sort | Vector sorting, dev build | 6.0x | 6.2x |
| jsvec-bench/s1 | worst case: updates of an old vector version | 24x | 13x |
| jsvec-bench/sieve | byte vector sieve, `--optimize` | 36x | 56x (C 8 ms) |
| jsvec-bench/nbody | Float vector n-body, `--optimize` | 38x | 33x |

**Median: 30x in run 1, 23x in run 2.** A fair wording: "on JavaScript typically 20 to 40 times slower than native C, 6 times at
best in these tests". These are rough figures, not a benchmark: four programs, a loaded machine. They compare with native C, not
with Elm.

The other programs finish in a few milliseconds. For them the whole process time (startup included) has a median ratio of 36x,
which mostly measures node's startup.

## Problems found (not fixed)

Sizes are estimates of the work, not measured.

| item | programs | size |
|---|---:|---|
| `derive` (compare, hash, toString) not supported on JavaScript | 6 | large: a slice of its own |
| `comparable` / `number` variable at a sized or custom type on JavaScript (JS-e, already planned) | 1 | large |
| `toIter` / `fromIter` not attached on JavaScript | 1 | medium |
| `Int` / `Int64` limited to 2^53 on JavaScript (Elm behaviour; a limit to state, not a bug) | 2 | no change proposed |
| stale test `firmiana-tests/programs/30-vecheap`: its `add` member no longer type checks (left out; in no gate step) | - | small |

`firmiana-tests/a4br/cases/own-vector` (a project module named `Vector`) is also left out: the C generator refuses it by design.

## Per program

Run 1. "JS / C" is given only when C takes at least 10 ms. Times have the empty-process startup subtracted (node 18.6 ms, C 0.5 ms);
the last column adds it back. "dev" means `--optimize` was refused because the program uses `Debug`.

| program | JS build | C ms | JS ms | JS / C | whole process JS / C |
|---|---|---:|---:|---:|---:|
| iter/Basic | dev | 2.0 | 327.4 | - | 138x |
| iter/Members | dev | 0.2 | 5.6 | - | 35x |
| iter/Sugar | dev | 0.3 | 8.7 | - | 34x |
| iterfuse/CaptureStep | dev | 0.2 | 6.6 | - | 36x |
| iterfuse/CaptureWorker | dev | 0.3 | 7.8 | - | 33x |
| iterfuse/FuseCapture | dev | 0.1 | 10.7 | - | 49x |
| iterfuse/FuseChain | dev | 0.3 | 14.7 | - | 42x |
| iterfuse/FuseCollect | dev | 0.2 | 11.3 | - | 43x |
| iterfuse/FuseNested | dev | 0.2 | 16.9 | - | 51x |
| iterfuse/FuseVector | dev | 0.2 | 11.7 | - | 43x |
| iterfuse/InPlaceMap | dev | 0.4 | 12.1 | - | 34x |
| iterfuse/NoFuse | dev | 0.2 | 7.5 | - | 37x |
| iterhoist/I1Collect | dev | 0.1 | 5.5 | - | 40x |
| iterhoist/I2Update | dev | 0.7 | 12.3 | - | 26x |
| iterhoist/I3InPlace | dev | 0.1 | 7.0 | - | 43x |
| iterhoist/I4Early | dev | 0.1 | 6.2 | - | 41x |
| hoist1/A1Fill | dev | 0.2 | 7.5 | - | 37x |
| hoist1/A2Helper | dev | 0.1 | 5.7 | - | 40x |
| hoist1/A3Swap | dev | 0.2 | 5.8 | - | 35x |
| hoist1/A4Push | dev | 0.2 | 6.8 | - | 36x |
| hoist1/A5Strings | dev | 0.1 | 4.8 | - | 39x |
| hoist1/A6Nested | dev | 0.1 | 4.3 | - | 38x |
| hoist1/A7Fresh | dev | 0.1 | 7.6 | - | 44x |
| hoist1/A8Reader | dev | 0.1 | 6.3 | - | 42x |
| hoist1/R1SharedList | dev | 0.1 | 7.2 | - | 43x |
| hoist1/R2Closure | dev | 0.2 | 5.8 | - | 35x |
| hoist1/R3Log | dev | 0.1 | 5.4 | - | 40x |
| hoist1/R4Tuple | dev | 0.2 | 9.8 | - | 41x |
| hoist1/R5Later | dev | 0.4 | 7.2 | - | 29x |
| hoist1/R6Other | dev | 0.1 | 6.6 | - | 42x |
| hoist1/R7Port | dev | 2.7 | 10.7 | - | 9x |
| hoist1/R8Keeper | dev | 0.4 | 5.9 | - | 27x |
| hoist1/R9Early | dev | 0.2 | 9.6 | - | 40x |
| jsvec-bench/bytes | optimize | 8.1 | 110.6 | - | 15x |
| jsvec-bench/nbody | optimize | 79.3 | 3011.0 | 38.0x | 38x |
| jsvec-bench/s1 | optimize | 347.6 | 8452.1 | 24.3x | 24x |
| jsvec-bench/sieve | optimize | 11.1 | 401.3 | 36.2x | 36x |
| iter/shadow/noimport | dev | 0.1 | 3.8 | - | 37x |
| iter/shadow/vector | dev | 0.3 | 7.8 | - | 33x |
| programs/29-vectors | dev | 0.6 | 23.4 | - | 38x |
| sort | dev | 11938.8 | 71873.0 | 6.0x | 6x |
| vec/Vec | dev | 0.3 | 10.1 | - | 36x |
| vecdiff/VecDiff | dev | 7.1 | 79.3 | - | 13x |
| vecorder/VecOrder | dev | 0.2 | 12.9 | - | 45x |
| vecself/VecSelf | dev | 0.4 | 9.3 | - | 31x |
| k4/K4Vector | dev | 0.2 | 24.1 | - | 61x |
| recabi/RecVector | dev | 0.2 | 8.5 | - | 39x |
| lazy1/Bridge | dev | 0.3 | 6.2 | - | 31x |
| lazy1/Holders | dev | 0.2 | 6.9 | - | 36x |
| lazy1/Values | dev | 0.3 | 7.8 | - | 33x |
| modrule/core | dev | 0.5 | 6.1 | - | 25x |
| modrule/local_fmn | dev | 0.4 | 9.4 | - | 31x |
| modrule/pkg | dev | 0.3 | 7.7 | - | 33x |
| prelude1/aliasimp | dev | 0.4 | 4.9 | - | 26x |
| prelude1/bare | dev | 0.3 | 5.9 | - | 31x |
| elmmode/vectorfmn | dev | 0.1 | 5.8 | - | 41x |
| guide/v-array-same | dev | 0.2 | 8.5 | - | 39x |
| guide/v-basic | dev | 0.3 | 11.1 | - | 37x |
| guide/v-fast | dev | 0.5 | 8.6 | - | 27x |
| guide/v-js | dev | 0.3 | 5.3 | - | 30x |
| guide/v-local | dev | 0.1 | 5.9 | - | 41x |
| guide/v-nested | dev | 0.3 | 5.9 | - | 31x |
| guide/v-repeat-shared | dev | 0.2 | 10.3 | - | 41x |
| guide/v-slice | dev | 0.6 | 7.5 | - | 24x |
| guide/v-slow | dev | 0.7 | 8.3 | - | 22x |
| guide/v-warn | dev | 0.3 | 7.0 | - | 32x |
| a4br/cases/own-vector-member | dev | 0.2 | 5.2 | - | 34x |
| a4br/cases/own-vector-member-fn | dev | 0.1 | 4.6 | - | 39x |
| attach/a3b-eq-vector | dev | 0.1 | 3.6 | - | 37x |
| attach/a4c-f4-own-vector-fn | dev | 0.1 | 4.9 | - | 39x |
| attach/g30-ops-float32 | dev | 0.3 | 13.3 | - | 40x |
| attach/g30-ops-int16 | dev | 0.4 | 12.3 | - | 34x |
| attach/g30-ops-int32 | dev | 0.3 | 9.8 | - | 36x |
| attach/g30-ops-int8 | dev | 0.3 | 8.6 | - | 34x |
| attach/g30-ops-word16 | dev | 0.2 | 9.9 | - | 41x |
| attach/g30-ops-word32 | dev | 0.2 | 8.5 | - | 39x |
| attach/g30-ops-word8 | dev | 0.4 | 7.2 | - | 29x |
| attach/package-exposed-vector-sort | dev | 0.2 | 4.9 | - | 34x |
| attach/package-imports-vector | dev | 0.2 | 7.1 | - | 37x |
| attach/package-own-vector | dev | 0.2 | 5.1 | - | 34x |
| attach/package-own-vector-mixed | dev | 0.3 | 7.2 | - | 32x |
| attach/package-own-vector-sort | dev | 0.3 | 6.3 | - | 31x |
| attach/package-vector-only | dev | 0.2 | 5.9 | - | 35x |
| attach/vector-js-kinds | dev | 0.6 | 12.9 | - | 29x |
| attach/vector-js-ops | dev | 0.7 | 10.7 | - | 24x |
