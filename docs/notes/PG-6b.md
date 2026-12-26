# PG-6b: hashed URLs, git packages in the playground, final dist/ (20 Dec 2026)

feat/pg6b = feat/pg6 e5380216 + integ/dec26 921cf155 (one conflict: module order in elm.cabal).

**Hashed URLs** (`firmiana-tools/pg/pg_hash.py`, run by `page/build.sh`). Every file the page loads is `name-<hash>.ext`; imports
are rewritten. Three keep their names:
- `entry.js` (from `page/entry.js`): the manifest and the theme script. It replaces `manifest.json`.
- `index.html`: only loads `entry.js`.
- `bundle/pkg/index.json`: has a `build` id; a page refuses another build's list.

Host these three with `Cache-Control: no-cache`; the rest may be `immutable`. A redeploy removes the old files, so an open page
goes on with what it has, and a failure says the playground was updated and asks for a reload. A cached old `entry.js`
reloads itself once. Keeping old files on the host would let open pages go on fully, except the package list
(`index.json`).

**Redeploy test** (`page/test/pg_redeploy_test.mjs`, B from `redeploy_b.py`; manual, not in the gates):
Chrome 158 and Firefox 162, 25/0 each, on the final dist: no hashed file of B reaches a page opened on A.

**Git packages.** Before, the playground's Add and Remove both failed where `firmiana.lock` holds git packages (the new checks on
elmficPG6: 11 failures). Now:
- Add is `fmn install`'s own code (`GitCommands.installYes`).
- Remove gives the solver the lock's versions. It keeps the removed package's lock entry, so adding it back takes the same
  commit.
- Both first fetch locked packages into an empty cache, as `make` does.
- A refusal or failure (moved tag, broken package) leaves elm.json and firmiana.lock as they were.

As with `fmn install`, Add of a name Elm's registry lacks asks GitHub for it.

**Tests** (both compilers for server checks): pg_client 136/0, pkg_client 72/0, help 0 failed, gitpkgcmds 155/0. Local page: picker 70/0, run_local
0 failed. Online, both browsers, 0 failed: history, store, theme, page, picker, PG-5b, release. Ten packages, three ways: 10 the
same.

**dist** `results/pg6b/dist`, from commit 236fd2d3 (later commits are notes only): 149 files, 7,224,967 bytes, plus `dist-manifest.json` (hashes,
commit, tools, command). A first visit is 2.68 MB with the brotli decoder, 2.61 MB without, if the host gzips text files;
4.02 MB with no compression.

**Not done.** Safari untested. The dist is not byte for byte reproducible.
