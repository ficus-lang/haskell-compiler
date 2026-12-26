# RENAME-F: Ficus to Firmiana

The script is `rename/firmiana.sh` (rules in `rename/firmiana.py`). The branch `rename/firmiana` it was tried on is
throw-away; the script and this note are the result.

## The real run (INTEG-37, branch `integ/dec37b`)

`integ/dec37` is the first attempt (command `firmiana`); it is kept and not used. In `integ/dec37b`:

- **P** = `d29f342f8`: integ/dec36 608a06ee3 + perf/cs5 + fix/stack-msg + `#define FIC_DEV 1` in development C + the
  script (with `FIRMIGUI` and the command `fmn`) + perf/cs2 775ef5ae2 with fix/post54 (which has fix/lettime-limit).
  `bin/elmficINTEG37P2` (b1811278e) has the same compiler
  sources.
- **R** = `16ef83200`: `bash rename/firmiana.sh --apply` on P, nothing by hand.
- After R, hand edits: the identity steps, `rename/outside.sh`, labels and the al1c binary (`elmficINTEG37e`),
  `nq/post-steps.txt` (with `csplit`), two expected hashes, the include order in `float_format.py`.
- fix/post54 44b7322fa (stdout is flushed before a note on stderr) is merged after R.
- `integ/dec37b-trial` (66826f565) is the same work before perf/cs2; R there was `9b135aed6`.

Still to do, after `ficus-post-54` and its rerun `post54fix` have finished, in this order:

1. Stop the night worker (`nq/run.sh --until 07:00`). `nq/jobs` and `nq/running` must be empty; `nq/` scripts are
   renamed, and a running shell script must not change under it. The held job `regr1b-affected` cannot run under the
   renamed `nq/` until its worktree is converted.
2. From the workspace: `bash ficcus-haskell-compiler-integ37/rename/outside.sh` (dry run), then with `--apply`.
3. Run the commit commands it prints (six repositories, then `targets/run_all.py` and `tests/attach` in the workspace).
4. `git -C ficcus-haskell-compiler merge --ff-only integ/dec37b`.
5. `make -C gui-host clean && make -C gui-host && make -C gui-host B=dist dist/gui-host dist/gui-native/link.txt dist/gui-host-services.txt`
6. From the main tree (`ficcus-haskell-compiler`):

   ```sh
   MERGE_REASON='INTEG-37: the rename to Firmiana (command fmn) on integ/dec36, with perf/cs2, perf/cs5, fix/stack-msg, fix/post54; every step' \
   nq/submit.sh firmiana-post-55 ../ficcus-haskell-compiler-integ37 "$(git rev-parse integ/dec37b)" \
     $(cat nq/post-steps.txt) run:docs/notes/KNOWN-CLO/own.sh run:firmiana-tests/al1c/stress.sh
   ```

   then start `nq/run.sh` again. The list is that of `ficus-post-54` plus `stackmsg` and `csplit` (post-54 named `fixedpoint devself
   winself` a second time after `summary`; here each step runs once). `stress.sh` takes `bin/elmficINTEG37e`.

## What `rename/outside.sh` does

Dry run by default. In `tests/types`, `tests/lib`, `gui-host` and `packages/{lazy-list,linear-algebra,harness}` it
applies the script's rules (`--other-repo`) and stages; `targets/run_all.py` learns the key `fmn`; the untracked
`ficus-tools/{llvm-mingw-20261202,win-host,dom/node_modules}` of the main tree move to `firmiana-tools/`; the links
`tools` and `tests/attach` follow. It commits and deletes nothing. It refuses `--apply` while `nq/jobs` or `nq/running`
holds a job or a repository to convert has uncommitted tracked changes. Not converted: `compat-eco` (the gates read
it at a pinned commit that names nothing of the language), `corpus`, `elm-home-difftest`, the other packages.
`tools/fic-exe.sh` is a file of this repository (`tools` is a link into it), so R renames it.

The `suite` gate compiles nothing without the `run_all.py` change: the key `fic` of `runall/suite.json` is renamed, and
the old gate counted only the hand-written C (so the first trial's "16 of 16" tested no Firmiana program). The gate now
fails below 16 compiled programs.

## Identity steps across R

a3b-identity, e1p-identity part 1, t1a, t1c2, dx0, iterbid and itereid compare with a build of the merge base. When
that commit lies before R, or `ficus` has already been moved to the branch and nothing was merged since R, `idref.py`
takes **P** (`R^1`) and says so. P gets the programs under their old names (`oldnames.py` converts a copy), and the new
output is compared with the names mapped back. No difference is intended (`identity-expect.txt` is empty). If P cannot
be built, the steps fail.

## Convert an open branch

On the branch, with a clean tree:

```sh
git merge d29f342f8              # P: the last commit before the rename; resolve as usual
bash rename/firmiana.sh --apply
git commit -m 'Rename Ficus to Firmiana (rename/firmiana.sh --apply)'
git merge -s ours 16ef83200      # R: records it as merged; the tree already has its content
git merge ficus                  # whatever came after R
```

`-s ours` is right only here: after step 2 the branch holds everything R holds. Tried on `fix/vec-task`: the converted
branch differs from R in its own 10 files and nothing else.

A worktree that has not been converted cannot be queued with the renamed `nq/` (it looks for `firmiana-tests/` and
`executable firmiana`). Untracked files (`elm-stuff`, `dist-newstyle`) stay; a fresh build is simplest. Ignored outputs stay under the other
name's directories when a tree changes between an old and a renamed branch (`ficus-tests/` after the merge in the main
tree; `firmiana-tests/` when going back): the script refuses to apply over such a directory, so move it away first.

## What the script does

- **The command is `fmn`** (`rename/command.py`): a lowercase `ficus` that stands alone becomes `fmn` (executable,
  cabal target, `bin/fmn`, `fmn.exe`, `fmn.wasm`, every `fmn make` in messages, help, notes, scripts). It stays
  `firmiana` in a longer name, a name in code, a quoted string that is not plainly a command (the `elm.json` key,
  language labels, LSP `source` and server name), `share/firmiana`, package authors, `firmiana:` namespaces, the WASM
  import module and the GUI host's scheme and handlers. The dry run lists every such place with its reason: read it.
- `Ficus`, `ficus`, `FICUS` to `Firmiana`, `firmiana`, `FIRMIANA`: modules and paths, `firmiana.json`,
  `firmiana.lock`, the `elm.json` key, `FIRMIANA_*`, `firmiana-tests/`, `firmiana-tools/`, cache and overlay names,
  `share/firmiana`, the GitHub organization `firmiana-lang`.
- The short prefix `fic`, `Fic`, `FIC` to `fmn`, `Fmn`, `FMN` everywhere else: `.fmn`, `fmn_`, `FMN_`, `fmnrt.h`,
  `-DFMN_*`, `FMNTEST_*`, `_FmnVec_*` and the other kernel names, `FmnOverlay*`, `fmnDom*`, `SameFmn`, test names
  such as `letfmn`.
- Kept, by meaning: English words (specific, efficient, traffic, official, significant, certificate, modification,
  classification, unification, notification, scientific, sufficient, suffice, difficult, deficit and the like),
  `FICLONE`, the binary names `elmfic*`, the FFI slice `ffic-*`, old `ficc`/`ficcus` names. The run prints them all.
- Protected: directory names outside the repository, the gate lock, branch names (`ficus`,
  `origin/ficus`, `feat/repl-fic`) and commit ids after them, `ficus-lang/linear-algebra@ebb2410`, the GitHub test
  repository `ficus-git-install-test`.
- The 8-byte magic of a `.gui` trailer: `FICUSGUI` to `FIRMIGUI`.
- Report header lines (`-- TITLE ---- file`) lose a dash per added letter.
- A name recognised by byte values: `CGen/Items.hs` (CS-2) knows `fic_x12` by `f` (102) and `i` (105); without the
  fixed place every divided build of the renamed compiler fails in the C compiler.
- Fixed places (`FIXUPS`): `impl[6:]` in `bigint/bench/bench.py` becomes `impl[9:]`, a length of the name written as a
  number; `CGen/LiteralGuard.hs` and `t5/src/T5/Embedded.hs` spell `fic_` one character at a time (`"f" : "i" : "c" : "_"`).
  `--apply` stops if one no longer applies, or if a new letter-by-letter spelling is left.
- Haskell and `.fic` layout blocks that a longer name would misalign are re-aligned (none at perf/cs3).

`fmn_` and `FMN_` have the length of `fic_` and `FIC_`, and `.fmn` of `.fic`; `Ficus` grows by 3, the command shrinks
by 2 (report headers are padded either way; hand-wrapped text and aligned columns are not re-wrapped).

## Left by hand

In the repository:

- **Hashes of names** in expected files: `python3 firmiana-tests/examples.py ... --update --only parse`.
- **Expected reports that wrap.** A message with the name in it can wrap differently: let the gates show them.
  Column-aligned expected tables likewise.
- **Sorted output.** `Firmiana` and `fmn` sort after `field`, `file`, `find`; `Ficus` and `fic` sorted before them.
- **The branch name `ficus`.** If the integration branch is renamed, change the default in `affected.py`, `idref.py`,
  `nq/jobcheck.py`, `bench/ann.py` and `gatesr4a_test.py`.
- **GitHub**: the repository and the index must exist under `firmiana-lang` for the renamed URLs.

Outside the repository: what the gates read is `rename/outside.sh`'s work (above). Left: `vscode-ficus`, `tooling`,
`website` (their own renames), the other packages, `bench/ref` and earlier results (language key `ficus`),
`ficus-planning`, `docs/`, `CLAUDE.md`.

## Tried on perf/cs3 1c65f101b

6,717 tracked files change path and 36,968 lines in 2,024 files change (`git` counts 7,426 entries). Binary
`bin/elmficRENF` (25 Dec 2026); the Haskell built at the first try.

| Check | Result |
| --- | --- |
| C against `elmficCS3`, names mapped back | 386 builds of 188 projects: 357 identical, 29 with no C on either side and the same exit status, 0 different |
| JavaScript of `.elm` (`jsid`) | 24 identical, 0 different, 4 listed as before |
| `suite` (with `--san`) | 16 of 16 of the hand-written C only: no Firmiana program was compiled (see above) |
| `fbip` | 66 ok |
| `help` | 33 checks, 0 failed |
| `examples` | 438 ok, 1 DIFF: `parse.types`, two `sig#` values (hashes of signatures that name a module) |

The gates ran on the binary before the `LiteralGuard` fix; the C comparison above ran again on the fixed one.
The C comparison found that fix: without it a string literal holding `fmn_` pulled runtime files into the program
(`e3ar/R4NoPorts`). No other gate ran (types, the self-hosting gates, Windows, WASM): the full job after the real run.
