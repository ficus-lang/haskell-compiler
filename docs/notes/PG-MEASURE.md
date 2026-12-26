# PG-MEASURE: the self-hosted compiler as WASM (18 Dec 2026, ficus 6d123fc9, branch measure/pg)

**Route.** Stage 1's C, built with the flags of the Firmiana WASM target (`Wasm.hs`), runs as a WASI command. In the browser it runs on `pg_wasi.mjs`, a WASI host with an in-memory file system. The Firmiana JS shim implements only `fd_write`, and `make --target=wasm` cannot link the t5 kernels. `t5_io.c`, `t5_text.c` and `t5_repl.c` are compiled unchanged, with stand-in headers (`firmiana-tools/pg/wasm`). Processes, and so git, fail with ENOSYS. Signals and `flock` do nothing. HTTP fetch answers "no connection", so the builder works offline. Sockets (reactor), zlib, zip and reactor's assets stop the program. No threads are needed.

**Blockers**
1. Kernel.Builder's `write`/`writeLater` are mutual tail calls; wasm32 nests them, which needs more than 16 MB of stack (Chrome and Firefox both fail). Fix: one self tail recursive `write` (`builder_loop.py`, proposed for `t5/kernel/Kernel/Builder.fmn`). Every number below has it.
2. A `-mtail-call` build traps (out of bounds) in V8 and in wasmtime. The cause is unknown.
3. `Type.Store.Persistent.chain` nests: building the packages needs 1 to 2 MB of stack (enough in both browsers, not in wasmtime's default). With prebuilt artifacts 256 KB is enough.

**Sizes** (bytes)

| | raw | gzip -9 | brotli 11 |
|---|---|---|---|
| fmn.wasm (clang -O2) | 38.1 M | 5.83 M | 2.98 M |
| stripped | 37.6 M | 5.64 M | 2.83 M |
| wasm-opt -Oz | 28.3 M | 4.79 M | 2.71 M |
| pg_wasi.mjs | 14.8 K | 4.6 K | 4.1 K |
| home, sources | 614 K | 152 K | 119 K |
| home with artifacts | 1.40 M | 302 K | 191 K |
| project with elm-stuff | 696 K | 124 K | 94 K |

**Package cache.** The compiler reads registry.dat, plus elm.json and 60 `.elm` files of seven packages: browser, core, html, json, time, url and virtual-dom. It writes artifacts-firmiana.dat (530 K) and docs.json. Firmiana additions are embedded: they are written to `elm-stuff/firmiana-overlay-js` (204 K) and built per project. The browser fetches one tar and unpacks it in memory. Prebuilt artifacts and elm-stuff (made by the WASM compiler) work.

**Times** (ms, median of 3, offline)

| | start | cold | cold, prebuilt | edit | error cold/edit | memory |
|---|---|---|---|---|---|---|
| Chrome 158 | 66 (Oz 50) | 378 | 58 | 40 | 321/21 | 24 MB linear, 25 MB heap |
| Firefox 162 | 324 (Oz 290) | 358 | 60 | 41 | 340/19 | 24 MB linear |
| node 21 | 58 | 375 | 54 | 37 | 324/19 | RSS 340 MB |
| wasmtime | 2800 | 630 | | 280 | 620/260 | RSS 268 MB |
| native self-hosted | | 260 | | 30 | 260/20 | 47 MB |
| elmficHead | | 140 | | 60 | 150/40 | 196 MB |

"start" is fetch plus compileStreaming (for wasmtime, `wasmtime compile`). wasmtime runs one process per compile. -Oz is as fast as -O2. Online, the native compilers spend 0.7 s fetching registry news.

**Equality.** main.js (111,514 bytes) is identical everywhere, and so is the type error. Both compilers refuse `"elm-version": "0.19.1"`.

**Build cost.** stage 1: 6.5 minutes, 6.9 GB; clang: 6 to 8 minutes, 7.5 GB; wasm-opt: 34 s.

**Commands** (S = scratch, P = firmiana-tools/pg)

```
S=$S FIRMIANA=bin/elmficH6d123fc9 sh $P/stage1.sh
python3 $P/builder_loop.py $S/stage1b/project   # copy of stage1/project, then e1build's c step
STAGE1=$S/stage1b OUT=$S/wasm-b sh $P/build_wasm.sh
python3 $P/pg_bundle.py $S/bundle [--from-home DIR home-wasm]
python3 $P/pg_native.py $S/n e1=EXE elmficHead=BIN --wasmtime WASM --offline
node $P/web/run_node.mjs --wasm WASM --bundle $S/bundle --home home-src.tar
python3 $P/web/bench.py SITE OUT chrome "home=home-wasm.tar&runs=3"
```
