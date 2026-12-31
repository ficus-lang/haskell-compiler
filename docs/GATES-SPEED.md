# GATES-speed: faster gate runs, several runs on one machine

Branch feat/gates-speed (from ficus 27699268). Gate infrastructure only: no compiler change, no step command or expected
count of `firmiana-tests/gates.sh` changed.

## 1. Where the time goes

Wall time per step, the median over the nq summaries in `nq/done/` up to 2026-11-30 (a full run lists every step,
8 of them; a targeted run lists a few). Peak memory: the RSS sum of all processes of the step, sampled once a second by
`GATES_MEMLOG` (gatelock.sh) in this branch's test runs; "-" = not measured here.

| rank | step | full run (s) | share | targeted run (s) | peak RSS (MB) | what dominates |
|---:|---|---:|---:|---:|---:|---|
| 1 | rcfaults | 1723 | 27.1% | - | 2814 (-j 4) | ~2400 compiler runs, one after the other |
| 2 | typed | 675 | 10.6% | 669 | - | compiler only (two runs per corpus project) |
| 3 | elmdiff | 553 | 8.7% | - | - | compiler only (elm0193 and Firmiana on the corpus) |
| 4 | attach | 512 | 8.1% | 525 | 1242 | C builds: gcc + clang -O2 + ASan, ~75% of a case |
| 5 | e1p-identity | 294 | 4.6% | 298 | - | compiler only (text comparison) |
| 6 | lib-rcsan | 291 | 4.6% | 294 | - | compiler + ASan builds (workspace tests/lib) |
| 7 | ex-rcsan | 276 | 4.3% | 254 | 1876 | C builds under ASan |
| 8 | rcfaults-big | 225 | 3.5% | - | 4133 (-j 4) | compiler runs, serial |
| 9 | ex-dropall | 161 | 2.5% | 164 | 1876 | C builds |
| 10 | examples | 157 | 2.5% | 158 | 1685 | C builds |
| 11 | jsc-resolve | 143 | 2.2% | 136 | - | compiler |
| 12 | attach-wasm | - | - | 140 | 3325 | wasi-sdk clang (~2 s per program) |
| 13 | a3b-identity | 139 | 2.2% | 142 | - | compiler |
| 14 | t1a | 137 | 2.2% | 137 | - | |
| 15 | types | 132 | 2.1% | 137 | - | compiler; flaky under load |
| 16 | jsc-identity | 103 | 1.6% | 103 | - | |
| 17 | suite | 100 | 1.6% | 98 | - | |
| 18 | jsc | 87 | 1.4% | 120 | - | |
| | everything else (24 steps) | ~740 | 11.6% | | | each under 90 s |

A full run is ~6360 s of steps (sum of medians). Peak memory was measured only for the steps this branch changes; all
are far under the 8 GB margin, so the heavy list (section 3) follows the known ASan, corpus and load-sensitive steps. One attach case, measured: compiler 0.8 s for C (+0.8 s --rc), gcc -O2
0.9 s, clang -O2 1.1 s, gcc ASan 3.3 s, runs ~0.02 s.

## 2. Result cache (`firmiana-tests/gatecache.py`, `gatecache.sh`)

The harness compiles a case with the Firmiana compiler as before; before the C compile and the run it asks the cache. Key
(sha256) of one check: the generated output (C, JS, or the C the wasm target links), every file it includes with `"..."`
(resolved like the compiler: own directory, then -I), the harness file, the expected output (and the expected.tsv row), the
build flags, the mode (--rc, --san, FMN_DROP_ALL, wasm), and each tool used as "absolute path: first line of --version"
(gcc, clang, node, the wasi-sdk clang, wasmtime). Only passes are stored; a hit skips the C compile and the run.

- Store: `$W/results/gatecache/` (outside the repository; `GATECACHE_DIR` moves it). `GATES_NOCACHE=1` turns it off.
  `firmiana-tests/gatecache.sh stats | clear | versions TOOL...`.
- Never cached: a case whose `.elm`/`.fmn` sources use `Time.now/every/here`, `Random.generate/independentSeed`,
  `Process.sleep`, `Clock.*` or animation frames, and a case.json with `"nocache"` or `"flaky"`.
- Users, by the ranking (the top steps that build C after the compiler): `attach` (three keyed parts per RUN case: the node
  run, gcc+clang -O2 build and run, --rc ASan build and run; a case counts as cached when every part it ran was a hit),
  `attach-wasm`, `examples`, `ex-dropall`, `ex-rcsan` (one key per C compiler; a hit prints the stored `ok` line, so
  `grep -c "^ok"` is unchanged).
- attach-wasm: the compiler runs `$WASI_SDK_PATH/bin/clang` itself, so the harness points WASI_SDK_PATH at a shim SDK
  (`results/gatecache/shim-*`: the real VERSION, a link to the real `share/`, and `bin/clang` = `gatecache.py wasi-clang`).
  With the harness part of the key in GATECACHE_EXTRA the shim keys the link; a hit writes an empty output and
  `x.wasm.gatehit` (the harness skips wasmtime), a miss runs the real clang and writes `x.wasm.gatekey` (stored after a pass).
  An FFI shim object (`-c`) and any call without GATECACHE_EXTRA go straight to the real clang.
- Summary lines: unchanged text and counts, with ` (N cached)` appended (attach, attach-wasm); the examples steps print a
  count, so they end their output with `gatecache: H of R C builds and runs passed by the cache (H cached)`.
- Not used by the compiler-only steps (rcfaults, typed, elmdiff, e1p-identity, a3b-identity, jsc-resolve): nothing after
  the compile to skip. ffi and io (~25 s each) are left for later.

## 3. Locks by resource (`firmiana-tests/gatelock.sh`)

`gates.sh` sources gatelock.sh (two lines changed: the lock lines and `step()`); each step takes a lock for itself when it
starts and gives it back when the next starts. The steps of one run stay in order; the parallelism is between runs.

- Exclusive (`flock -x`) for the heavy steps (`GATES_HEAVY`, default `elmdiff typed lib-rcsan ex-rcsan rcgate-san stringdiff
  suite types`: the ASan sweeps, the corpus runs, and `types`, which flakes under load), then waits for 8 GB available.
- Shared (`flock -s`) for the rest: one of 4 slot files (`GATES_SLOTS`), and only while MemAvailable >= 8 GB
  (`GATES_MINFREE_GB`).
- No starvation: a heavy step that waits writes `ficcus-gates.d/writers/PID`; no new shared holder starts while a live one
  exists. A shared step that finds an exclusive holder waits in the kernel (`flock -w 30 -s`), so it is not passed over
  by the blocking `flock` of older scripts.
- Compatibility: the lock file is the old `${CLAUDE_CODE_TMPDIR:-/tmp}/ficcus-gates.lock`, so an older gates.sh, an old
  nq/run.sh or a session's check script that takes it with `flock` is an exclusive holder here too. When the gate shell
  already has that file open from its parent (the old nq/run.sh runs this gates.sh under its whole-run lock), the step
  locks are skipped (`--- gatelock: under the whole-run lock of the parent`).
- Log lines (never `=== name HH:MM:SS`): the C compilers at the start (`--- cc gcc: /usr/bin/gcc: gcc (GCC) ...`), every
  wait, and `--- gatelock: end STEP HH:MM:SS` (nq takes the step's time up to it, not up to the next step's start).
- nq/run.sh: up to `NQ_JOBS` (default 3 since GATES-speed2; 2 before) jobs at once; a job is claimed by moving it to `running/`; `build` takes a
  shared lock, `run:FILE` an exclusive one; a worktree whose gates.sh does not use gatelock.sh runs its whole job
  exclusive, as before. `--until` and stale skipping are unchanged.
- GATES_MEMLOG=FILE samples the RSS sum of the run's processes once a second (the peaks of section 1).

## 4. rcfaults in parallel

`rccheck_faults.py -j J` (default `$RCFAULTS_JOBS`, else 4; the gates.sh command is unchanged) compiles the next J site
numbers at once, each in its own copy of the project and of ELM_HOME, and takes the results in site order, dropping the
batch past the last site; the sample draws its random numbers in the same order. Output byte-identical to -j 1 (checked
on fib, acc, e1p/H1Helper and on vec, reuse with --sample 0.05). Finding: the compiler holds a lock in ELM_HOME, so with
one home four compiles took 1.9 s against 2.6 s serial; with a reflink copy each, 0.9 s. Every other `-j` harness that
shares one home (attach -j 2, typed --jobs 2, ...) is limited the same way: a candidate for later.

### 4a. One ELM_HOME per worker in every parallel harness (`firmiana-tests/workerhome.py`)

`workerhome.Homes(home)` gives each worker thread a reflink copy of the harness's home the first time it asks
(`wh.wrap(fn)` swaps the home argument; `WORKERHOME=0` turns it off). Used by attach, attach-wasm, jsc, jsc-resolve,
attach_js, sized-fuzz and typed. ffi and io already make a home per case; their `elm-same` cases (and io's elm0193
build) now give elm0193 a home of its own instead of the one the Firmiana compiler just wrote 0.19.3 artifacts into, the
likely cause of the one ffi-elm-module flake under nq (its text was not in the log; not reproduced). Measured: 40 attach
cases, -j 4, no cache: 33 s with one home, 16 s with one per worker.

## 5. Verdicts against the expected counts (`firmiana-tests/gateverdict.py`)

nq/run.sh calls `firmiana-tests/gateverdict.py` (of the worktree, else of its own repository; the old awk when neither has it).
A step passes only when

1. no line matches FAILRE (as before), and `runtime` prints 0 first;
2. no argparse error line (`usage: ...`, `prog: error: ...`) and no `--- exit status N (script.py)` line: gatelock.sh sets
   an ERR trap (`set -E`, so also in the steps' subshells) that logs it for a Python command that exits non-zero;
3. the counts of the step's `expected: ...` comment are in its output (`gateverdict.py --explain --gates gates.sh` lists
   the parsed form of every step). Matching rules are in the module header (literal, "N word" pairs with an optional
   plural s, a bare `grep -c` count, the sum or the values of a printed `{'PASS': n}` dict, `no X`, `xK`).

A line of nq/expected.txt is exempt from 1 and 2 and stands for the expected result of 3 (new: the by-design exit status 1
of e1p-identity and typed). `<step>: SKIP` stands for every count. FAILRE only (no checkable expected form): stringdiff,
rcgate-san, summary (no expected text), elmdiff (its counts are printed by the summary step), wasm-bench (report only).

Run over the 50 nq logs of nq/done with today's gates.sh, it fails what the old check passed: `wasm-ports` with
`run.py: error: argument --elm-home: expected one argument` (w2-targeted, w2-targeted2: the case that started this),
`suite` with `wasm-ld: error` (a wasm clang first in PATH: w1-targeted, firmiana-full), `types` with `missing .../tools/safe`
(dx0-full), `e1p_identity: 212 failures` and `t1a: 1 failures` (r1-full, dx0-full: before "failures" was in FAILRE), and
the count drift of older logs against today's comments. Stale comments today: ffi says 46 cases (58 run), attach-wasm 258
(259 since JS-c1); with this check those steps fail until the counts are updated (not done here: no expected count is
touched on this branch).

## 6. Test results

All runs: binary bin/elmficGS1 (ficus 27699268), private nq queues, native clang first in PATH, WASI_SDK_PATH set, the
machine shared with the main nq (old run.sh) and other sessions. "Step time" is the sum of the steps' own times (start
to `--- gatelock: end`); wall time includes the waits for the gate lock behind the main nq's exclusive jobs.

| targeted run (attach attach-wasm examples ex-dropall ex-rcsan rcfaults rcfaults-big summary) | step time | wall |
|---|---:|---:|
| before (nq medians of these steps, serial rcfaults) | ~3190 s | |
| run 1, empty cache | 1733 s | 4829 s |
| run 2, same binary (cached) | 1540 s | 7377 s |

| step | run 1 | run 2 | cached in run 2 | GATES_NOCACHE=1 run |
|---|---:|---:|---|---|
| attach | 554 s | 450 s | 259 of 259 RUN cases | 405 cases, 0 differ (0 cached) |
| attach-wasm | 154 s | 131 s | 259 of 259 | 259 programs, 259 same (0 cached) |
| examples | 133 s | 118 s | every C build and run | 298 ok |
| ex-dropall | 129 s | 118 s | every C build and run | 298 ok |
| ex-rcsan | 131 s | 120 s | every C build and run | 298 ok |
| rcfaults | 555 s | 519 s | (not cached) 2403 mutations, 0 missed | |
| rcfaults-big | 77 s | 84 s | (not cached) 0 missed | |

Same summary counts in all three runs. attach-wasm is reported fail by gateverdict in every run: its comment says 258
programs, 259 run since JS-c1 (stale count, section 5).

The cache saves less than its share suggested: with the C builds skipped, the three compiler runs of an attach case are
what is left, and the workers of attach (-j 2) and attach-wasm (-j 4) share one ELM_HOME, whose lock serializes them
(section 4). A home per worker, as in rcfaults, is the next step for both.

Forced miss: `runtime/fmn_json.h` got one comment line, a test binary was built from it (reverted afterwards), and
`examples.py --only <the 54 RUN programs>` ran on the warm cache with GATECACHE_TRACE: 100 hits, 6 misses = jsondeep,
jsondeep1m, indirectjson x gcc, clang, exactly the programs whose generated C contains the line (each compiled and
checked); they reran and passed. (`rand` uses host randomness: never cached.) The runtime is embedded in the generated C,
so a runtime change reaches the key through the C text; quoted includes count too (FFI shims, -I files).

NQ_JOBS=2 (default 2): two jobs (derive p1 dx0 jsid) in one private queue, started 13:50:52 and 13:50:54, ran every step
at the same times (derive 13:52:15-13:52:44, p1 -13:53:14, dx0 -13:53:31, jsid), next to run 2's attach (three shared
holders); 192 s and 189 s. Both pass but dx0: `--output=x.c equal to elmficR1`, which fails on ficus head too (the
runtime text changed since R1; DX0_REF in gates.sh is still elmficR1).

Locks: a scripted test with a private lock directory (one shared step, then a heavy one, then six shared): the heavy
step waited only for the running shared step, no shared step started while it waited, at most 4 shared ran at once;
under a parent holding the old lock the step locks are skipped. `firmiana-tests/gateverdict_test.sh`: 10 checks
(steps with broken arguments, wrong count, missing result line, exit status 1 also in a subshell, an exempt status).

## 7. Not done / risks

- Mixed period: the main nq still runs the old run.sh, which holds the gate lock exclusively for a whole job, and
  `flock` wakes waiters in no fixed order, so a shared step of a new-style run waited up to 71 minutes behind a stream
  of such jobs. Ends when this run.sh replaces the main one (its jobs lock per step).
- Two jobs with the same NAME in one queue share a log file (a leftover runner of a killed test wrote a summary from
  the other's log). submit.sh refuses a pending duplicate only.
- Stale expected counts that now fail under section 5: ffi (46 in the comment, 58 run), attach-wasm (258, 259 run).
- dx0's `.c equal to elmficR1` fails on ficus head (DX0_REF stale); fixed by section 8 (the merge base reference).
- Not cached: ffi, io, jsc, lib-rcsan (ranked lower); the compiler-only steps cannot be.
- The clang on PATH of these runs is swiftly's clang 17 (now visible through gl_info); the harnesses call `clang` by name.

## 8. GATES-speed2: identity against the merge base, affected steps, job replacement

**Identity reference** (`firmiana-tests/idref.py`, `identity_expect.py`, `identity-expect.txt`). a3b-identity, t1a (identity part)
and dx0 (HTML, hello output, `--output=x.c`) compare against a build of the merge base of HEAD with firmiana, not a fixed binary.
idref.py builds it once per merge base in a private worktree `results/gatecache/refs/src` (detached, checked out at each base,
so builds are incremental; the first one seeds its dist-newstyle with a reflink copy) and keeps the binary at
`results/gatecache/refs/<commit>/fmn`; gates.sh resolves it once, before the first step, under the exclusive lock (only when an
identity step is in the run). No merge base or a failed build: each step keeps its fixed reference (ID_REF, elmficR0,
elmficR1; A3B_REF, T1A_REF, DX0_REF still override) and prints `idref: fixed reference NAME used (...)`.
A branch lists its intended differences in `firmiana-tests/identity-expect.txt` (`PROGRAM MODE REASON`, shell patterns): listed
differences print as `listed ...` and do not count. The file should be emptied on firmiana after a merge (two branches' lists
would otherwise accumulate).

**Affected steps** (`firmiana-tests/affected.map`, `affected.py`). `gates.sh --affected [BASE]` runs only the steps that the files
changed since BASE (default the merge base with firmiana; uncommitted and untracked files included) can affect; `gates.sh --steps
"a b"` runs the steps named; both run a subset script of gates.sh (as nq does). The map: `PATTERN... : STEP...`, first match
wins, `@group`s, `*` all, `-name` removes; an unmapped file gives every step; a change under runtime/ or to the runner always
includes effects-e2/e3; step names gates.sh lacks are ignored. `nq/submit.sh ... affected` expands to the list at submit time.
`affected.py explain` shows the line each changed file takes.

**Job replacement.** submit.sh moves a pending job of the same branch (same worktree when detached), whatever its name, to
`nq/replaced/` and says so; a pending job of another branch with the same NAME is still refused, checked before anything moves.

**Tests (2026-11-30).**
- Reference: the first build of merge base 27699268 took 23 s (seeded); a3b-identity of elmficGS1 (same source) against it:
  100 compiles compared, 0 differ.
- Deliberate difference: a test branch (from this branch) adds one comment line to runtime/fmn_ports.h. a3b-identity against
  its merge base build: nothing listed: 4 differ (E2Ports, E2PortsIn, both modes), exit 1; `E2Ports* *` listed: 0 differ
  (4 listed), exit 0; `E2Ports* --rc` only: 2 differ (2 listed), exit 1. dx0 with REF=elmficIB5 (hello.c differs): 1 failed;
  with `hello c` listed: 0 failed, `(listed: ...)`. dx0 against the merge base: 27 checks, 0 failed (it failed against
  elmficR1); t1a identity: 66 C texts identical, 0 differ.
- Affected: runtime/fmn_json.h: 36 steps (all but jsid, jsc-identity, elmdiff, types, wasm-bench, suite) + summary;
  runtime/fmn_vector.js: attach io dx0 jsc jsc-resolve effects-e2 effects-e3 t1a summary; compiler/src/Firmiana/JsVector.hs:
  those plus listamb elmmode jsid jsc-identity elmdiff; docs only: none (`gates.sh --affected` prints `steps: none`, exit 0).
- Replacement: a resubmit under another name replaced the pending job; a NAME pending for another branch was refused and
  the same-branch job was left in place.
- NQ_JOBS=3: three jobs (derive p1 dx0 jsid ffi io, elmficGS1) in one private queue, all started 20:52 and waited behind the
  main queue's whole-run lock until 21:53; then each step ran in all three at once (derive, ffi, io headers at the same
  second) with equal times (derive 21 s, p1 29 s, dx0 17-18 s, jsid 32 s, ffi 38-39 s, io 15 s). Peak RSS per step (all
  descendants): ffi 1.7-1.8 GB, io 1.7 GB; three ffi together about 5.2 GB, inside the 8 GB available check, which stays.
  ffi "failed" in all three only by the stale comment (`expected 'ffi: 46 cases' not found`; ran 58 cases, 0 failed), fixed at
  the sync. The free-memory sampler of this test recorded nothing (its start value was too low); the per-step RSS log did.
  Default now 3.

### 8a. Sync with ficus 58c70e0f (DOM-a merged), 2026-12-01

- e1p-identity: part 1 (split off against the reference) uses the merge base build and identity-expect.txt, as a3b-identity, t1a
  and dx0 do. Parts 2 and 3 no longer use a reference: they compare the binary under test with itself run with
  FIRMIANA_NO_LEAFSPLIT=1, same --rc/--no-rc flags (part 2: --no-rc byte identical; part 3: --rc, every differing function has a
  split in FIRMIANA_SPLIT_STATS). Against the pinned elmficG70a, parts 2 and 3 had failed on every program (prelude drift), so the
  gate's purpose was lost; the merge base would also have the split. Local run: all ok. The nq/expected.txt exemptions are gone.
- examples, ex-dropall, ex-rcsan: the golden indirectbytes.mono was stale on ficus since WEB-misc (9b5fe120) moved
  overlay/FmnOverlayBytes.elm by two lines (25 lines, line numbers only); regenerated. The steps now print DIFF lines as well as
  FAIL lines, so the log names the cause.
- gatecache.py clear and stats leave refs/ (the merge base builds) alone.
- Expected comments checked against the run (ffi 80 cases, io 17, webmisc 8, dx0 28 checks, attach 406, attach-wasm 260,
  wasm-ports 183, dom 16, jsc 190/188/2, jsvec-ports 141).
- 27 steps (the touched ones plus e1p-identity, effects-e2, effects-e3), private queue, elmficGS2: cold (cache cleared,
  refs kept) 3651 s with the stale golden failing 3 steps; cached, after the fix, 3256 s, all pass. Most of the time is in
  steps the cache does not cover (rcfaults 519 s, typed 499 s, e1p-identity 305 s); attach went 414 s -> 283 s, examples
  158 s -> 117 s, ex-rcsan 275 s -> 120 s.

## 9. GATES-speed3

Targeted jobs were long because any change to a compiler `.hs` file (or a module added to `elm.cabal`) took all 46 steps, with
the exclusive heavy ones (elmdiff 15 min, typed, types, suite, lib-rcsan, stringdiff, ex-rcsan, rcgate-san) waiting on each
other (w4b-sync: 264 min wall for 106 min of steps). Scripts and the map only; no compiler change.

- `affected.map`: `compiler/src/Firmiana/Mono/**`, `terminal/src/Wasm.hs`, `terminal/src/WasmReactor.hs` take `@c` (every step but
  jsid, jsc-identity, elmdiff, types, wasm-bench, suite). Mono modules that C and JavaScript both read (Io, FileSystem,
  Concurrent, Sized, Overlay) and `overlay/**` take `@shared` (`@c` plus the JavaScript steps, still no elmdiff, types, suite).
  Embed, Facts, Class, Ir, ManagerOrder (builder, Type.Dump, the shared IR) and all other compiler, builder, terminal paths
  keep `*`. `elm.cabal`, `cabal.*`: `@runner` only (the build job rebuilds). `firmiana-tools/wasmprof/**`: no step.
  elmdiff, types and suite are so taken only by a front-end path (or `targets/**` for suite); otherwise the nightly full set runs
  them. runtime/ and runner changes still always take effects-e2 and effects-e3.
- `gates.sh` outside nq/run.sh refuses more than 5 steps or any heavy step (`GATES_HEAVY` list) unless `FIRMIANA_GATES_FORCE=1`,
  with one line naming nq/submit.sh. The guard line contains the word `flock`, so nq's `gates_subset` drops it: nq runs are not refused.
- `affected.py selftest`: old map (`firmiana`) against this one, for the diff of each merged branch; minutes = sum of the medians of
  the `STEP name status Ns` lines of the nq summaries (steps without a summary count 0, so the totals are a lower bound).

| branch | diff | old steps | old min | new steps | new min | dropped |
|---|---|---:|---:|---:|---:|---|
| feat/case-sw | merge 0049db43 parents | 47 | 94.0 | 41 | 77.5 | wasm-bench types jsid jsc-identity suite elmdiff |
| feat/io-c | ficus...feat/io-c | 47 | 94.0 | 47 | 94.0 | none (Make.hs and elm.cabal-with-Make: front-end `*`) |
| feat/dom-c | merge f7e5b436 parents | 47 | 94.0 | 43 | 79.8 | wasm-bench types suite elmdiff |
| feat/wasm-w4 | merge a82043c6 parents | 47 | 94.0 | 41 | 77.5 | wasm-bench types jsid jsc-identity suite elmdiff |
| feat/ffi-e2 | merge 01cebf61 parents | 47 | 94.0 | 47 | 94.0 | none (AST/Parse Extern files: front end) |
| total | | | 469.9 | | 422.8 | |

io-c and ffi-e2 stay full because they change `terminal/src/Make.hs` or parser/AST files, which are front-end paths. The saving
in wall time is larger than the minutes: the dropped steps are the exclusive ones.
