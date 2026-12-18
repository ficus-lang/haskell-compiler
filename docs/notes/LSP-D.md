# LSP-D: `ficus lsp` v1 and the VS Code extension (design note)

18 Dec 2026, branch `design/lsp` from `ficus` 6d123fc9. No code. Sources read: W7 §5, §6, §8; `docs/notes/WIN-D4B.md`; `tooling/elmext/RESULTS.md`
and its extra test (below). **[S]** = checked in source. Costs in sessions.

## 0. What the source and the tests say

- **JSON**: the compiler has its own `Json.Decode`/`Json.Encode` (`compiler/src/Json`), and `elm.cabal` has no `aeson` [S]. `--report=json` is
  `Reporting.Exit.Help.reportToJson` over `Reporting.Error.toJson`: path, module, problems with `title`, `region`, `message` [S].
- **Regions**: canonical expressions, patterns and definitions are `A.Located` [S `AST/Canonical.hs`].
- **Types per node exist**: `Compile.typeCheckTyped` returns `Readout.Typed`, a map from `Key` (region start, end, node kind) to `TType`, for
  every expression and pattern, plus `_defs` for every definition, locals included [S `Type/Recorder.hs`, `Type/Readout.hs`]. JS-d1 and
  JsVecElab use it today. There is no `TYPED-IR-DESIGN.md`; this is the data source W7 §6 was missing.
- **Self-hosted stdin**: only `t5_repl.c` reads fd 0 (line chunks) [S]; LSP framing (`Content-Length`, exact byte counts) needs a small reader.
- **elm-language-server with `ficus`** (ELMEXT-1): plain Elm keeps every feature. **Extra test**, `elmLS.disableElmLSDiagnostics: true`:
  (a) the "Shapes not defined" errors in `Main.elm` go (they were elm-ls's own); (b) a broken line in `Main.elm` (`TYPE ERROR: uncomment me`)
  reaches the compiler on save: the wrapper log has two `exit=1` calls (11:52, 11:53) with `UNEXPECTED CAPITAL LETTER` at 41:1, and that squiggle
  stays; (c) `Shapes.fic` keeps its errors on `Word8`, `Vector` and after `where`: tree-sitter syntax errors, which the setting does not turn
  off. So stock elm-ls cannot be made quiet on `.fic` files.

## 1. Where `lsp` lives: both, written once

Same shape as `reactor` (D4b-3): **`Lsp.Rules`** (pure, translated by t5) decides every answer from a message and the server's state;
**`Lsp.Transport`** reads and writes framed messages: `ByteString` IO in Haskell, a kernel twin in the self-hosted compiler
(`Kernel/Lsp.fic` over ~60 lines of C that read exactly N bytes from fd 0, Linux and Windows).

**Checking runs in a child** of the same executable (`ficus __lsp-check ROOT FILE...`, like `__reactor-page`): it builds through the cached
`Details`, type checks the changed modules with `typeCheckTyped`, and writes per module the diagnostics and an **index** (symbols, uses to
definitions, region to type), using the `Binary` code both compilers already share for `.elmi`. The parent keeps the indexes and answers
queries from them. Reasons: a compiler crash (`T5.Crash` cannot be caught) costs one check, not the server; many compiles in one self-hosted
process are untested (D4b); the cabal library split of W7 §8 is not needed for v1; one code path for both compilers. Cost: a process per save
(`make` fully cached is 33 ms).

**Release and self-hosting:** the Linux release can ship the Haskell `ficus lsp`; Windows ships the self-hosted compiler, so it needs the
twin. After self-hosting only the translated `Rules` and the twin remain, so nothing is written twice. Haskell v1, twin: **+1**.

## 2. Own server, no fork

| | Initial | Ongoing | Self-hosting |
|---|---|---|---|
| **Own** (hand-written JSON-RPC on `compiler/src/Json`) | 4 (v1) | each language feature is already in the compiler | translated |
| Fork elm-language-server | 6 to 10: tree-sitter grammar, `.fic` module lookup, `ficus.json`, its TypeScript type inference for Vector, sized ints, abilities, attached functions | every Ficus feature twice, in TS; rebases on upstream; node + tree-sitter toolchain | never |
| Hybrid (fork for editing, `ficus` for diagnostics) | 3 to 5 (grammar must still change: (c) above) | grammar and lookup twice | never |

**Recommend own.** The compiler already has regions, types per node and JSON; the fork would re-implement the type system in TypeScript.
No new Hackage dependency, so Q7 does not arise (the `lsp` package would not translate to Ficus anyway). Plain Elm projects keep using the
Elm extension pointed at `ficus` (ELMEXT-1); that is the hybrid we get for free.

## 3. v1 features and their data

| Feature | Data |
|---|---|
| Diagnostics on save (and on open) | child build of the saved file and open files as roots; `Reporting.Error.toJson` regions; cleared per file on success; errors in an imported `.fic` go to that file |
| Go to definition | index: use region to (module, name, definition region); locals by a scope walk over canonical patterns; project modules, and package modules by parsing the cached package source (no type check) |
| Hover, top-level | annotations of `Artifacts`, doc comment from the source module; imported names from interfaces |
| Hover, local | `Readout.Typed._nodes`/`_defs` by region, printed with the existing type printer (defaulted variables shown as Elm would) |
| Document symbols | the parsed source module's declarations (no type check) |
| Formatting | **not advertised** until `ficus format` exists (W7 §5); `.elm` users keep elm-format through the Elm extension; adding it later is 0.5 |
| Projects | root = nearest `ficus.json` or `elm.json` above the file (as `Make` finds it); one state per root; `.elm` and `.fic` both |

Positions: Elm columns count code points, LSP counts UTF-16 units: converted per line from the document text. Not v1: completion, rename,
references, diagnostics while typing, workspace symbols.

## 4. Error tolerance

**v1:** a module that does not parse keeps its **last good index**; hover and definition answer from it and say "(from the last successful
check)"; positions that moved are accepted as wrong until the next good save. Diagnostics are always current.
**Next (1.5):** **declaration-level recovery** around `Parse.Module`: cut the text at column-0 declaration starts (`where` blocks of attached
functions are indented, so they stay with their type), parse header and pieces, report each bad piece, and give symbols and definitions
from the good pieces. Type checking the rest with the bad declarations removed needs the "not defined" errors that name a removed declaration
suppressed. Full tolerance (a CST with error nodes, shared with format (b)) belongs to the self-hosted stepper parser, as W7 §6 says.

## 5. The VS Code extension

**Contents** (~300 lines TypeScript): language id `ficus` for `.fic` with a TextMate grammar (the Elm extension's MIT grammar, credited,
plus `where`, `extern`, sized literals, `1_000`, EXPECT pragmas); `vscode-languageclient` starting `ficus lsp` (`ficus.path` setting);
document selector `ficus`, and `elm` when the root has `ficus.json` or `ficus.elmFiles` is on.
**Coexistence:** the Elm extension stays for pure Elm projects. In a Ficus project both would serve `.elm` files: the README says to
disable the Elm extension for that workspace, or set `elmLS.disableElmLSDiagnostics` (tested: (a), (b)).
**Publishing:** `vsce package`/`vsce publish` under the publisher the user creates (Azure DevOps token); Open VSX for VSCodium optional.
The extension is not part of self-hosting.

## 6. Slices and tests

| Slice | Content | Sessions |
|---|---|---|
| L1 | `Lsp.Rules`/`Lsp.Transport`, initialize, open/save/close, child check, diagnostics, document symbols | 1.5 |
| L2 | index, definition, hover top-level and local; Opus review of the hover data | 1.5 + 0.5 |
| L3 | VS Code extension, user checks it on the ELMEXT-1 projects | 1 |
| L4 | declaration-level recovery | 1.5 |
| L5 | self-hosted twin, Windows smoke | 1 |

**Test:** `ficus-tests/lsp/client.py`, a scripted client that starts `ficus lsp`, sends framed requests and compares answers with goldens:
copies of projects A and B; parse error, type error, error in a `.fic` and in an imported module, fix clears; diagnostics must equal
`make --report=json` of the same build (regions mapped); definition and hover at listed positions; a killed child; bad framing. Then a gate step,
and the same script against the twin (as `reactorcmds.py` does).

## Questions

1. Child per check (recommended) or in-process in Haskell?
2. `.elm` files in a `ficus.json` project served by our extension by default?
3. Publisher name, and Open VSX too?
4. Is declaration recovery (L4) part of the first release?
