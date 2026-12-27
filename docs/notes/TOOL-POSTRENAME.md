# TOOL-POSTRENAME: lsp and playgrounds after the rename (27 Dec 2026)

Branch `fix/tooling-rename` from ec17857d4. Binaries: `bin/elmficHead` (ec17857d4), `bin/fmnE1ec17857d` (its
self-hosted twin, from job post55fix), `bin/elmficPOSTRENAME` (d41fb6856).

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

## Kept

`Ficcus` in source comments, including the module doc comments of `Iter`, `LList` and `Step` (hover shows only a
definition's comment). The favicon is a fig tree (Ficus): artwork, not changed.

## Not done (the gate lock was held)

The trial dist, the online suites, the 122 bundles, the ten packages, the sizes, and the fixed self-hosted compiler's
tests (the dist's stage 1 is that compiler). From this worktree:

    bash firmiana-tests/gatelock.sh run -x pgdist env S=/home/gordon/claude-tmp/postrename/dist-build \
      FIRMIANA=$PWD/../bin/elmficPOSTRENAME ELMFIC=$PWD/../bin/elmficPOSTRENAME OUT=$PWD/../results/postrename/dist \
      sh firmiana-tools/pg/pg_dist.sh

`results/saf2` has the serve scripts, checklist and programs; it needs that `dist/` copied in and the serve step tried
in WebKit.
