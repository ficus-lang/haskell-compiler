# L2b: `fmn lsp` after the review, and what the extension asked (19 Dec 2026, branch `fix/lsp2b`)

From `feat/lsp2` plus `review/lsp2`. Binary `bin/elmficLSP2B`; extension `vscode-ficus` branch `feat/lsp2b` (0.2.0).

## Review findings (all fixed), where the fix differs from `L2-REVIEW.md`

- W1, W3, M1, M2: as written. A module whose last check gave no index says "did not pass the last check".
- W2: full sync; stale when buffer or file differs from the indexed text. Lines above and below an edit are also mapped
  between buffer and index; an edited line keeps its number.
- W4: the pattern region is tokenized (comments, literals skipped, Unicode words). A record pattern holds nothing else,
  so no walk of the source AST is needed.
- W5: constructors come first in the definition list; the index never targets a type.
- C1: a local shows the instance only; a global or constructor shows the instance, then the scheme if different.
- C2: references only.

## Extension requests

- Checks run on threads (`Lsp.Checks`). A new check of a project cancels the running one; `checkTimeout` (30 s) ends a hung one.
- `window/logMessage`: start, cancel, child failure, each check with files and time.
- Closed files with errors are added to the next check, so errors stay until fixed. A deleted file is cleared
  (`didChangeWatchedFiles`, or on close).
- Symbols: parsed from the open buffer on request; if it does not parse, the last good ones.
- Hints (`Lsp.Hints`, severity 3) on open files; code action "Add type annotation". No action when the type names a module
  that is not imported, or when the buffer differs from the index.
- Options arrive in `initializationOptions` (`missingAnnotation`, `checkTimeout`); the extension restarts the server on change.
- Test-only request `firmiana/sync`: answered when no check runs.

## Tests

`lsp_client.py` (now with the `--l2r` cases): 171 checks, 0 failed. `t5 check.py --all`: 0 failed; `Lsp.Index`, `Query`,
`Rules`, `Walk`, `Hints` have 0 UNMAPPED. Extension: `npm run check`, `test:unit`, `scripts/e2e.sh` pass.
`Lsp.Server` and `Lsp.Checks` need hand-written twins (L5).
