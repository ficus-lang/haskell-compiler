# L2-R: review of the hover and definition data of `feat/lsp2` (19 Dec 2026, branch `review/lsp2`)

Scope: `git diff feat/lsp1..feat/lsp2`, binary `bin/elmficLSP2`. Tests: `lsp_client.py --elm elmficLSP2 --l2r` on the new
`projects/R` (not in the default run): 29 checks, 13 fail. A failing check is named `KNOWN <id>` and asserts the right answer.

## Wrong answers

- **W1 type variable names.** In `keep : a -> Int`, local `g y = ( y, x )` hovers as `g : a -> ( a, a1 )`; Elm says
  `b -> ( b, a )`. `Walk.names` names in order of appearance, so a flex variable takes a rigid one's letter.
  Fix: put the source-written names (rigid, base not `t`) in `used` first, then name the rest.
- **W2 unsaved edits.** `change: 0`: the server never sees the buffer. With one line added at the top, unsaved: hover on `pair x y =`
  is null; on `String` in `emoji : String -> String` it is `word : String`, `stale: false`.
  Fix: `change: 1`, keep the buffer, mark stale (or null) when it is not the indexed source; position mapping later.
- **W3 a dependency breaks the module.** Save `Helper.helper` as `String -> String`: Probe fails, keeps its old index, its file is
  unchanged, so hover `helper` is `Int -> Int`, `stale: false`. Fix: remember the files whose last check gave no index; mark them stale.
- **W4 record-pattern fields by text search.** `fields { y -- x is next` / `, x } =`: `x` is found in the comment (hover on the real
  `x` null, definition into the comment). `uni { naïve, na }`: ASCII-only `isWord` matches `na` in `naïve`.
  Fix: take the regions from `Src.PRecord [A.Located Name]`, matched by pattern region. `findLast` for aliases was right in all cases.
- **W5 constructor named like its type.** `type Id = Id String`: definition of `Id "a"` goes to `type Id`. Fix: tag definitions
  value/constructor/type and look up by the target's kind.

## Missing answers

- **M1 doc comment containing `{- -}`.** `pair`'s doc has `{- an example -}`; `fromStart` stops at the inner `{-`: no doc.
  Fix: count `{-`/`-}` nesting while scanning back (or use `Src._docs` when present).
- **M2 constructors get no doc.** `Green` of a multi-line `type Color` misses `The colors.`: the scan up meets `type Color`.
  Fix: a constructor shows its union's doc.

## Cosmetic

- **C1 scheme, not instance.** `same 1` shows `same : a -> a` (elm-language-server: `Int -> Int`); a pattern `Just x` shows
  `Just : a -> Maybe a`. Fix: also store the use node's type (`Readout._nodes`); show instance, then scheme.
- **C2** Hover on `H` of `H.helper` answers `helper`: the spot covers the qualifier. Fix: range starts at `end - length name`.

## Checked, no finding

Smallest spot (nested, multi-line constructor patterns: inner one wins). Unannotated top-levels (`number -> number`), rigid
arguments, extensible records, record update, `exposing (..)` and `as`, UTF-16 (two emoji, CRLF). `.fic`: `where` member with doc
and definition, `Vector Word8`, a `Word8` lambda argument, a constructor pattern. Local shadowing: Elm rejects it, so the name-keyed
`Locals` map is safe. Limits already in L2.md are not repeated.

## Fix work

About 1 day: W1, W3, W5, C2 0.1 each; W4, M1+M2, C1 0.2 each; W2 0.3. Each fix turns its `KNOWN` check green; then fold `--l2r`
into the default run.
