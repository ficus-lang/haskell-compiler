# PG-5: package picker, Add and Remove, server-kept theme (19 Dec 2026, feat/pg5 from feat/pg4 51ccd50f)

**Picker** (both pages, `Packages.elm`): the Packages button opens a panel where the output is: search over name and summary (all
words; name matches first; 30 shown), a version per result, Add, and the project's direct packages with Remove (none for
elm/core). The project file is a new tab beside the modules; the picker is read from its text, and a change writes it.

**Local** (`fmn playground`). New endpoints, token, Origin and Authorization as the others: `api/packages {refresh}`,
`api/package-add {name}`, `api/package-remove {name}`, `api/theme {theme}`.
- List: package.elm-lang.org's `search.json`, fetched by a child, kept in `FIRMIANA_HOME/playground/elm-search.json`; age and Refresh
  shown; a failed fetch keeps the old list. `FIRMIANA_PLAYGROUND_INDEX_URL` overrides the URL.
- Add: a child running `install`'s own code, its question answered yes.
- Remove: new `Uninstall.hs`. Install's constraint ladder (every version kept first), then only what the remaining direct and test
  dependencies reach; a package another needs becomes indirect. elm/json always stays: the compiler requires it in an application.
- Both are refused while a compile or another change runs; meanwhile compiles and saves of the project file are refused. On any
  failure the old project file is put back byte for byte.
- `firmiana.json` folders work the same.
- Theme: `FIRMIANA_HOME/playground/settings.json`, written into `<html data-server-theme>`. Online keeps localStorage.

**Online.** No solver: `js/packages.mjs` edits elm.json from `page/packages.json`, format 1:

    { "format": 1,
      "packages": [ {"name": "elm/json", "version": "1.1.3", "summary": "..."} ],                    what search shows (3 stubs)
      "releases": { "elm/json": {"version": "1.1.3", "deps": ["elm/core"]}, ... } }                   what the page can compile

`releases` needs one entry per compilable package (PG-5b: the 122). Add writes the direct entry and missing indirect ones; Remove
prunes only when `releases` describes everything left, else the package becomes indirect. A project's elm.json is stored with it
and travels in share links, Download and Open.

**Contrast**, selected editor text: light 4.24 → 4.53 (the type colour darkened), dark 4.49 → 4.62 (selection darkened).
`contrast.mjs` now fails on selected text too.

**Tests**, 0 failed; Chrome and Firefox; Haskell and self-hosted unless noted:
- `firmiana-tests/playground/pkg_client.py` (new): 53.
- `page/test/pg_pkg_test.mjs` (new): local 35 per browser; online 16 per browser.
- PG-4's local page 12, disk 16, theme and guard 27 (Chrome) / 24 (Firefox); online store 13, theme and guard 29 / 28, page 13.
- `pg_client.py` 136; `help_check.py` 32 / 28; `pkgcmds.py --only install` 26 (self against Haskell).

The online page runs the older WASM compiler of the test dist; PG-5 changes no compiler code that it uses.

**Limits.**
- No firmiana-lang index exists yet (REG step 2), so only Elm packages are listed; the panel says so.
- feat/pg4 lacks REG-R1's git packages: after a merge, Add and Remove must be checked against `firmiana.lock` projects.
- Remove takes direct dependencies only, not test ones. It does not check whether modules still import the package.
- A server killed during Add can leave the new elm.json unverified (the old one is in `.playground-history`).
- On a folder without network or registry, Add fails with install's message.
- Online, a project whose elm.json names a package outside the bundle does not compile.
- A new project under `fmn playground` shares the folder's project file.

Screenshots (`PG-5/`): `picker-local-light.png`, `picker-local-dark.png`, `picker-online-light.png`, `picker-online-dark.png`.

Proposed, not added: a `playground` gate step running `help_check.py` and `pkg_client.py` (gates.sh has none).
