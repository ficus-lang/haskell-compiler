# PG-3: `fmn playground`, saving to disk, `fmn help` (19 Dec 2026, feat/pg3 from feat/pg2b af7d036a + fix/lsp2b 8701ae6b)

**Shape** (as reactor's): `Playground.Rules` (translated) decides every answer; `Playground` (translated) does files, history and
compiles; `Playground.Host` is the server and system: Snap in Haskell, twin `kernel/Terminal/Playground/Host.fmn` over Kernel.Serve
and new `t5_playground.c`. `Playground.Assets`: the page (`firmiana-tools/pg/local`, 457 KB, from `page/build_local.sh`) by Template
Haskell; twin over `t5_asset` (assets.py). `t5_serve.c` takes POST only after `t5_serve_posts` (reactor: unchanged, 405).

**Server.** 127.0.0.1, a free port, the URL `http://127.0.0.1:PORT/TOKEN/` (128 random bits). Every request: Host must be
`127.0.0.1:PORT` or `localhost:PORT` (421), the path must begin with `/TOKEN/` (403). POST only to `/TOKEN/api/NAME`, with Origin
`http://127.0.0.1:PORT` or `http://localhost:PORT` and `Authorization: Bearer TOKEN` (403); body at most 8 MB (413). Answers carry
no-store, nosniff, no-referrer (the token is in the URL), DENY. One request at a time in both compilers.

**Compile.** The page's modules go to `DIR/.playground-build` (written only when changed, so elm-stuff stays warm), then a child:
`fmn __playground-compile MB make src/Main.elm --output=out.js --report=json`. The child limits itself (RLIMIT_DATA 4 GB; Windows a
job), the parent kills it at 60 s. Answer `{ok, ms, js, report, text}`, as PG-2's backend interface.

**Saving.** `DIR` (default `~/firmiana-playground`, made with elm.json and src/Main.elm when empty) is the project `disk:DIR`;
`js/disk.mjs` syncs every save (the page's 1 s autosave) with `api/save {path, source, base}`: the server writes (temp file, rename)
only when the file still holds `base`, else 409. Polling `api/list` every 2 s and on focus finds outside changes; the banner offers
Load from disk or Keep the page's; nothing is overwritten unasked. Writable: `src/**/*.elm|fmn` whose parts are module names, and
`elm.json`; no part may be a symbolic link. `.playground-history/MODULE/` keeps 20 snapshots (PG-2b's thinning, in integer
seconds). IndexedDB keeps saving as before.

**help.** `fmn help` = `--help`, `fmn help CMD` = `CMD --help` (Terminal.app; `help gui` goes to GuiCmd), unknown: Elm's hint,
exit 1. Both compilers.

**Tests.**
- `firmiana-tests/playground/pg_client.py --firmiana BIN`: 96 checks (token, Host, Origin, Authorization, methods, 18 path escapes,
  links, base and outside change, history, delete, compile ok, report, bad request, 413, port in use, time limit with the
  child gone, memory limit). `--quick --wine`: start, compile, save.
- `firmiana-tests/playground/help_check.py --firmiana BIN`: every listed command, 32 checks.
- `page/test/run_local.sh` (S=, FIRMIANA=): PG-2's page test `--local` (12 checks) and `pg_local_test.mjs` (14: save to disk ~1.0 s,
  add/delete module, banner, no overwrite, load, keep, reload), Chrome 158 and Firefox 162.

**Results** (0 failed everywhere): Haskell: pg_client 96, help_check 32, page 12+14 in both browsers. Self-hosted (e1, 19 Dec):
pg_client 96, help_check 28 (no lsp, publish), page 12+14 in both browsers; Windows fmn.exe under Wine: `--quick` 7.
`t5/serve.py` gained a `posts` part (lengths, 411, 413, chunked, NUL and bad UTF-8 bodies, slow and cut bodies, 408):
linux (ASan, UBSan) 210, wine 208.

**Proposed gate steps** (not added):

    step playground; TMPDIR=$S python3 $R/firmiana-tests/playground/pg_client.py --firmiana $B > $G/playground.txt 2>&1; grep -E "^(FAIL|playground:)" $G/playground.txt     # PG-3 (expected: >=96 checks, 0 failed)
    step help;       python3 $R/firmiana-tests/playground/help_check.py --firmiana $B > $G/help.txt 2>&1; grep -E "^(FAIL|help:)" $G/help.txt     # PG-3 (expected: 0 failed)

and in fixedpoint (e1smoke) the same two scripts on stage 1.

**Open.**
- One request at a time: a compile (up to 60 s) holds saves back.
- A draft that the page wrote at close (PG-2b) is dropped for the disk project; the last second of typing can be lost.
- The build folder copies elm.json one level down: `source-directories` other than `src` break.
- The token comparison is not constant-time (loopback only).

## PG-3b (19 Dec 2026, fix/pg3b from feat/pg3 22a8414b): the four open items

**Compiles beside other requests.** `Host.serve`'s handler answers `Now response` or `Child prepare finish`. At most one child:
a newer compile kills the running one (its request answers `{ok: false, cancelled: true}`) before `prepare` writes the build
folder. Haskell: requests stay under the lock, the child is waited for outside it. Self-hosted, no threads: one loop;
`t5_serve.c` gained `park`, `resume` and `next_within` (20 ms while a child runs, then `t5_pg_poll`; `t5_pg_start`,
`t5_pg_kill` replace `t5_pg_run`). The child ends with the server (Linux: PDEATHSIG; Haskell: watches getppid).

**Closing save.** `disk.closing` sends unsaved modules with `fetch(..., {keepalive: true})` (at most 60 KB) at pagehide and at
visibilitychange to hidden: headless Firefox, closing a tab over WebDriver BiDi, runs no pagehide listener of the page. A save
whose text is on disk already is 200 whatever its base, so the later sync does no harm.

**source-directories** (`Playground.Dirs`, translated). Directories inside DIR are listed (first one wins), written (new modules
to the first) and mirrored in the build folder; one outside DIR (absolute or with `..`) is only compiled (absolute in the
build's elm.json, rewritten by `Outline.encode` with its "firmiana" object). No directory inside DIR: no module writes (403).
Unreadable elm.json or a package: `src`.

**Token** and `Authorization` compared by `Rules.sameSecret` (every character, no early exit).

**Results** (0 failed): pg_client.py 136 checks on Haskell and on self-hosted (+40: concurrency, cancel, child gone at stop,
already-on-disk save, two directories, token edges); page tests 12 + 16 in Chrome 158 and Firefox 162, both compilers; t5serve linux 210;
self-hosted fmn.exe under Wine `--quick` 7.

**Decision for the user:** a source directory outside the folder is compiled but never listed or written, so the playground
still writes only below DIR.
