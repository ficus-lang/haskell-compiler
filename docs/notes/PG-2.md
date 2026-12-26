# PG-2: the playground page (18 Dec 2026, feat/pg2 from feat/pg1 5c7a98aa)

**Page** (`firmiana-tools/pg/page/`): Elm (`src/`, compiled by `bin/elmficHead --optimize`) plus `js/`: `backend.mjs` (one
interface, `compile({main, files}) -> {ok, ms, js, report, text}`; backends `worker` and `local`, a stub that POSTs to
`URL/compile` with a Bearer token, for PG-3), `compile_worker.mjs`, `run.mjs` (iframe `sandbox="allow-scripts"`, srcdoc),
`share.mjs` (`#elm=`/`#fmn=` + base64url deflate-raw; 834 characters for the vector example). Editor: CodeMirror 6 as
`<fmn-editor>`; `editor/build_editor.sh` bundles the pinned packages into the committed `vendor/codemirror.js` (+ versions,
MIT licence). Examples: counter, `vector.fmn` (Vector Word8, Int8), a type error.

**Worker.** Streaming compile with progress; the file system (and elm-stuff) lives between compiles; one instance a compile.

**Two finds.**
1. Importing Vector type-checks its overlay: about 8,000 wasm frames, 2,147,576 bytes of stack; PG-1's 2 MB traps.
   `build.sh` now uses 4 MB (relinked from PG-1's objects, then wasm-opt). `pg_check`: 16 cases, 16 the same.
2. Chrome's Worker still fails ("Maximum call stack size exceeded", V8's stack). `prebuild_project.mjs` compiles every
   JS overlay (not FileSystem: elm/bytes) into the project's elm-stuff (`bundle/project.tar`). elm-stuff compares source
   times, so the tar keeps exact mtimes in pax records and `MemFS.untar` restores them. Vector then needs 272 KB.

**Build and test.**
`WASM=… BUNDLE=… sh page/build.sh` writes `page/dist/` (ignored). `S=DIR sh page/test/run.sh` serves it with
`web/pg_serve.py` and drives headless Chrome 158 and Firefox 162 (puppeteer-core 26.3.0). 13 of 13 checks pass in each:
load, each example (frame text, error report), error click selects line 22, edit + Ctrl+Enter, a click in the frame, share
link in a new tab, the local stub, back to the worker.

| localhost, headless | Chrome | Firefox |
|---|---|---|
| first load (navigation to ready) | 184 ms | 387 ms |
| wasm fetch + streaming compile | 90 ms | 206 ms |
| first compile (counter) | 143 ms | 61 ms |
| vector.fmn | 74 ms | 75 ms |
| warm compile, median of 5 | 45 ms | 46 ms |

| dist | raw | gzip -9 | brotli 11 |
|---|---|---|---|
| fmn.wasm (-Oz, 4 MB stack) | 28,275,955 | 4,791,249 | 2,708,706 |
| bundle/home-prebuilt.tar | 1,402,880 | 301,493 | 191,447 |
| bundle/project.tar | 959,488 | 145,093 | 109,718 |
| codemirror.js, page.js | 384,116 | 125,581 | 109,188 |
| total (23 files) | 31,061,621 | 5,379,415 | 3,132,716 |

GitHub Pages serves gzip only: 5.38 MB against 3.13 MB with brotli.

**Open.**
- Chrome's Worker limit lies between 272 KB and 2.05 MB of wasm stack; a large program can hit it. Proper fix: bound the
  type checker's recursion in the compiler (as T5-SO's Type.Slice does for unify).
- Browser.application sees `about:srcdoc`; FileSystem and packages outside the bundle cannot be imported; no gate step.
