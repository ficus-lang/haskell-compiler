# Firmiana benchmarks

Measured on 10 December 2026. The same Elm source files, compiled four ways, against Elm 0.19.3.

## Summary

Time and memory relative to **Elm 0.19.3 with `--optimize`**, running on Node. Lower is better; 0.20 means one fifth.
Each figure is a geometric mean over the programs in its group.

| | Firmiana JavaScript | Firmiana WebAssembly | Firmiana native |
|---|--:|--:|--:|
| Run time, 8 compute programs | 1.01 | 0.44 | **0.20** |
| Peak memory, 8 compute programs | 1.01 | 0.74 | **0.06** |
| Run time, 5 short programs (mostly startup) | 1.01 | 0.87 | **0.05** |

- **Native** is about 5 times faster than Elm on compute work, from 2.6 times (binary trees) to 14 times (n-body), and
  uses a small fraction of the memory.
- **WebAssembly**, running on the same Node as Elm, is a little over twice as fast.
- **JavaScript** output is Elm's own: byte for byte identical for 11 of the 13 programs.

All builds of a program printed exactly the same output.

## Compute programs

Wall time of the whole process, in milliseconds (median of 7). "Elm JS" is the `--optimize` build; the ratios are
against it.

| program | Elm JS, no --optimize | Elm JS | Firmiana JS | Firmiana WASM | Firmiana native | Firmiana JS / Elm | Firmiana WASM / Elm | Firmiana native / Elm |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| bintree | 444 | 438 | 440 | 319 | 169 | 1.00 | 0.73 | 0.39 |
| sievestream | 133 | 133 | 130 | 117 | 42.8 | 0.98 | 0.88 | 0.32 |
| sievepq | 116 | 128 | 134 | 67.3 | 26.9 | 1.05 | 0.53 | 0.21 |
| wordfreq | 7739 | 395 | 389 | 181 | 104 | 0.99 | 0.46 | 0.26 |
| mandel | 659 | 654 | 664 | 133 | 79.2 | 1.02 | 0.20 | 0.12 |
| nbody | 3788 | 3745 | 3765 | 730 | 276 | 1.01 | 0.19 | 0.07 |
| fannkuch | 3270 | 4043 | 4042 | 1248 | 752 | 1.00 | 0.31 | 0.19 |
| spectral | 247 | 148 | 151 | 117 | 35.3 | 1.02 | 0.79 | 0.24 |
| **geometric mean** |  |  |  |  |  | **1.01** | **0.44** | **0.20** |

Peak memory (maximum resident set size), in MB:

| program | Elm JS, no --optimize | Elm JS | Firmiana JS | Firmiana WASM | Firmiana native | Firmiana JS / Elm | Firmiana WASM / Elm | Firmiana native / Elm |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| bintree | 116.4 | 116.4 | 116.3 | 59.3 | 14.4 | 1.00 | 0.51 | 0.12 |
| sievestream | 64.1 | 63.9 | 64.2 | 50.6 | 2.4 | 1.00 | 0.79 | 0.04 |
| sievepq | 56.3 | 52.2 | 56.4 | 50.4 | 2.5 | 1.08 | 0.97 | 0.05 |
| wordfreq | 218.8 | 184.2 | 183.6 | 76.0 | 25.9 | 1.00 | 0.41 | 0.14 |
| mandel | 69.7 | 69.1 | 68.8 | 59.7 | 6.0 | 0.99 | 0.86 | 0.09 |
| nbody | 64.7 | 64.4 | 64.4 | 55.7 | 2.4 | 1.00 | 0.86 | 0.04 |
| fannkuch | 64.7 | 64.6 | 64.6 | 50.3 | 2.4 | 1.00 | 0.78 | 0.04 |
| spectral | 53.0 | 53.3 | 53.1 | 50.0 | 2.4 | 1.00 | 0.94 | 0.05 |
| **geometric mean** |  |  |  |  |  | **1.01** | **0.74** | **0.06** |

## Short programs

These finish in under 5 ms natively, so the JavaScript and WebAssembly figures are mostly the time Node takes to start
(about 20 ms) and to load the program. They show startup cost, not execution speed.

Wall time (ms):

| program | Elm JS, no --optimize | Elm JS | Firmiana JS | Firmiana WASM | Firmiana native | Firmiana JS / Elm | Firmiana WASM / Elm | Firmiana native / Elm |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| fibonacci | 21.0 | 19.3 | 20.8 | 23.8 | 1.1 | 1.07 | 1.23 | 0.06 |
| hamming | 39.0 | 36.2 | 36.9 | 30.8 | 1.3 | 1.02 | 0.85 | 0.04 |
| hamvec | 33.4 | 32.9 | 31.0 | 27.8 | 1.2 | 0.94 | 0.85 | 0.04 |
| hamheap | 48.9 | 46.3 | 48.1 | 41.9 | 2.2 | 1.04 | 0.91 | 0.05 |
| sieve | 69.1 | 67.7 | 66.1 | 41.2 | 4.0 | 0.98 | 0.61 | 0.06 |
| **geometric mean** |  |  |  |  |  | **1.01** | **0.87** | **0.05** |

Peak memory (MB):

| program | Elm JS, no --optimize | Elm JS | Firmiana JS | Firmiana WASM | Firmiana native | Firmiana JS / Elm | Firmiana WASM / Elm | Firmiana native / Elm |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| fibonacci | 43.2 | 43.2 | 43.3 | 48.9 | 2.4 | 1.00 | 1.13 | 0.05 |
| hamming | 52.1 | 50.6 | 50.9 | 51.1 | 2.3 | 1.01 | 1.01 | 0.05 |
| hamvec | 51.4 | 51.0 | 50.9 | 49.3 | 2.4 | 1.00 | 0.97 | 0.05 |
| hamheap | 53.8 | 53.5 | 54.0 | 53.6 | 2.4 | 1.01 | 1.00 | 0.04 |
| sieve | 66.3 | 62.0 | 62.2 | 50.8 | 2.5 | 1.00 | 0.82 | 0.04 |
| **geometric mean** |  |  |  |  |  | **1.00** | **0.98** | **0.05** |

## Function calls and currying

Elm functions are curried, so how a call is written affects what it costs. Five programs each run 100 million
iterations of the same arithmetic and differ only in the shape of the call. Subtracting the loop with no call gives the
cost of that shape.

| call shape | Elm JS (ms) | Firmiana JS (ms) | Firmiana native (ms) | Elm JS: extra ns per call | native: extra ns per call |
|---|--:|--:|--:|--:|--:|
| no call (baseline) | 244 | 243 | 83.6 | - | - |
| known function, all arguments | 546 | 548 | 83.4 | 3.0 | 0.0 |
| partial application, then the call | 2007 | 1993 | 508 | 17.6 | 4.2 |
| over-application | 1432 | 1432 | 254 | 11.9 | 1.7 |
| unknown two-argument closure | 545 | 543 | 238 | 3.0 | 1.5 |

- **Known call.** Natively it costs nothing measurable. Elm's JavaScript goes through a helper (`A3`) that checks the
  function's arity at run time.
- **Partial application** (`mix k`, later given the other two arguments) is the most expensive shape natively, because
  each one allocates a closure and frees it again.
- **Over-application** (`pick i acc i`, where `pick i` returns a function of two arguments) allocates nothing natively.
  In Elm's JavaScript the arguments are applied one at a time, which creates a temporary function on each call.
- **Unknown closure** is where the gap is smallest. V8 handles it well; native code makes an indirect call and updates
  a reference count.

## What each program stresses

| program | what it does | what it mainly exercises |
|---|---|---|
| bintree | builds, checks and discards many binary trees | allocation and freeing (30 million allocations natively) |
| sievestream | primes to 1,000,000 with lazy streams | closures and custom types (5.3 million allocations) |
| sievepq | primes to 1,000,000 with a priority queue | a tree-shaped queue, plus a lazy stream |
| wordfreq | generates 200,000 words, counts and sorts them | `String`, `Char`, `Dict`, sorting |
| mandel | Mandelbrot set on a 600 × 600 grid | `Float` arithmetic, records, nested `Array`s |
| nbody | planetary simulation, 1,000,000 steps | `Float` arithmetic, updating an `Array` of records |
| fannkuch | permutations and prefix reversal, n = 10 | `Array Int` reads and updates |
| spectral | spectral norm of a matrix, n = 100 and 500 | `Array Float` reads in nested loops |
| fibonacci | Fibonacci numbers up to 2^53 | almost nothing: 79 iterations |
| hamming | Hamming numbers up to 2^53 with queues | records holding `Array`s |
| hamvec | the same with one growing `Array` | `Array.push` and `get` |
| hamheap | the same with a binary heap and a lazy stream | custom types and closures |
| sieve | bit-packed sieve of Eratosthenes to 262,146 | `Array Int` updates, `Bitwise` |

## Where Firmiana is slower, or only a little faster

- **WebAssembly on a program that does almost nothing** (fibonacci: 23.8 ms against 19.3 ms, and 6 MB more memory).
  This is startup: loading a WebAssembly module costs Node more than loading a small script.
- **Firmiana JavaScript on sievepq** is about 5% slower than Elm's and uses 8% more memory. This is deliberate. In Elm,
  a function created inside a tail-recursive loop can see the values of a later iteration
  (elm/compiler issues 1813, 2017, 2221, 2268). Firmiana fixes this by giving each iteration of such a loop its own
  variables, which costs a function call per iteration. Loops that create no closures are compiled exactly as Elm
  compiles them. sievestream is the other program affected, and shows no measurable cost.
- **Allocation-heavy programs** give native code its smallest lead (bintree 2.6 times faster, sievestream 3.1 times).
  Firmiana uses reference counting, so each object is allocated and later freed individually. V8's generational garbage
  collector is very good at exactly this pattern: short-lived objects cost it little to discard. The trade shows in
  memory, where bintree needs 14 MB natively against 116 MB.
- **WebAssembly is 1.7 to 3.3 times slower than native** Firmiana on the compute programs. Its smallest leads over Elm
  are sievestream (0.88), spectral (0.79) and bintree (0.73). We have not yet profiled where spectral's time goes.

## Reading the numbers

- **These programs are the compiler's own acceptance tests.** Firmiana has been developed while measuring them, so they
  probably flatter it compared with code it has never seen.
- They are compute programs. Nothing here measures rendering or DOM updates in a web application.
- `--optimize` matters for the Elm baseline. Without it, wordfreq is 20 times slower (7.7 s against 0.40 s), because
  Elm's unoptimized build wraps every `Char` in a JavaScript object. That is why the ratios use the optimized build.
- Expect about 10% variation between runs. fannkuch on Node varies more: its time falls around either 3.3 s or 4.1 s,
  for identical JavaScript. This is also why its unoptimized column looks faster than its optimized one. Against the
  faster figure, native would be 0.23 rather than 0.19.
- This is one machine and one version of Node.

## Method

**Machine.** AMD Ryzen 7 7840HS (8 cores, 16 threads), 30 GB RAM, Fedora 45, Linux 7.3.8, `powersave` frequency
governor (the `amd-pstate-epp` default).

**Versions.** Elm 0.19.3. Firmiana at commit `47a468e6`. Node 21.5.0. GCC 16.2.1. wasi-sdk 34.0 (Clang 23.1.0).

**Builds.**

| column | how it was built and run |
|---|---|
| Elm JS, no --optimize | `elm make`, run with `node` |
| Elm JS | `elm make --optimize`, run with `node` |
| Firmiana JS | `fmn make --optimize`, run with `node` |
| Firmiana WASM | `fmn make --target=wasm` (Clang `-O2 -fno-jump-tables`), run with Node's built-in WASI |
| Firmiana native | `fmn make --rc` to C, then `gcc -std=c99 -O2 -ffp-contract=off` |

The programs print with `Debug.log`, which `--optimize` does not allow. For the optimized JavaScript builds, the script
makes a temporary copy that calls a local function instead, then edits that one function in the emitted JavaScript so
that it prints what `Debug.log` would. Elm and Firmiana are treated the same way.

**Timing.** Each measurement is a whole process, including runtime startup. Wall time and maximum resident set size
come from `wait4`. Processes run under `nice`, pinned to two physical cores (`taskset -c 2,3`). After one untimed
warm-up run, the builds of a program take turns for 7 timed rounds, and the table gives the median.

**Output check.** Every run, timed or not, must exit successfully and print exactly the expected output: for the 13
programs, the stored output of the Elm build; for the call benchmarks, what Elm prints.

**Load.** This was a desktop machine with other work on it at times. The script starts a program only when the
one-minute load average is below 2, and measures it again if the load went above 2.5 meanwhile (this happened four
times). All figures reported here were taken at a load of 2.33 or less, which includes the benchmark's own.

## Running it

```
python3 firmiana-tests/bench/ann.py --json results.json --md tables.md
```

It takes about 8 minutes on an idle machine, longer if it has to wait for the load to drop. It needs Node, GCC and wasi-sdk 34, and expects these beside the compiler
repository: `targets/` (the programs and their expected outputs), `bin/elm0193`, `bin/elmficHead` (or pass `--elm` and
`--firmiana`) and `elm-home-difftest/` (an Elm package cache). The call benchmarks are in `firmiana-tests/bench/curry/`.
