# PG-6: the online playground release build (20 Dec 2026, feat/pg6 from feat/pg5b 5bb30ddb)

Merged integ/dec25 94d5b359. The result did not build (GitCommands called `Install.attemptChanges` without PG-5's question
argument), so INTEG-26's fix 02a7b3c4 is cherry-picked.

**Stack (with STACK-1).**
- All 122 bundles build with the page's own WASM: 4 MB stack, node's default engine stack. The 64 MB builder is gone.
  Deepest 1,164,480 bytes (hecrj/html-parser); elm-ui 118,064, elm-css 358,455, elm-syntax 148,584.
- This needs `--small`. With the default page flags rtfeldman/elm-css overflows the engine's stack ("Maximum call stack size
  exceeded").
- Chrome 158 and Firefox 162: a Vector program compiles and runs in a fresh page, after an Add and after project switches.
- PG-2's prebuilt project.tar and prebuild_project.mjs are removed.

**Compiler size** (bytes). PG-5b shipped 28,794,136 uncompressed (brotli 2,737,559).

| page flags (WASM-SIZE-1) | raw | gzip -9 | brotli 11 |
|---|---|---|---|
| default | 32,179,534 | 5,372,743 | 2,784,432 |
| default, wasm-opt | 24,897,657 | 4,648,998 | 2,666,578 |
| `--small` | 19,243,431 | 3,809,218 | 2,245,984 |
| `--small`, wasm-opt (shipped) | 15,137,303 | 3,438,262 | 2,200,000 |

`--small` against default, both with wasm-opt: the 122 bundles 15.5 s against 12.4 s; small programs compile alike (counter
105 to 122 ms in Chrome); ready in 162 ms against 234 ms (localhost). `SMALL=0` gives the default flags.

**Decoder.** The page serves `fmn.wasm.br`. Where `DecompressionStream("brotli")` is missing, the Worker loads Google's
decode.min.js (brotli v1.2.0, MIT): 151,077 bytes, gzip 66,859, brotli 60,914. By MDN's compatibility data: Chrome and Edge
have no version with it (crbug 463397980), so they need the decoder, as do Firefox before 147 and Safari before 18.4.
Tested: Chrome 158 (decoder), Firefox 162 (native), and a server sending `Content-Encoding: br`. Safari is not tested.

**Versions.** When every differing package is curated and has the same major version, the refusal comes with "Switch to the
curated versions": it rewrites elm.json, adds missing dependencies, fetches bundles and compiles. Any other difference keeps
the plain refusal. Both are browser-tested.

**dist/.** `S=DIR FIRMIANA=BIN sh firmiana-tools/pg/pg_dist.sh`, from a clean worktree. Written to the workspace's
`results/pg6/dist` (not committed), from commit 0e261f1e:

    index.html page.js style.css packages.json manifest.json dist-manifest.json
    fmn.wasm.br   js/   vendor/ (editor, decoder)   examples/
    bundle/ home-prebuilt.tar app.tar elm.json  pkg/index.json  pkg/<author>/<name>-<version>.tgz

149 files, 7,217,093 bytes, plus dist-manifest.json (hashes, commit, tools, command). The 115 `.tgz` are 3,151,272 of it.
A first visit, decoder included, is about 2.7 MB if the host gzips text files.

**Gate.** Step `pgpkgs` (in nq/post-steps.txt; affected.map: `firmiana-tools/pg/**`, `firmiana-tests/pg/**`) reuses the stage 1 and WASM that `pgwasm` or
`fixedpoint` left: 59 s then, about 13 minutes from nothing (estimate from the parts). PG-5b's job `pgpkgs`: 517 s with its
lock wait. `pgwasm` now builds its own stage 1 when `fixedpoint` did not run. Both are heavy steps.

**Limits.**
- The offer comes with a compile, not with a failed Add. There is no solver: unneeded indirect dependencies stay.
- `fmn.wasm.br` and `home-prebuilt.tar` have no hash in their URLs: a host that caches long could mix an old compiler with
  new bundles after a redeploy.
- The dist is not byte for byte reproducible (build time in manifest.json) and takes `bin/elmficHead` and esbuild from the
  workspace.
- A much deeper program than those tested can still overflow a browser's engine stack.
