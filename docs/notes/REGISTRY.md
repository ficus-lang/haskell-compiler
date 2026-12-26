# REG: the package registry, git installs first, then a static index (design note)

18 Dec 2026, branch `design/registry` from `ficus` `6d123fc9`. No code. Read: W7 §1, §2, §12 (`design/w7` fc27a53b); `docs/elm.json/package.md`;
`Deps.Solver`, `Deps.Registry`, `Deps.Website`, `Elm.Details` (download), `Firmiana.CorePackages`, `Firmiana.Manifest`; `PublishGuard` on
`fix/pub0`; FFI-D8 (`docs/FFI-DESIGN.md`); the self-hosted kernel `firmiana-tools/t5/kernel` (Http, zip, SHA). [S] checked in source, [A] assumed.
Decided by the user (not reopened): option B in three steps; one file per package; publish by pull request, merged by CI when green;
`install` reads the index, then the git URL; the standard library stays in the kit.

## 0. What exists today [S]

- Versions come from Elm's `registry.dat` (`Registry.getVersions`); the solver reads each candidate's `elm.json` from
  `Website.metadata pkg vsn "elm.json"`; `Details` downloads `endpoint.json`, then the GitHub zip, checked by SHA-1 (`Http.getArchive`).
  `Website.domain` is the only site. No git source, no lock, no `c-packages` list and no flag allowlist exist yet.
- A dependency whose manifest has `"firmiana"."c-ffi"` is refused outright (`Details.build`, `BD_CarriesC`, "until FFI-a3").
- Firmiana settings live in ONE `"firmiana"` object of `elm.json` or `firmiana.json` (`Firmiana.Manifest`, FFI-a2). New keys go there.
- Core packages (`cmditch/elm-bigint`, `elm-explorations/linear-algebra`, `elm/http`, `elm/file`) replace Elm packages by name and
  range in C and WASM builds, but their `elm.json` is still the Elm package's: the Elm package must still be fetched.
- Both compilers have SHA-256 (Haskell `SHA` package; `t5_bytes_sha256`) and a zip reader (zip-archive; `t5_http_zip_extract`).
  The self-hosted compiler has `install`, `diff`, `bump` (WIN-D4a); `publish` is Elm's and uploads to Elm's site (WIN-D4P), guarded on `fix/pub0`.

## 1. Changes to W7 since 28 Nov

1. Lock data is a separate generated `firmiana.lock` (W7 Q2 as proposed); a moved tag is a hard error (Q3); the index is now decided (Q4).
2. The `"sources"` table and `"c-packages"` go inside the `"firmiana"` object, not at the top level (FFI-a2 schema).
3. A package source is now one of four: **kit**, **index**, **git**, and (step 1 only) **Elm's site**. W7 had only git and Elm's site.
4. Every new module must also exist in the self-hosted compiler: the slices below count both. Git runs as a child process (WIN-D4b1).
5. `publish` must never reach `Website.route "/register"` for a Firmiana package (PUB-0); in step 2 it no longer uploads at all.

## 2. Step 1: git installs (release candidate)

**Which project.** An `elm.json` project with no `"firmiana"` object keeps Elm's behaviour exactly. A Firmiana project (`firmiana.json`, or a
`"firmiana"` object) uses the sources below. **Solver sources of versions, in order:** (1) kit: the one version the kit has (lock says
`"kit"`); (2) a `"firmiana"."sources"` entry (any git URL; `file:` and local paths only for development, refused by `publish`);
(3) Elm's registry, for a name it lists; (4) git: `https://github.com/<author>/<name>`, versions = tags `X.Y.Z` or `vX.Y.Z` from
`git ls-remote --tags`, other tags ignored. Dependencies of a git version are read from `git show <commit>:firmiana.json` (else
`elm.json`) in the bare mirror, so no tree is extracted while solving. Applications pin exact versions; packages give ranges.

**Cache.** `FIRMIANA_HOME/<compiler>/git/<author>/<name>.git` (bare mirror) and `packages/<author>/<name>/<X.Y.Z>/` (the files of the
commit from `git ls-tree -r -z` and `git cat-file --batch`, not `git archive`, which applies `.gitattributes`; see §8).

**Tree hash** (the security boundary; `Firmiana.TreeHash`). Files: the entries of `git ls-tree -r -z --full-tree COMMIT` of mode
100644 or 100755 (modes not hashed); a submodule (160000) is left out; a symbolic link (120000) or any other mode refuses the tree.
Content: the blob's bytes as stored, no line end conversion, no attributes (eol, export-subst, export-ignore), no filters. Paths are
refused unless printable ASCII without `\ : * ? " < > |`, every part not empty, not `.` or `..`, not ending in a dot or a space, not
`.git` and not a Windows device name (CON PRN AUX NUL COM1-9 LPT1-9 CONIN$ CONOUT$, any extension, any case); no two paths (or a
path and a folder) equal apart from ASCII case; not a name the compiler writes at the root (`artifacts.dat`, `artifacts-firmiana.dat`,
`.firmiana-tree`). So every system writes the same files. Hash: SHA-256 over `PATH NUL SIZE NUL HEX LF` per file (SIZE decimal, HEX the
lowercase SHA-256 of the content), in bytewise order of PATH; written `sha256:` + 64 hex. The extracted folder hashes the same
(every regular file, except at its root the compiler's files above and `docs.json` when the tree had none).

**`firmiana.lock`** (JSON, written whole, sorted keys, one entry per package of the closure, test dependencies included):
```json
{ "lock-version": 1,
  "packages": {
    "elm/core":       { "version": "1.0.5", "source": "kit" },
    "elm/json":       { "version": "1.1.3", "source": "elm", "tree": "sha256:9c1e..." },
    "alice/matrix":   { "version": "2.1.0", "source": "git+https://github.com/alice/matrix",
                        "commit": "3f2a9c1e...40 hex", "tree": "sha256:5b07...", "c": "sha256:77aa..." } } }
```
`"c"` (only for packages with `c-ffi`) hashes the C sources and link settings alone; step 2 adds `"source": "index"`.

**Commands.**
- `install author/name`: solve, mirror, archive, hash, write `firmiana.json` and `firmiana.lock`. An existing lock entry is never changed;
  `install --update author/name` re-solves that package and accepts a new commit. Adding a package with C prints its C files,
  `pkg-config` names and flags and asks (`--yes`); so does an update whose `"c"` hash changes (new, see §4).
- `make`: needs no network when the lock is complete and the trees are cached. A missing tree is fetched and checked against
  the lock; a package with no lock entry gets one added (never changed); `--locked` refuses any lock change (for CI).
- `diff <ref> <ref>`, `diff <dir> <dir>`, `diff author/name 1.0.0 1.1.0` (from the mirror): build both interfaces, reuse `Deps.Diff`.
- `bump`: previous version = highest semver tag that is an ancestor of HEAD; rewrites `version`; no tag gives `1.0.0`.
- `publish` (stripped): the W7 §2 checks plus PUB-0; uploads nothing; prints the dependency line.
- `--offline` (install, make): mirrors and trees in the cache only; `NoOfflineSolution` text as today.

**Error texts.**
```
-- MOVED TAG --------------------------------------------------------------- firmiana.lock

The tag 2.1.0 of alice/matrix points at a different commit than when it was locked:

    locked:  3f2a9c1e  (firmiana.lock)
    now:     9b07d2aa  (https://github.com/alice/matrix)

A published version must never change, so I will not use it. If you trust the new
commit, run `fmn install --update alice/matrix`. Ask the author why the tag moved.
```
```
-- MISSING TAG ------------------------------------------------------------- firmiana.lock

firmiana.lock asks for alice/matrix 2.1.0, but https://github.com/alice/matrix has no
tag 2.1.0 or v2.1.0. Its version tags are: 2.0.0, 2.0.1, 2.2.0

If the tree is in your cache, `--offline` still builds. Otherwise pick another
version with `fmn install --update alice/matrix`.
```
A tree whose hash differs from the lock (cache damage, a proxy) is the same box with "tree" in place of "commit": the cached copy
is removed and fetched once more before the error.

## 3. Step 2: the static index `firmiana-lang/index`

**Layout.** `config.json` (`{"index-version":1, "archive": "https://github.com/firmiana-lang/index/releases/download/{author}.{name}/{version}.zip", "docs": "…/{version}.docs.json"}`);
`packages/<author lower case>/<name>.jsonl`; `names.txt` (every name, generated by CI after merge, never edited by a PR, for search
and step 3). `.` cannot occur in an author or a project name [S `Elm.Package`], so `author.name` is an unambiguous release tag.

**File format** (JSON Lines: one header line, then one line per version, append only; a PR touches one file, so PRs never conflict):
```
{"name":"alice/matrix","owner-id":1234567,"kind":"firmiana"}
{"v":"2.1.0","commit":"3f2a…","tree":"sha256:5b07…","zip":"sha256:e1d0…","size":48211,"licence":"BSD-3-Clause",
 "docs":"sha256:0c9f…","deps":{"elm/core":"1.0.0 <= v < 2.0.0"},"firmiana":"0.1.0 <= v < 0.2.0","c":null,"yanked":false}
```
`kind` is `firmiana` or `elm` (mirror). `deps` is the manifest's dependencies, so the solver never downloads a tree. `c` is null or
`{"hash":…, "pkg-config":[…], "libraries":[…]}`, shown by `install` before any download. `owner-id` is the GitHub numeric id
(see §4: a login can be renamed and taken by someone else; an id cannot).

**Client** (new module `Firmiana.Index`): base URL from `FIRMIANA_INDEX`, default `https://firmiana-lang.github.io/index/` (Pages serves
the repository; ETag and `max-age=600` [A]). Per package one GET of its `.jsonl` with `If-None-Match`; files and ETags cached in
`FIRMIANA_HOME/<compiler>/index/<host>/`. Fetched only when the solver needs that package (install, or make with a lock entry
missing); a complete lock means no index request. `--offline` uses the cached files. Archives: zip from the `archive` URL,
size checked against `size` before reading, `zip` hash checked on the bytes, tree hash checked after extraction to a temporary
directory, then renamed into `packages/`. A 404 or failed archive falls back to the git tag (`commit` and `tree` must match).
A name not in the index falls back to §2 git and is locked as git until `install --update`.

**Archives** live as release assets of `firmiana-lang/index`, one release per package (tag `author.name`), made by the post-merge job
from the author's tag (not by the author: one canonical zip, written once). Not Pages (1 GB site limit [A]); not the author's tags
alone (they move and disappear). For mirrored Elm packages the asset is made from Elm's own zip, after its SHA-1 check.

**Yanking.** A PR by the owner that changes only `"yanked"` on one line. The solver skips yanked versions unless the lock names them.
Nothing is deleted, except by the index maintainers on a legal demand (asset removed, line gets `"removed":true`, install says so).

**A deleted repository.** Published versions stay installable (assets are ours). No one can publish a new version: the tag check
fails, and a re-created account with the same login has another `owner-id`. The owner can move the package to a new name.

## 4. CI, ownership, C packages

**Two workflows** (the usual trap: never run package code with a write token). (1) `check`, on `pull_request`, read-only token, no
secrets; its result is an artifact. (2) `merge`, on `workflow_run` of `check`, base-branch code only: it re-reads the PR diff itself,
refuses any PR that touches more than one `packages/` file or anything else (so a PR cannot change the workflows), checks the
artifact, merges, builds the archive and docs assets, regenerates `names.txt`. Runner minutes on a public repository are free; the
cost is queue time. A `fmn` kit release is cached between runs.

| Check (in `check` unless said) | Minutes |
|---|---|
| shape: one file, header unchanged (or a new file), one appended line or one `yanked` change, schema, version greater than all | < 0.1 |
| owner: PR author's id = `owner-id` (user) or a public member of the owner organisation (API, read token) | < 0.1 |
| name: shape rules of `Elm.Package`; no case-insensitive clash; not `kind: elm`; reserved `elm`, `elm-explorations`, `firmiana-lang` | < 0.1 |
| tag: `git fetch --depth 1` of the tag from `github.com/<author>/<name>`; commit matches; tree hash matches; size cap 10 MB | 0.2 |
| licence: OSI SPDX id in the manifest and a LICENSE file in the tree | < 0.1 |
| PUB-0 and publish checks: `fmn publish --check` on the tree (docs comments, README, exposed modules) | 0.3 |
| build: `install` from the index, `make` of the exposed modules to JS and C, `docs.json`, docs hash matches | 1 to 3 |
| version step: `fmn diff` against the previous version's `docs.json` asset (no rebuild of the old one) | 0.2 |
| C (only with `c-ffi`): §4 refusals, then the C files compiled with `-fsyntax-only` and the allowlisted flags | 0.5 |
| `merge`: re-check the diff, merge, zip, two asset uploads, `names.txt` | 0.5 |

About 3 to 5 minutes per PR. **Ownership** is the PR author's numeric id (`github.event.pull_request.user.id`), never a login, plus
the tag in the owner's repository (only someone with push access can make it). Organisations: public membership is required (a
private member is invisible to a read token). **Claiming** a name is the first merged PR that creates its file; the header records
the id. A transfer is a PR by the current owner that changes the header's `owner-id`. **An Elm name is refused**: a file with
`kind: elm` exists for every mirrored name (the mirror runs first), and the shape check refuses a `firmiana` line in it.

**C packages (FFI-D8) without human review: my recommendation.** The `c-packages` opt-in is the right core, but it is per name:
a listed package that changes its C in a later version would arrive silently with `install --update`. So: (a) the index marks C
(`"c"` with its hash and link names) and the lock stores the C hash; an update that changes it asks again, as an addition does;
(b) CI refuses: flags outside the I3 allowlist, absolute or `..` paths, symlinks, any object or library file (`.o .a .so .dll
.dylib .lib`, ELF/PE/Mach-O magic), `pkg-config` names outside `[A-Za-z0-9_.+-]+`; (c) no human gate. Review cannot catch a
malicious C file anyway; the user's opt-in and the shown C diff are the protection, and the refusals keep the build itself safe.

## 5. The Elm mirror

A scheduled job (daily) in `firmiana-lang/index`, in Python from `elmdiff/fetch_corpus.py` (retries, endpoint fallback): it reads
`/all-packages/since/<n>` (`<n>` kept in `mirror-state.json`; the first run takes `/all-packages`), takes releases valid for 0.19
(`elm-version` range), downloads Elm's zip, checks Elm's SHA-1 (a mismatch is logged and the release is skipped, not guessed), and
commits `kind: elm` lines with `deps`, `licence`, the tree hash and the docs hash of Elm's `docs.json`. `owner-id` is null (Firmiana
lines are refused anyway). Archives as above. **Licences:** Elm requires an OSI SPDX id, and every OSI licence allows copying with
the notice; a release with no LICENSE file in its tree, or a non-OSI id, gets an index line with `"zip": null` (installed from
the author's tag through the fallback, never copied). **Kernel code:** a release with `src/Elm/Kernel/*.js` gets `"kernel": true`;
it installs (JS builds work, core packages replace some in C and WASM), and C builds refuse it as today. Releases already gone
from GitHub get no line. A name that the index already has as `firmiana` is skipped and reported. The backfill is one long run.

## 6. Slices, in order (lines are Haskell + self-hosted kernel; RC = must be in the release candidate)

| # | Slice | Lines | RC | Risks | Tests (local only) |
|---|---|---|---|---|---|
| R1 | I1: `Firmiana.TreeHash`, `Firmiana.Lock`, `Firmiana.GitSource` (ls-remote, mirror, `git archive`), exact versions, `make` from the lock, error texts | 550 + 150 | yes | git missing on Windows; pipe hang (WIN-D4P P5) | bare repos; `GIT_CONFIG_GLOBAL` with `url.file://…insteadOf https://github.com/`; moved tag, missing tag, offline, `v` tags, non-tag refs, symlink refusal, damaged cache |
| R2 | I2: `Firmiana.PkgSource` (kit, sources, Elm site, git) under `Deps.Solver` (two call sites) | 300 + 50 | yes | solver behaviour on `elm.json` projects must not change | ranges over tags; diamond; `elm.json` identity on the corpus (compat step) |
| R3 | `publish` stripped + `bump` and `diff` on git refs | 350 + 100 | yes | the `docs.json` of a Firmiana package | bare repo with tags; PUB-0 cases |
| R4 | `Firmiana.Index` client: sparse fetch, ETag cache, archive check, git fallback, `"source":"index"` | 450 + 80 | no | Pages cache delay (10 min) | `python3 -m http.server` on 127.0.0.1 serving a local index and assets; 304, 404 fallback, wrong hash, yanked, offline |
| R5 | `publish` prints the entry line and the PR link | 150 | no | entry drift from CI | compare with the checker's own line |
| R6 | index repository: `check` + `merge` workflows, checker in Python | 500 | no | the workflow_run trust split | checker run against bare repos and a stub API (JSON file of ids) |
| R7 | Elm mirror job + backfill | 300 | no | Elm site 500s; time of the backfill | against `corpus/pkgs-sample` through a local site |
| R8 | C refusals and the `"c"` hash prompt (with FFI-a3, I3) | 200 | no | — | FFI test packages in bare repos |

## 7. Open questions (recommendation first)

1. **Firmiana versions under an Elm name by its own owner** (decision 2 says "an Elm name stays its owner's"): refuse, and the owner
   picks a new name. Otherwise a Firmiana 2.0.0 collides with a later Elm 2.0.0 of the same name on Elm's site. Real problem.
2. **Index URL:** default Pages URL now, overridable by `FIRMIANA_INDEX`; buy a project domain before 1.0 and point it at Pages, so the
   default can leave GitHub without a client change.
3. **`elm.json` projects** keep Elm's site, and only Firmiana projects use the index (as W7): yes.
4. **Elm releases with no LICENSE file:** index line without a copy (`"zip": null`): yes.
5. **Organisation authors:** public membership required: yes (alternative: a `.firmiana-owners` file in the repository).
6. **C changes on update** ask again, by the `"c"` hash: yes (adds to FFI-D8).
7. **Mirror scope:** every release valid for 0.19, not only the latest (the solver needs older ones): yes.


## 8. R1 result (feat/reg-r1, bin/elmficREGR1, 18 Dec)

**Built.** `Firmiana.TreeHash` (§2 hash, path rules, folder hash), `Firmiana.GitSource` (ls-remote, bare mirror, fetch of one tag,
ls-tree + cat-file), `Firmiana.Lock`, `Firmiana.GitProblem` (the boxes), `Firmiana.GitPackages` (prepare for make, install), terminal
`GitCommands`; hooks in Make (`--offline`, `--locked`), Commands (`install author/name X.Y.Z`, `--update`, `--offline`), Exit,
Details/Solver (locked versions join the registry; offline solver). All translate with 0 UNMAPPED; the self-hosted compiler and
fmn.exe pass the same tests. Mirrors: `FIRMIANA_HOME/<v>/git/<author>/<name>.git` under a file lock (`git/lock`); trees in
`packages/…/X.Y.Z/` with a `.firmiana-tree` mark (commit, tree, docs). Every git process reads and writes files (stdin a file or
the null device, stdout and stderr temp files read after exit), `GIT_TERMINAL_PROMPT=0`, `--end-of-options` before URLs and ids.

**Rules as built.** A plain `elm.json` project takes the old Install/Make path unchanged (byte-equal to elmficINTEG21); a version,
`--offline` or `--locked` there gives NOT A FIRMIANA PROJECT. A name in Elm's registry uses Elm's flow (a version for it: refused).
`make` checks a locked tree's hash on every run; git is asked only when the cache lacks the tree: then the tag must still exist
(MISSING TAG) and point at the locked commit (MOVED TAG), and the extracted tree must hash as locked (CHANGED TREE, after one
removal and refetch). `--offline` uses the mirror's commit, never the network. `install --update` is the only way to take a moved
tag. `firmiana.lock` values are validated (`git+https://` source without spaces or control characters, 40/64 hex commit,
`sha256:`+64 hex tree) before any reaches git: else BAD FIRMIANA.LOCK.

**Differences from §2 (to R2):** the lock holds git packages only (no `kit`/`elm` entries, no `"c"`); no `"sources"` table; no
transitive git dependencies; no git package inside a package outline (GIT PACKAGE IN A PACKAGE); `firmiana.json`-only packages
refused (the tree needs a root `elm.json`); ranges not accepted.

**Tests.** gitpkgcmds.py (local bare repositories through `insteadOf`): 33 checks Haskell, 96 with the self-hosted twin, winsmoke
part gitpkg 89 under Wine (git.exe a stand-in running Linux git): the same locks, so the same tree hashes, CRLF and
`.gitattributes` ignored, symlink, case clash and `aux.txt` refused. Gates: gitpkgcmds 33, publishcmds 34, dx0 36, winself 255, t5, fixedpoint (3 stages equal; its e1smoke runs pkgcmds and gitpkg) all 0 failed.

**Not checked.** Real GitHub over https (auth prompts, rate limits); real git for Windows; a symlink planted in the cache
(`hashFolder` follows it; the content must still hash as locked); a name later published on Elm's site at the same version shares
the cache folder (Q1).

**R1b (fix/reg-r1b, the review's blockers).** `Firmiana.GitPolicy`: git never supplies the authors `elm` and `elm-explorations`, a name
of Elm's registry or of the kit (compared without ASCII case), and with no cached registry nothing under `--offline`. A lock entry's
source is exactly `git+https://github.com/AUTHOR/NAME` of its own name (BAD FIRMIANA.LOCK). The whole lock is checked before the cache
or a mirror is touched. Mirrors: `FIRMIANA_HOME/<v>/git/url/<SHA-256 of the URL>.git`. A symbolic link anywhere in a cached tree makes
it be taken again (lstat). Every git call: `GIT_TERMINAL_PROMPT=0`, `GCM_INTERACTIVE=never`, `-c credential.interactive=never`.
`--offline` also guards the package download. Left for R2: the cache by tree hash, `--update` asking.
