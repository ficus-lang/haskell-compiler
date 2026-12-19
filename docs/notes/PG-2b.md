# PG-2b: saving work in the playground (19 Dec 2026, feat/pg2b from feat/pg2 a2829564)

Everything stays in the browser; no server. Elm owns the state (`src/Main.elm`, new `Project.elm`, `History.elm`,
`Clock.elm`); the JS glue only carries it out: `js/store.mjs` (IndexedDB: projects, snapshots, last project),
`js/zip.mjs` (a zip reader and writer written for the page: stored and deflate through CompressionStream, CRC-32; nothing
vendored), `js/files.mjs` (Download, Open, drag and drop), `js/share.mjs` (`#p=` carries every module; PG-2's `#elm=`
and `#fic=` links still open).

**Saving.** A save comes 1 s after typing stops; structural changes (new, rename, module, restore) save at once. On
`visibilitychange` and `pagehide` the glue asks Elm for a save and also writes a draft to localStorage, read back at the
next load. The draft is needed because Elm's outgoing port delivers one message per `setTimeout(0)` tick, so a fast
typist builds a backlog that `pagehide` overtakes. The draft therefore takes the active module's text from the editor
itself.

**History.** At most 20 snapshots a project. The newest is provisional (replaced while the one before it is under 30 s
older); past 20, the interior snapshot with the smallest gap for its age goes. `test/history/sim.sh`: an 8 h day (481
saves) keeps 20 reaching back 8 h; a week of sessions keeps 20 reaching back 6.1 days.

**Projects.** New, rename, delete (with confirmation), switch; modules as tabs (`.elm` and `.fic`); examples, opened
files and share links become new projects. A downloaded zip (`elm.json` from `bundle/elm.json`, `src/`) builds with
`bin/elmficHead make src/Main.elm`.

**Tests** (`test/run.sh`: sim, `pg_store_test.mjs`, then PG-2's `pg_page_test.mjs`, on a full `build.sh` dist): 13/13
storage checks and 13/13 page checks in each of Chrome 158 and Firefox 162. The storage checks cover autosave and reload,
SIGKILL of the browser, pagehide before the autosave, history restore, projects, multi-module compile (Elm and .fic), an
error click that opens the right tab, `#p=` links, a zip round trip through real browser downloads, and the banner with
no storage and with a full store.

**Sizes.** The page adds 16 KB gzip (total 5.40 MB). Store after the test: 6 projects 3.2 KB, 9 snapshots 4.2 KB
(estimate 56 KB Chrome, 98 KB Firefox). The share link of a 3-module project is 319 characters.

**Open.**
- Private windows can't be detected. Chrome incognito and Firefox private mode give working in-memory IndexedDB with
  the normal quota, so the banner shows only when storage is missing or full (the test simulates both).
- Firefox's `persist()` prompts the user; headless, it never answers (status: "asked the browser to keep it"). Chrome
  says best-effort.
- Two tabs editing the same project overwrite each other's saves (no cross-tab lock).
