# WASM spike: the emitted C on wasm32-wasi (2026-11-29)

Question: does the C that Ficus emits run unchanged as WebAssembly, with Elm's output, and how fast?
Answer for sieve, nbody and bintree: yes, byte for byte, with no change to the compiler or the runtime;
wasmtime runs at 2.2 to 3 times native C, and node's WASM at 2 to 8 times native.
Claims marked *(not measured)* are judgement, not results of this spike.

## Toolchain

| part | version / place |
|---|---|
| C generator | `bin/elmficJD3` (feat/js-d2 ccdcaa19, merged into ficus as f8666566), `make --rc` |
| compiler, linker | clang 17.0.0 + wasm-ld from the swiftly Swift 6.1.2 toolchain (`~/.local/share/swiftly/bin`) |
| WASI sysroot | wasi-libc `wasi-sdk-25-18-g4720b34` (2025-06-02), a local build at `~/Documents/CWork/PrimeBench/wasi-libc/sysroot`, target `wasm32-wasi` (preview1); nothing downloaded |
| runners | wasmtime 29.0.1; node v21.5.0 `node:wasi` (preview1, experimental) via `ficus-tools/wasm/run_wasi.mjs` (11 lines) |
| optional | binaryen `wasm-opt` version 123, already installed in emsdk (`~/emsdk-main/upstream/bin`) |
| native reference | gcc 16.2.1 |

## Flags

`clang --target=wasm32-wasi --sysroot=$SR -std=c99 -O2 -ffp-contract=off -DFIC_NO_BIG_STACK -nodefaultlibs -Wl,--stack-first -Wl,-z,stack-size=67108864 prog.c -o prog.wasm -lc -lm`

- `-DFIC_NO_BIG_STACK`: WASI preview1 has no threads, so `main` runs the program itself (the runtime already guards `<pthread.h>` with it). The stack size is set at link time instead.
- `-nodefaultlibs ... -lc -lm`: clang's wasm32-wasi driver always links `libclang_rt.builtins.a`, which this toolchain lacks. A bare `wasm-ld` link of the three programs showed no undefined symbol, so they need no builtin. Code that uses `long double` (128-bit on wasm32) or `__int128` would need them *(not measured)*.
- `-Wl,--stack-first`: clang 17 does not pass it. Without it the stack grows down into static data, so an overflow corrupts memory silently; with it an overflow traps.
- Stack size: with `--stack-first`, all three pass at 2 KB and trap at 1 KB, so the programs need under 2 KB (they loop and do not recurse deeply). The 64 MB from the brief costs only address space inside the 4 GB linear memory.

Scripts: `ficus-tools/wasm/build.sh [WORKDIR]` (generates C and JS, builds, runs, diffs; `WASM_OPT=...` adds the wasm-opt builds) and `ficus-tools/wasm/bench.py WORKDIR [--opt]` (best of 5, whole-process wall time). Run both under `ficus-tools/safe`.

## Correctness

Output is compared with `targets/golden` after removing Debug.log's `: ()`, as `run_all.py` does. Exit status 0 also means no object is still live at exit.

| program (golden) | native | wasmtime | node WASI | JS backend | wasm-opt -O3 (wasmtime, node) |
|---|---|---|---|---|---|
| sieve (`sieve_plain.txt`) | same, 0 | same, 0 | same, 0 | same, 0 | same, same |
| nbody (`nbody.txt`) | same, 0 | same, 0 | same, 0 | same, 0 | same, same |
| bintree (`bintree.txt`) | same, 0 | same, 0 | same, 0 | same, 0 | same, same |

No differences. nbody's Float printing (`fic_fmt_float` on wasi-libc's `snprintf`) prints the same digits as JavaScript.

## Timing (ms, best of 5, whole process, inputs as in the Elm sources)

| program | native gcc -O2 | wasmtime | node WASM | JS backend (node) | wasmtime, wasm-opt | node, wasm-opt |
|---|---|---|---|---|---|---|
| sieve | 4 | 13 | 33 | 64 | 16 | 34 |
| nbody | 281 | 620 | 851 | 3851 | 613 | 812 |
| bintree | 188 | 463 | 364 | 435 | 449 | 373 |

Process startup alone: `node -e 0` 14 ms. A second run without wasm-opt agreed within about 10%. The machine had a load average of 2 to 5 from other work, so these are rough numbers. sieve is one pass of the 16 KB sieve, so its times are mostly startup and module compilation.
- nbody (Float arithmetic): WASM is 4.5 to 6 times faster than the JS backend. Native is 2.2 times faster than wasmtime.
- bintree (allocation): node WASM beats wasmtime, and the JS backend is close to both. The likely cause is the allocator path (the runtime's slabs on wasi-libc's dlmalloc and `memory.grow`) *(not measured)*.
- wasm-opt -O3: no speed change beyond noise; it makes the files about 13% smaller.

## Sizes (bytes)

| program | .wasm | stripped | stripped, gzip -9 | wasm-opt -O3 | wasm-opt, gzip | JS backend | JS, gzip | native |
|---|---|---|---|---|---|---|---|---|
| sieve | 53826 | 52089 | 17699 | 46294 | 16628 | 67622 | 16097 | 32928 |
| nbody | 89140 | 87105 | 27362 | 77313 | 25816 | 75709 | 17979 | 55592 |
| bintree | 37936 | 36661 | 14308 | 32657 | 13359 | 66756 | 15831 | 23552 |

## Problems met

1. There is no compiler-rt for wasm32 in the clang 17 toolchain, worked around with `-nodefaultlibs`. A real backend should pin one wasi-sdk release, which brings clang, the sysroot and the builtins together, instead of these local pieces.
2. The stack layout default is unsafe (see `--stack-first`).
3. node 21's WASI is experimental; `--no-warnings` hides the warning.

## What a WASM backend would still need *(not measured; design notes)*

- **Build**: a `--target=wasm` path in `ficus make` (like DX0's native path) with the flags above and a pinned wasi-sdk; `FIC_NO_BIG_STACK` is implied. Deep non-tail recursion is limited by the linked stack size, so set a generous default (64 MB) and report overflow traps clearly.
- **Runtime**: wasm32 has 32-bit pointers; the object header and value structs compiled unchanged here, but every size assumption in `ficrt` and the code generator needs a check (for example 8-byte slots for Word8 until G30). Look at the allocator speed on wasm (bintree).
- **Stdout and exit**: WASI fd_write and proc_exit are enough for workers and Debug.log. In a browser this needs a WASI shim or our own imports.
- **Effects and ports**: WASM cannot block, so the scheduler (`fic_conc.h`, T1) must return to the JS event loop: timers, Http and ports become imported JS functions plus exported callbacks, with values marshalled through linear memory (UTF-8 strings, JSON for ports, as the E3 port value API does). Other options are Asyncify or JSPI.
- **Threads**: T1 concurrency on wasm needs wasm32-wasip1-threads and SharedArrayBuffer, or stays single threaded.
- **DOM**: a JS patch shim. The WASM side runs view and diff and writes a patch list into linear memory, and JS applies it to the DOM and sends events back as exported calls. Elm's virtual-dom semantics must hold byte for byte in the produced HTML.
- **Size**: gzip sizes are already close to the JS backend's (13 to 27 KB against 16 to 18 KB). Most of it is the runtime, so dead-code elimination in the runtime matters more than wasm-opt.
