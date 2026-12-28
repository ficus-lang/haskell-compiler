# TOOL-POSTRENAME: lsp and playgrounds after the rename (27 Dec 2026)

Branch `fix/tooling-rename` from ec17857d4. Binaries: `bin/elmficHead` (ec17857d4), `bin/fmnE1ec17857d` (its
self-hosted twin, from job post55fix), `bin/elmficPOSTRENAME` (d41fb6856), `bin/elmficPOSTRENAME2` (83f1ff81f).

## Found and fixed

- **The local playground refused `.fmn` modules** (save, list, compile: 400) and took `.fic`. `Rules.isModulePath`
  spells the extension backwards, a character at a time, so the rename script missed it. No other reversed or per-byte
  spelling is in the tree. `pg_client.py` has six new checks; it passed 138/0 with the bug.
- Bulb test: the extension is `EXTENSION`, default `vscode-firmiana`; the project is `PROJECTS`, default
  `firmiana-tests/lsp/projects` (`tooling/elmext/B` still has `Shapes.fic`).

## Tests

| Suite | Haskell | self-hosted (ec17857d4) |
| --- | --- | --- |
| lsp_client (answers of the two equal, 344) | 216/0 | 216/0 |
| pg_client | 138/0, fixed 144/0 | 138/0 |
| pkg_client | 72/0 | 72/0 |
| gitpkgcmds | 53/0 | 53/0 |
| help_check | 33/0 | 31/0 |
| run_local, Chrome + Firefox | 4 fails of 107, fixed 0 | 5 fails of 107 |
| picker, local | 70/0 | 70/0 |

Run_local's fails: `example-vector` and `share-round-trip` (the bug), and once `light-after-reload-under-dark`
(Firefox, self-hosted; PG-7b saw it too). Bulb, with a built copy of vscode-firmiana f57611f: 30/0.

## Icons

The playground favicons were a fig (*Ficus*) tree. Both pages now carry `website/assets/logo` icon-32 and icon-180
(website 9fd723c). With elmficPOSTRENAME2: pg_client 144/0, run_local 107/0, picker 70/0.

## Kept

`Ficcus` in source comments, including the module doc comments of `Iter`, `LList` and `Step` (hover shows only a
definition's comment).

## Left to job toolrename-dist

`firmiana-tests/pg/postrename_dist.sh` (job toolrename-dist) builds the compiler (`bin/elmficPOSTDIST`) and the trial
dist, runs the online suites in Chrome, Firefox and WebKit, 10 packages, copies the dist into `results/saf2` and runs
the kit's steps in WebKit (`saf_serve_test.mjs`; 20/0 here on PG-7b's dist). Counts and sizes:
`results/postrename/summary.txt`. The fixed self-hosted compiler is that build's stage 1.

First run (f4ef766e1): 7 of 504 checks failed, all old names in tests (`/firmiana-*.wasm.br`, `fic-editor`); the
redeploy test's compiler filter had the old name too and checked nothing. Repaired; against that run's dist: release
60/0 both ways, redeploy 108/0, kit 20/0.
