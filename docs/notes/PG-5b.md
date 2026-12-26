# PG-5b: the curated package set in the online playground (20 Dec 2026, feat/pg5b from feat/pg5 a07152a9)

**Bundle design.**
- `page/packages.json` (the picker's list; `pg_pkglist.py` makes it from PG-PACKAGES.md): 107 packages offered, 122 releases with their dependencies. Sources come from the workspace's offline homes; the 109 also in `~/.elm` are identical. Kernel JS ships unchanged.
- `pg_pkgs.py`: the WASM compiler, under node, builds every package's `artifacts-firmiana.dat`, so bundles must be rebuilt with every WASM. Four packages (html-parser, elm-ui, elm-css, elm-syntax) overflow the page's 4 MB stack, so the builder is the same C relinked with 64 MB (deepest use 14.7 MB).
- One `pkg/<author>/<name>-<version>.tgz` each (elm.json, LICENSE, src, artifacts), and `pkg/index.json` (version, dependencies, size, hash).
- The start project now uses the curated versions (json 1.1.4, html 1.0.1, virtual-dom 1.0.5); its 7 packages are in `home-prebuilt.tar`.

**Lazy loading** (`js/pkgstore.mjs`). Nothing else is fetched at start. Add fetches the missing closure before it changes elm.json; a failure is shown and the project is unchanged. Compile does the same (reload, share links, opened zips, hand edits). Bundles are kept with the Cache API under hashed URLs.

**Sizes** (bytes).

| | raw | gzip -9 | brotli 11 |
|---|---|---|---|
| all 122, as tar | 24,801,280 | 3,386,543 | 2,590,703 |
| start bundle (7 packages) | 1,126,400 | 235,339 | 169,395 |
| elm-geometry | 3,655,680 | 369,012 | 222,755 |
| elm-bootstrap | 1,576,960 | 181,899 | 125,741 |
| elm-visualization | 1,024,000 | 177,354 | 134,221 |
| elm-css | 1,607,680 | 172,544 | 128,789 |
| elm-syntax | 1,095,680 | 130,554 | 93,029 |

The 115 `.tgz` total 3,151,322. elm/browser is already in the start project; a first Add of elm/http downloads three bundles (37,076) and the index (20,111; 4,886 compressed).

**Step 0** (a07152a9): online picker 16/16 Chrome, 16/16 Firefox; `pg_client` 136/0 Haskell and self-hosted.

**Acceptance** (`firmiana-tests/pg/pkgs/run.py`; programs generated into `programs.json`). Same `main.js` from native Haskell, native self-hosted and WASM with bundles, 10 of 10: elm-geometry, elm/browser, elm/http, elm/core, elm-css, elm-ui, webgl, elm-visualization, elm-playground, elm-syntax.

**Browser** (`page/test/pg_pkgs_test.mjs`): 21/21 in Chrome 158 and Firefox 162. No bundle request at start; search; Add elm-geometry (index and 8 bundles, about 350 ms on localhost); compile and run; after a reload it compiles and Adds again with no request; a failed fetch leaves elm.json unchanged.
PG-5's online picker (updated) 16/16, local picker 35/35, store, theme and page tests: 0 failed.

**Failures for the packages planner:** none so far. The night job `pgpkgs` runs all 122 and writes `results/pg5b/pgpkgs.txt`.

**Build.** `build_wasm.sh` with STACK=4194304; again with LINK_ONLY=1 STACK=67108864 on a copy of its objects; `pg_pkgs.py --wasm DEEP`; `page/build.sh` with `BUNDLE` = its output. `wasm/pg_stubs.c` is integ/dec25's: this branch's WASM did not link without it.

**Limits.**
- **Chrome and Vector:** once the session's elm.json differs from the start project's (any Add, or a switch of project), the Vector overlay is type-checked again (2.1 MB of stack) and Chrome's Worker traps, until a reload with the start elm.json. Firefox is fine. The cause predates this slice (PG-2; PG-5's Add already changed elm.json). Fix: bound the type checker's recursion.
- elm.json naming another version (a project saved with elm/json 1.1.3) is refused with a message; there is no solver.
- Elm packages from the list only: no git or firmiana-lang packages.
- A static host must serve `.tgz` as is, or with Content-Encoding (both are read).
