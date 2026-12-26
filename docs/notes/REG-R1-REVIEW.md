# REG-R1 review (feat/reg-r1 ac762899, bin/elmficREGR1, 18 Dec)

Read: REGISTRY.md §2, §8 and the diff from integ/dec21. Tested with `firmiana-tests/r1rev/probe.py` (local remotes through the test's `insteadOf`, strace for connects).
**[T]** tested, **[R]** from reading only.

**Verdict: two blockers, both small fixes in `Firmiana.Lock` / `GitPackages.prepare`.**

## Blockers for the RC

**B1. A lock entry for a name on Elm's site replaces Elm's cached copy for every project [T, P1].** `prepareAll` takes any lock
entry, never asking `inElm`. Case: `firmiana.lock` names `elm/json 1.1.3`, `git+https://github.com/elm/json`, and a commit whose
`Json/Encode.elm` is changed. `make` deletes `packages/elm/json/1.1.3` (no `.firmiana-tree` mark, so `cachedOk` fails) and writes
the git tree there. After that, a plain `elm.json` project in the same home compiles with the changed file. Details trusts
the folder. The `elm/` author also lets the tree carry kernel JS, and with B2 it can come from any host.
*Fix:* `prepare` and `fetchForInstall` refuse a lock entry whose name Elm's registry or the kit has, and always refuse the authors
`elm` and `elm-explorations` (new BAD FIRMIANA.LOCK reason). `writeTree` refuses a folder that exists without a mark.

**B2. The lock's `source` is not tied to the name, and the mirror is keyed by name [T, P2].** Case: project A's lock says
`alice/matrix` comes from `git+https://github.com/mallory/matrix`. `make` succeeds. It force-fetches mallory's tag `1.0.0` into
`git/alice/matrix.git`. Project B then runs `install alice/matrix 1.0.0 --offline` and locks **mallory's commit** with
`"source": "git+https://github.com/alice/matrix"`. Online, B gets alice's commit. One hostile clone poisons every later offline
install of that name. The lock also accepts `https://user:token@host` and internal hosts.
*Fix (R1):* the lock's `source` must equal `git+` + `defaultUrl pkg` (R1 has no `"sources"` table), else BAD FIRMIANA.LOCK.
*R2:* key the mirror by a hash of the URL, and keep the name only in the lock.

## Fix in R2

**R2-1. `hashFolder` follows symbolic links [T, P3].** A file in the cache replaced by a link to an outside file with the same
bytes passes, and the compiler then reads outside the cache. A link `loop -> .` crashes `make` with an internal error ("Too many
levels of symbolic links") instead of a refetch. A FIFO would hang it [R]. Needs write access to the cache.
*Fix:* list entries with `getSymbolicLinkMetadata`. Any entry that is not a regular file or a folder counts as a mismatch, so the
folder is removed and taken again.

**R2-2. One folder per name and version, checked before Details reads it [R].** The hash is checked under `git/lock`, but Details
reads after the lock is released. Two projects with different commits for one name and version (after `install --update` in one, or
with B2) rewrite the folder under each other's build. So do author names differing only in case on Windows and macOS [R].

**R2-3. `install --update` takes a moved tag without asking [T, gitpkgcmds case].** It prints "It is already installed!", no commits. *Fix:* show locked → new commit and tree, then ask `[Y/n]` (`--yes`), as §2 does for C.

**R2-4. Prompts [R].** `GIT_TERMINAL_PROMPT=0` is set only when unset; Git Credential Manager can still open a window. *Fix:* always set it, plus `GCM_INTERACTIVE=never` and
`-c credential.interactive=never`.

## Answers

**(1) Hash.** The line `PATH NUL SIZE NUL HEX LF` is injective, because paths are printable ASCII with no NUL or LF. The sort is
bytewise. Contents are git blobs, so CRLF, `.gitattributes`, filters and the order of `ls-tree` change nothing. Empty files hash
by size 0. Modes are neither hashed nor written, so equal hashes mean equal files on disk. CRLF, attributes, case clashes and `aux.txt` are covered by gitpkgcmds and winsmoke
[T].
*Notes [R]:* add `COM0`, `LPT0` and `aux .txt` (space before the extension) to the device names. Paths over 260 characters fail
to write on Windows.

**(2) Commands and paths.** Beyond B1 and B2, none found. No checkout, no hooks; fetches go into our own bare mirror; URLs are
`https://` only (no `ext::`, `file:`), with `--end-of-options` (lock option injection refused [T, suite]). Tree paths cannot leave the folder. A `c-ffi`
dependency is refused (Details.hs:491).
*Notes [R]:* FFI-a3 must treat a git package's `cflags`/`ldflags` as code (`-fplugin`, `-B`, `-wrapper`). `--end-of-options`
needs git 2.24+. Set `transfer.fsckObjects=true`. A huge blob is read whole into memory.

**(3) Tags.** A moved tag gives MOVED TAG, a deleted one MISSING TAG, and a changed tree CHANGED TREE [T, suite]. A force-pushed
branch does not matter (only tags are used); with a complete cache git is not asked, by design. The
messages are clear. Smaller points:
- A tag that names a non-commit is reported as "moved while I fetched it" [R].
- After a tag is force-fetched, `git gc --auto` may prune the old commit, so an older lock later fails `--offline` [R]. Keep
  `refs/firmiana/<commit>` in the mirror.

**(4) Offline.** strace showed no `connect` for `make --offline`, with `elm/json` absent or only its `elm.json` cached (both
NoOfflineSolution) [T]. `Details.downloadPackage` has no offline guard [R], so guard it with
`Flags.getOffline`. `--locked` alone still reaches the network on a cache miss (ls-remote, registry update), by design; document it.

**(5) Cache and Q1.** Naming git trees by tree hash is **necessary but not enough**: it fixes R2-2 and the Elm/git folder clash.
Also needed:
- Details and the solver must find a locked package through the lock, not through `R.package pkg vsn`.
- B1's refusal, or the lock still overrides an Elm name for its own project.
- B2's URL-keyed mirror.

R2-1 (lstat) is needed regardless.
