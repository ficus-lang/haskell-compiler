# WIN-D4p: `publish` in the self-hosted compiler (design, 2026-12-17; no code)

From integ/dec19 f24dfb0f. Read: `terminal/src/Publish.hs` (536 lines), `builder/src/Http.hs` and its twin `firmiana-tools/t5/kernel/Builder/Http.fmn`,
`t5_http.c` (libcurl) and `t5_win_http.c` (WinHTTP), `Deps/Website.hs`, `SelfMain.hs`, the t5 report of the D4b-3 build, and the decisions file
(28 Nov: "`publish` stripped" proposed; section 7: the registry is OPEN).

## 1. What `fmn publish` does today (Haskell compiler)

Elm 0.19.3's code, unchanged. In order, each step a line on the terminal:

1. `Registry.latest`: POST `https://package.elm-lang.org/all-packages/since/N` (as `install`). An application stops here.
2. Checks of elm.json: exposed modules not empty, a summary that is not the default one.
3. README.md exists and has at least 300 bytes; LICENSE exists.
4. **Docs build:** `Build.fromExposed ... Build.keepDocs` on the project (the documentation of every exposed module, with Elm's doc checks).
5. **Version:** a new package must be 1.0.0; otherwise the version must be one of `Bump.getPossibilities`, not published yet, and equal to
   what `Diff.diff` of the old docs (GET `.../packages/AUTHOR/NAME/OLD/docs.json`) and the new docs gives.
6. **git:** `findExecutable "git"`, then `git show --name-only VERSION --` (the tag exists locally), with stdin, stdout and stderr as pipes.
7. **Tag on GitHub:** GET `https://api.github.com/repos/AUTHOR/NAME/git/refs/tags/VERSION`, `Accept: application/json`; the commit hash
   from `object.sha`.
8. `git diff-index --quiet HASH --`: no local change since that commit.
9. **Zip:** GET `https://github.com/AUTHOR/NAME/zipball/VERSION/`, its SHA-1, unpacked into `elm-stuff/.../prepublish`, and built again
   (step 4 on the downloaded code).
10. **Register:** multipart POST to `https://package.elm-lang.org/register?name=..&version=..&commit-hash=..` with four parts: `elm.json`
    and `README.md` (files), `docs.json` (Docs.encode, compact), `github-hash` (the zip's SHA-1). `Success!`.

**The server is Elm's.** `Deps.Website.domain` is `https://package.elm-lang.org`, the only one; `User-Agent: elm/0.19.3`. There is no Firmiana site.
**Today a Firmiana package would go to Elm's site:** nothing in steps 1 to 10 asks whether the package has `.fmn` modules, a `"firmiana"` object in
elm.json, `Vector`, sized integers, `extern` or overlay modules; the docs build accepts them because our compiler does. What the site then does
with it is not known (not tried, and must not be: an upload is public and permanent). If it registers it, Elm users get a package that
Elm cannot compile, under the author's GitHub name. This is the main finding of this note: see decision P1.

**A latent defect inherited from Elm:** step 6 and 8 make pipes for git's output and never read them. `git show --name-only` of a tag whose
commit touches many files (more than about 64 KB of names) fills the pipe and both processes wait for ever. The fix (output to the null
device) is free in S1.

## 2. What the self-hosted compiler lacks, step by step

t5 translates all of Publish.hs but 5 names (the D4b report): `CreatePipe` 3 times (step 6, 8), `withFile` and `hFileSize` (step 3).
Everything else is already there and in use by other commands:

| Step | Needs | In the self-hosted compiler | Lines to write |
|---|---|---|---|
| 1, 5 (old docs), 7, 9 | GET and empty POST over HTTPS, zip, SHA-1 | Builder/Http.fmn over t5_http.c: `install`, `diff` use it | 0 |
| 3 | size of README.md | `withFile`/`hFileSize` UNMAPPED | 3 (`BS.length <$> BS.readFile`, in Publish.hs; both compilers) |
| 4, 9 | docs build | `Build.fromExposed keepDocs`, translated (`diff` of a local package) | 0 |
| 5 | the version diff | Deps.Diff, Deps.Bump, translated (`diff`, `bump`) | 0 |
| 6, 8 | git processes | `CreatePipe` UNMAPPED | 40: a new module `PublishGit` (Haskell, output to the null device) + twin `Terminal/PublishGit.fmn` (30) over Kernel.IO's UseHandle; Publish.hs loses its `Git` |
| 10 | multipart POST | `upload` refuses: "This build of the compiler cannot publish packages." `t5_http_once` sends no body | 130: the body in Builder/Http.fmn (boundary, parts, file reads: 60), a body argument through `t5_http_fetch`/`t5_http_once` (10), libcurl `CURLOPT_POSTFIELDS` + Content-Type (20), WinHTTP request data (25), the redirect rule for POST (15) |
| command | `publish` in SelfMain | not listed; `selfOutro` names it | 45: move the command from Main.hs to Commands.hs (as `reactor`), SelfMain, selfOutro without the sentence |

About 220 lines of code, most of it in the upload. The multipart body should be made in Firmiana, not in C: the parts and their order are then
one text that both transports send. http-client's form (`formDataBody`) has a random boundary and a Content-Type per file part from the file's
extension; the test compares the bodies with the boundary taken out, so the two compilers send the same parts byte for byte.

## 3. Windows

- **git.exe:** `findExecutable "git"` is `t5_win_which` (WIN-D3): only absolute folders of PATH, `.exe` added, never the current folder or the
  program's own folder. Git for Windows puts `C:\Program Files\Git\cmd` (git.exe) on PATH; a `git.cmd` or `git.bat` alone is not found (as GHC's
  `findExecutable`, which also wants `.exe`). Without git: PublishNoGit, the same report.
- **Null device:** `NUL` instead of `/dev/null` (one `if onWindows` in the twin); arguments are quoted by Kernel.IO's `joinArguments` (WIN-D3).
- **Upload:** WinHTTP takes the body in `WinHttpSendRequest` (today `WINHTTP_NO_REQUEST_DATA`); a body over a few MB would need
  `WinHttpWriteData`: docs.json of a large package is about 1 MB, so one call does.
- **Text:** the marks are already `+ X -` on Windows (`isWindows`); git's line ends do not matter (only exit codes are read).
- Proxies and certificates as `install` (WinHTTP's own: WIN-D2).

## 4. Slices

| Slice | What | Lines | Risk |
|---|---|---|---|
| P0 | A guard in both compilers (decision P1): refuse to send a Firmiana package to package.elm-lang.org | 40 | low; which marks make a package "Firmiana" (P2) |
| P1 | `PublishGit` + twin, README size; both compilers | 50 | low; changes the Haskell compiler's git calls (null device, not pipes) |
| P2 | Upload: multipart in Builder/Http.fmn, body through t5_http.c (libcurl) | 100 | medium: exact form (boundary, part headers) the site accepts; only a local server checks it |
| P3 | `publish` in SelfMain; Commands.hs; texts | 45 | low |
| P4 | WinHTTP body; under Wine in winsmoke | 30 + test | medium (WinHTTP under Wine is not real Windows) |
| P5 | Test `publishcmds.py`, a part of e1smoke (fixedpoint) | 350 Python | see below |

**Tests without a real upload:** pkgcmds.py's `winnet.Site` already answers for package.elm-lang.org and github.com through a local proxy
(Haskell TLS through SYSTEM_CERTIFICATE_PATH, libcurl through a preloaded CURLOPT_CAINFO). Extend it with `api.github.com` (the tag ref),
`github.com/.../zipball/V/` (a zip made from a local git repository), and a POST `/register` that stores the four parts. Then both compilers
publish the same made-up packages (`test/shapes` 1.0.0, a minor and a major bump, a wrong bump, no tag, a local change, short README, no
LICENSE, no git on PATH, a site that answers 500), and the test compares exit code, text, what the site was asked, and the parts received
(boundary removed). A git repository with a commit of 70 KB of file names checks the pipe defect. The D4b-2 server is not needed (the
proxy is Python). Every run without the proxy must fail closed: the test sets `https_proxy` and checks that the site saw every request.

## 5. Decisions for the user

- **P1. May a Firmiana package go to Elm's site?** Recommendation: **no**. Before the upload (and before step 1), both compilers refuse a package
  that is Firmiana (P2) with a report that says why and that a Firmiana registry is not there yet. An Elm-only package (only `.elm`, nothing of
  Firmiana) may still go, as Elm 0.19.3 sends it: this keeps "an Elm project stays an Elm project".
- **P2. What makes a package Firmiana?** Recommendation: any `.fmn` module in source, a `"firmiana"` object in elm.json, or a module that imports
  an overlay that only Firmiana has (Vector, sized integers, Iter), or `extern` declarations; the docs build knows the modules, so it is checked after step 4.
- **P3. Is `publish` needed in the first release?** Recommendation: **no** for the self-hosted compiler: keep it out (it names `publish` as
  missing, as now) until the registry (decisions section 7, OPEN) is decided; do P0 now in the Haskell compiler, since that one can upload today.
  If Elm-only publishing must work from the self-hosted compiler too, P1 to P3 are about 200 lines and one session.
- **P4. Where does a Firmiana package go later?** Not for this note: it waits on the registry decision. The design above keeps the site one
  constant (`Deps.Website.domain`), so a second site is a change of that module and of `register`'s route, not of the slices.
- **P5. Fix the pipe defect in the Haskell compiler now?** Recommendation: yes, with P1 (output to the null device); text and exit codes stay.

## Not checked

What package.elm-lang.org does with a Firmiana package (deliberately not tried); the exact multipart form that the site accepts (read from
http-client's code only); `publish` on real Windows; GitHub's API rate limit without a token (60 requests an hour; publish makes one).

## PUB-0 result (branch `fix/pub0` from integ/dec20; Haskell compiler; P0 and the Haskell side of P1)

- `PublishGuard` runs before the first request: `firmiana.json`, a `"firmiana"` object, a `.fmn` file under `src`, an import of a module of the
  overlay (the list is `Firmiana.JsOverlay.jsOverlays`), an `extern` declaration. Report FIRMIANA PACKAGE names the file; exit 1; nothing sent.
- Not Firmiana: a name that the package or an installed direct dependency has. With a direct dependency that is not in the package cache,
  imports are not judged (a Firmiana import then fails in the docs build: a package sees no overlay). Applications report as before.
- `PublishGit`: git's stdin, stdout, stderr are the null device. A commit naming 94 KB of files: before, no answer in 60 s; now past it.
- Test `firmiana-tests/t5/publishcmds.py` (34 checks, gate step `publishcmds`, no upload). No twin: the self-hosted compiler has no `publish`.
- Not checked: Windows (`NUL`), a real upload.
- **Release note:** `fmn publish` refuses a Firmiana package (Elm's package site takes Elm code only) and no longer hangs on a large tagged commit.
