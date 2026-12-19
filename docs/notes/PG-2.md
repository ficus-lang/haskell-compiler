# PG-2: the playground page (18 Dec 2026, feat/pg2 from feat/pg1 5c7a98aa)

**Page** (`ficus-tools/pg/page/`). Elm (`src/Main.elm`, `src/Report.elm`), compiled by `bin/elmficHead --optimize`, then
minified. JS glue in `js/`: `glue.mjs` (ports), `backend.mjs` (one interface, `compile({main, files}) -> {ok, ms, js, report,
text}`, with two backends: `worker` and `local`, a stub: POST `URL/compile` with `Authorization: Bearer TOKEN`, for PG-3),
`compile_worker.mjs`, `run.mjs` (iframe `sandbox="allow-scripts"`, srcdoc, harness posts text, errors and console lines),
`share.mjs` (`#elm=` / `#fic=` + base64url of deflate-raw: 834 characters for the vector example).
Editor: CodeMirror 6 as `<fic-editor>`, Elm legacy mode, Ctrl+Enter. `editor/build_editor.sh` bundles the pinned packages
(`package-lock.json`) once into the committed `vendor/codemirror.js`, with `VERSIONS.txt` and the MIT licence.
Examples: counter (Elm), `vector.fic` (Vector Word8, Int8 wrapping), a type error.

**Worker.** Streams and compiles the wasm with progress, untars the home and the project once, and keeps the file system:
elm-stuff persists, so compiles after the first are warm. Each compile is a new instance of the compiled module.

**Two finds.**
1. Any program that imports Vector type-checks the Vector overlay first: about 8,000 wasm frames, 2,147,576 bytes of wasm
   stack. PG-1's 2 MB stack traps (out of bounds). `build.sh` now uses `STACK` 4 MB, relinked from PG-1's objects (link only,
   then wasm-opt). `pg_check`: 16 cases, 16 the same.
2. Chrome's Worker then fails anyway, with "Maximum call stack size exceeded" (V8's native stack). Firefox and node pass.
   The fix stays in tooling: `prebuild_project.mjs` compiles every overlay that the JS target can use (all but FileSystem,
   which needs elm/bytes) into the project's elm-stuff, and writes `bundle/project.tar`. Its tar keeps each file's exact
   mtime in pax records, and `MemFS.untar` (`web/pg_wasi.mjs`) restores them. elm-stuff compares source times, so without
   them every overlay was compiled again. The Vector example then needs 272 KB of stack.

**Build and test.**
`WASM=$S/pg/ficus.Oz.wasm BUNDLE=$S/pg/bundle sh ficus-tools/pg/page/build.sh` writes `page/dist/` (git ignores it).
`S=DIR sh ficus-tools/pg/page/test/run.sh` serves dist with `web/pg_serve.py` and drives the system Chrome 158 and
Firefox 162 headless with puppeteer-core 26.3.0 (CDP; WebDriver BiDi). 13 checks per browser, all pass: load, first compile,
each example (text in the frame, the error report), the error click selects `model` on line 22, an edit and Ctrl+Enter, a
click inside the frame, a share link in a new tab (same source, `.fic`, same output), the local stub says there is no server,
and back to the worker.

| localhost, headless | Chrome | Firefox |
|---|---|---|
| first load (navigation to ready) | 184 ms | 387 ms |
| wasm fetch + streaming compile | 90 ms | 206 ms |
| first compile (counter) | 143 ms | 61 ms |
| vector.fic | 74 ms | 75 ms |
| warm compile, median of 5 | 45 ms | 46 ms |

The wasm streaming compile is lazy (tier-up), and localhost has no transfer time.

| dist | raw | gzip -9 | brotli 11 |
|---|---|---|---|
| ficus.wasm (-Oz, 4 MB stack) | 28,275,955 | 4,791,249 | 2,708,706 |
| bundle/home-prebuilt.tar | 1,402,880 | 301,493 | 191,447 |
| bundle/project.tar | 959,488 | 145,093 | 109,718 |
| vendor/codemirror.js | 334,821 | 108,379 | 93,875 |
| page.js | 49,295 | 17,202 | 15,313 |
| total (23 files) | 31,061,621 | 5,379,415 | 3,132,716 |

GitHub Pages serves gzip only: 5.38 MB to download, against 3.13 MB with brotli (1.7 times as much).

**Open.**
- The Chrome Worker's stack limit lies somewhere between 272 KB and 2.05 MB of wasm stack. A large user program could hit it.
  The proper fix is in the compiler: bound the type checker's recursion (as T5-SO's Type.Slice does for unify).
- Browser.application in the frame sees `about:srcdoc` as its URL.
- `FileSystem` and packages outside the bundle cannot be imported.
- There is no gate step yet. The test needs npm and the two browsers.
