# PG-1: the self-hosted compiler as a reproducible WASM build (18 Dec 2026, feat/pg1 from ficus 6d123fc9 + measure/pg)

**1. Builder.** `firmiana-tools/t5/kernel/Kernel/Builder.fmn`: `write` calls only itself in tail position (a loop); the pieces go
through `writePiece`, which does not recurse. t5: all equal (kernels 0 differing). Fixed point and smoke test hold (C1 = C2 = C3).

**2. Build.** `S=DIR FIRMIANA=COMPILER sh firmiana-tools/pg/build.sh` from a clean worktree (or `STAGE1=DIR` to reuse a stage 1) takes
963 s: stage 1 about 7 min, clang 329 s (7.5 GB), wasm-opt 33 s. wasm-opt: binaryen version_123 of `~/emsdk-main` (or `WASM_OPT=`;
none: no `.Oz.wasm`). A `+dirty` stage 1 is refused: its cache stamps need the executable's path, which WASI lacks. The prebuilt
home is what the WASM compiler leaves after the counter: core, json, browser, html, virtual-dom, plus time and url (elm/browser's).

| OUT = `$S/pg/` | raw | gzip -9 | brotli 11 |
|---|---|---|---|
| fmn.wasm | 38,105,391 | 5,828,290 | 2,978,057 |
| fmn.Oz.wasm (served) | 28,275,955 | 4,791,315 | 2,710,097 |
| pg_wasi.mjs | 14,836 | 4,624 | 4,107 |
| bundle/home-src.tar | 614,400 | 151,197 | 119,267 |
| bundle/home-prebuilt.tar | 1,402,880 | 301,493 | 191,447 |
| bundle/app.tar, apperr.tar | 10,240 each | 600, 609 | 502, 505 |

Also `SHA256SUMS`, `sizes.txt`. Two builds gave identical tars.

**3. Stack.** Linker stack (`--stack-first`) now 2 MB (was 8). Smallest passing, 64 KB steps: 1,920 KB; 1,856 KB traps in the cold
Browser package build. Most used: 1,881 KB (that build); spa 1,295 KB cold, 859 KB prebuilt; others at most 507 KB. Peak: linear
23.4 MB, node RSS 191 MB (spa); native self-hosted 45 MB, elmficHead 256 MB.
corpus/apps has one Browser program of 2,000+ lines, elm-spa-example (5,894). elm-compiler-in-elm (Platform.worker, 48,249 lines)
matches elmficHead only with a 64 MB linker stack (56 MB used) and node `--stack-size=60000`: no browser can (`pg_check.py --elmc`).

**4. Check.** `pg_check.py`: counter, the 13 Elm programs of the 16 runall tests, spa, a type error (report from its first `--`
header); cold and prebuilt; WASM (node) = native firmiana-e1 = BIN, offline: 16 of 16 same. Proposed step (heavy, after fixedpoint,
reuses its stage 1; about 7 minutes, 7.5 GB):

```
step pgwasm; if [ -z "$WASI_SDK_PATH" ]; then echo "pgwasm: SKIP (WASI_SDK_PATH is not set)"; else { env S=$S/pgwasm STAGE1=$S/fixedpoint/fp/stage1 OUT=$S/pgwasm/pg sh $R/firmiana-tools/pg/build.sh && PW=$S/pgwasm/pg/fmn.Oz.wasm && { [ -f $PW ] || PW=$S/pgwasm/pg/fmn.wasm; } && TMPDIR=$S python3 $R/firmiana-tools/pg/pg_check.py --wasm $PW --e1 $S/fixedpoint/fp/stage1/project/firmiana-e1 --elm $B --work $S/pgwasm/check; } > $G/pgwasm.txt 2>&1; grep -E "^(FAIL|pgwasm:|build.sh:|Traceback)" $G/pgwasm.txt; fi     # PG-1 (docs/notes/PG-1.md) (expected: pgwasm: 16 cases, 16 same, 0 failed)
```

**Open.** elm-compiler-in-elm's stack depth (maybe T5-SO's monad chains); the `-mtail-call` trap (cause not seen); a second large
Browser program.
