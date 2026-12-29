# PG-SMALL: the playground's compiler without the C output

28 Dec 2026, `feat/pg-small` from integ/dec39 38275bcb6. **Figures and acceptance are not measured yet**: the gate lock was held, so queued job `pgsmall` does them (`results/pgsmall/summary.txt`, logs beside it).

## Change

- `terminal/src/PageMain.hs`, the page module's `main` instead of `SelfMain`'s: one command, `make FILE... --output=NAME.js [--report=json] [--debug] [--optimize] [--dom-recover=]`, which follows `Make.run`'s JavaScript path. It never mentions `Make.run`, so the specializer, its passes, CGen, native and WASM builds and the other commands (`lsp`, `playground`, `repl`, `install`, ...) are not reachable.
- `Make.hs`: ten more names exported; nothing else.
- t5: `PageMain.main` is a program, as `SelfMain.main` is.
- `build_wasm.sh`: makes `firmiana-page.c` from stage 1's translated sources, in a fresh copy, with stage 1's `firmiana-e1`. So `build.sh`, `pg_dist.sh`, `pgwasm` and `pgpkgs` build the page module. `FULL=1` builds the old, whole compiler. `FIRMIANA_NO_KNOWN=1` reaches only this C step. Known stays on.
- Unused code is dropped at the source level (only what `main` reaches goes into the C); wasm-ld's `--gc-sections`, its default, drops unused kernel functions.

## Checked so far

`Make` and `PageMain` type-check with `-Wall -Werror`. `pgsmall_count.py` runs on an older module. Nothing is built: t5's translation of `PageMain` and the page's link are untried.

## The job (`firmiana-tests/pg/pgsmall_measure.sh`)

C of `SelfMain` compared byte for byte with integ/dec39's (native and normal WASM `fmn`); the page module before, after and after without Known (sizes, instructions for the starter and elm-geometry's program); with "after": dist, pgpkgs (122, three-way), `pg_check.py`, the online suites in Chrome, Firefox and WebKit.

## To keep in mind

A change to the JavaScript path of `Make.runFor`, `runHelp` or `runLocked` must also go into `PageMain`.
