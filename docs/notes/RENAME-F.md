# RENAME-F: Ficus to Firmiana

The script is `rename/firmiana.sh` (rules in `rename/firmiana.py`). The branch `rename/firmiana` it was tried on is
throw-away; the script and this note are the result.

## Run it (after the push of INTEG-36)

1. Drain the nq queue (nothing in `nq/jobs`, `nq/running` or `nq/held`) and stop the worker: `nq/` scripts are renamed
   too, and a running shell script must not change under it.
2. Put the script on the integration branch `ficus`: cherry-pick the `RENAME-F:` commits of `rename/firmiana`
   (not the commit `Rename Ficus to Firmiana`). Call the result **P**.
3. From a clean tree: `bash rename/firmiana.sh` (dry run; `-v` lists every moved name, renamed word and changed
   expected file), then `bash rename/firmiana.sh --apply`. It edits, moves with `git mv` and stages.
4. Commit exactly that: `git commit -m 'Rename Ficus to Firmiana (rename/firmiana.sh --apply)'`. Call it **R**.
   **No hand edit goes into R**: the conversion of open branches depends on R being the script's output. Hand edits are
   later commits.
5. Build (`cabal -j1 build exe:firmiana`), then a full job. A post job's name must now start with `firmiana-post`
   (`nq/jobcheck.py` checks the step list only for that prefix).

A second run on the result changes nothing. `--apply` changes nothing when something already exists under a new name
(left over `elm-stuff` of an earlier renamed build, say): remove it and run again.

## Convert an open branch

On the branch, with a clean tree:

```sh
git merge P                      # the last commit before the rename; resolve as usual
bash rename/firmiana.sh --apply
git commit -m 'Rename Ficus to Firmiana (rename/firmiana.sh --apply)'
git merge -s ours R              # records R as merged; the tree already has its content
git merge ficus                  # whatever came after R
```

`-s ours` is right only here: after step 2 the branch holds everything R holds. Tried on `fix/vec-task`: the converted
branch differs from R in its own 10 files and nothing else.

A worktree that has not been converted cannot be queued with the renamed `nq/` (it looks for `firmiana-tests/` and
`executable firmiana`). Untracked files (`elm-stuff`, `dist-newstyle`) stay; a fresh build is simplest.

## What the script does

- `Ficus`, `ficus`, `FICUS` to `Firmiana`, `firmiana`, `FIRMIANA`: modules and paths, the command, `firmiana.json`,
  `firmiana.lock`, the `elm.json` key, `FIRMIANA_*`, `firmiana-tests/`, `firmiana-tools/`, cache and overlay names,
  `share/firmiana`, the GitHub organization `firmiana-lang`.
- The short prefix `fic`, `Fic`, `FIC` to `fmn`, `Fmn`, `FMN` everywhere else: `.fmn`, `fmn_`, `FMN_`, `fmnrt.h`,
  `-DFMN_*`, `FMNTEST_*`, `_FmnVec_*` and the other kernel names, `FmnOverlay*`, `fmnDom*`, `SameFmn`, test names
  such as `letfmn`.
- Kept, by meaning: English words (specific, efficient, traffic, official, significant, certificate, modification,
  classification, unification, notification, scientific, sufficient, suffice, difficult, deficit and the like),
  `FICLONE`, the binary names `elmfic*`, the FFI slice `ffic-*`, old `ficc`/`ficcus` names. The run prints them all.
- Protected: directory names outside the repository, `tools/fic-exe.sh`, the gate lock, branch names (`ficus`,
  `origin/ficus`, `feat/repl-fic`) and commit ids after them, `ficus-lang/linear-algebra@ebb2410`, the GitHub test
  repository `ficus-git-install-test`, the `.gui` trailer magic `FICUSGUI`.
- Report header lines (`-- TITLE ---- file`) lose a dash per added letter.
- Fixed places (`FIXUPS`): `impl[6:]` in `bigint/bench/bench.py` becomes `impl[9:]`, a length of the name written as a
  number; `CGen/LiteralGuard.hs` and `t5/src/T5/Embedded.hs` spell `fic_` one character at a time (`"f" : "i" : "c" : "_"`).
  `--apply` stops if one no longer applies, or if a new letter-by-letter spelling is left.
- Haskell and `.fic` layout blocks that a longer name would misalign are re-aligned (none at perf/cs3).

`fmn_` and `FMN_` have the length of `fic_` and `FIC_`, and `.fmn` of `.fic`; only `Ficus` grows (by 3).

## Left by hand

In the repository:

- **Hashes of names** in expected files: `python3 firmiana-tests/examples.py ... --update --only parse`.
- **Expected reports that wrap.** A message with the name in it can wrap differently: let the gates show them.
  Column-aligned expected tables likewise.
- **Sorted output.** `Firmiana` and `fmn` sort after `field`, `file`, `find`; `Ficus` and `fic` sorted before them.
- **`FICUSGUI`** (8 bytes at a fixed offset, shared with gui-host): decide on an 8-byte successor, or keep it.
- **The branch name `ficus`.** If the integration branch is renamed, change the default in `affected.py`, `idref.py`,
  `nq/jobcheck.py`, `bench/ann.py` and `gatesr4a_test.py`.
- **GitHub**: the repository and the index must exist under `firmiana-lang` for the renamed URLs.

Outside the repository, read by its scripts (the run prints this list last, with `.fic` counts):

| Where | What |
| --- | --- |
| `tools/fic-exe.sh` | `FIRMIANA_ELM`, `FIRMIANA_CC`, `FIRMIANA_FLAGS`, `src/Main.fmn` (`libsuite.sh` calls it) |
| `tests/lib` | `libtests.py` writes `Main.fic` |
| `tests/types`, `packages`, `corpus`, `compat-eco` | `.fic` sources and expected reports that gates read |
| `bench/ref`, `bench/results`, `results/wasm-bench` | the language key `ficus` in earlier results |
| `gui-host` | `fic_`/`FIC_` names, `__ficus*` messages, `ficus.json`, `share/ficus`, the trailer magic |
| `vscode-ficus`, `tooling`, `website` | their own renames |
| `ficus-planning`, `docs/`, `CLAUDE.md` | planners and the user |
| `targets/` | nothing: the hand-written C has its own `fic_` names |

## Tried on perf/cs3 1c65f101b

6,717 tracked files change path and 36,968 lines in 2,024 files change (`git` counts 7,426 entries). Binary
`bin/elmficRENF` (25 Dec 2026); the Haskell built at the first try.

| Check | Result |
| --- | --- |
| C against `elmficCS3`, names mapped back | 386 builds of 188 projects: 357 identical, 29 with no C on either side and the same exit status, 0 different |
| JavaScript of `.elm` (`jsid`) | 24 identical, 0 different, 4 listed as before |
| `suite` (with `--san`) | 16 of 16 |
| `fbip` | 66 ok |
| `help` | 33 checks, 0 failed |
| `examples` | 438 ok, 1 DIFF: `parse.types`, two `sig#` values (hashes of signatures that name a module) |

The gates ran on the binary before the `LiteralGuard` fix; the C comparison above ran again on the fixed one.
The C comparison found that fix: without it a string literal holding `fmn_` pulled runtime files into the program
(`e3ar/R4NoPorts`). No other gate ran (types, the self-hosting gates, Windows, WASM): the full job after the real run.
