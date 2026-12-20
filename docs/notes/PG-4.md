# PG-4: theme setting and two-tab guard (19 Dec 2026, feat/pg4 from fix/pg3b 6676cb94)

**Theme.** System (default), Light, Dark. A script in `index.html`'s head reads localStorage and sets `data-theme` before the stylesheet, and follows `prefers-color-scheme` live. All colours are variables in `style.css`. The editor uses our own light and dark colours (`editor/themes.js`, `palettes.mjs`; no new package). The output frame stays light.

**Two tabs** (`js/guard.mjs`): a tab holds a Web Lock on the project it shows, else it is read-only and writes nothing of it. "Edit here" asks the holder over BroadcastChannel to save and release; no answer in 3 s: the lock is stolen. No Web Locks: no guard.

**Contrast** (lowest; AA needs 4.5): palettes (`test/contrast.mjs`) light 5.01, dark 4.94; rendered text the same. Selected editor text: 4.24, 4.49.

**Tests**, 0 failed, Chrome 158 and Firefox 162:
- Online: theme and guard 29 + 27; store 13 + 13; page 13 + 13.
- Local, Haskell and self-hosted: page 12 + 12, disk 16 + 16, theme and guard 27 + 24; `pg_client.py` 136; `help_check.py` 32 / 28.

Screenshots: `PG-4/`.

**Limits.**
- `ficus playground` takes a new port each start, so a new origin: the chosen theme is lost at restart.
- Firefox cannot emulate the system scheme: live following is tested only online (in a frame); first paint under a dark system only in Chrome.
- Two servers on one folder are not guarded (the disk conflict banner still applies).
- Taking over keeps the last second of typing but takes no history snapshot of it.
- In Firefox a program using `prefers-color-scheme` sees light.
