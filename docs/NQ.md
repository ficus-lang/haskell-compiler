# NQ: the night queue

Plain POSIX sh in `nq/`; no daemon, no cron. State (ignored by git): `nq/jobs` pending, `nq/done` and `nq/failed`
finished jobs, `nq/done/NAME.summary`, `nq/logs/NAME.log`, `nq/bin/NAME-elm` (binary of a build step), `nq/bin/NAME-e1` (NQ-E1: the stage 1 binary of a passing fixedpoint step, copied by `firmiana-tests/nq-keep-e1.sh` before gates.sh cleans its scratch directory; only under nq, nothing else is kept).

**Submit.** `[BIN=elmficX] [MINFREE_GB=8] [MERGE_REASON="..."] nq/submit.sh NAME WORKTREE COMMIT STEP...` writes
`nq/jobs/<timestamp>-NAME.job` (shell key=value). Refused when HEAD is not COMMIT, tracked files are changed
(untracked files are allowed), a step is unknown, or NAME is already pending for another branch. A pending job of the
same branch (of the same worktree when HEAD is detached), whatever its name, is replaced: it is moved to `nq/replaced/` and
submit says so (GATES-speed2; it would go stale or test an older commit). A STEP is

- `affected` (GATES-speed2): the gate steps that the files COMMIT changed since its merge base with firmiana can affect, by
  `firmiana-tests/affected.map` (path pattern -> steps; an unmapped file gives every step); submit prints the list it chose and
  writes those steps into the job (none and no other step: nothing is queued). `gates.sh --affected [BASE]` does the same
  for a run by hand;

- `build`: `cabal -j1 build exe:fmn --ghc-options="+RTS -M6g -RTS"` in the worktree (`exe:elm` in a worktree from before DX0: run.sh reads elm.cabal) (GHC itself runs -j1, no `-j`
  in elm.cabal); writes only the ignored `dist-newstyle`; the binary is copied to `nq/bin` and used by later gate steps;
- a step name of the worktree's `firmiana-tests/gates.sh` (`attach`, `types`, ... `summary`); needs `build` or `BIN`
  (a name in `bin/` or an absolute path). Consecutive gate steps run as one gates.sh run, generated from gates.sh
  with only those steps, its lock lines removed and W, R, B fixed;
- `run:FILE`: `sh FILE` in the worktree; passes on exit 0.

**Post jobs.** `nq/post-steps.txt` is the step list of the full post job (build, every gate step in gates.sh order, summary; INTEG-7: firmiana-post-21 plus dx0 t1a e1p-identity a3b-identity jsfeat). Submit with `nq/submit.sh firmiana-post-NN WT COMMIT $(cat nq/post-steps.txt)`; add a new gate step to the file when it is added to gates.sh.

**Refusals (GATES-R4a, `nq/jobcheck.py`).** (1) A post job (NAME starts with `firmiana-post`) whose list lacks a step of the
worktree's gates.sh, unless `nq/post-exclude.txt` names the step with a reason. (2) A job whose commit merges branches that
firmiana does not hold, unless each merged head has a finished job (pass or fail) that ran the steps `affected.py` gives for it
(commits after that job may only change files that affect no step), or `MERGE_REASON` says why; it goes into the summary.
(3) `BIN` without a build step: the commit that `BIN version` prints must have the same compiler sources as COMMIT.

The summary names the commit of each repository under `W/tests` (`TESTS_lib=...`), and `nq/logs/NAME/` holds every step's
output file.

**Run.** `[NQ_JOBS=3] nq/run.sh [--until HH:MM] [--once]` runs pending jobs in name order, up to NQ_JOBS at once
(GATES-speed; a started job moves to `running/`). Per job: wait until MemAvailable >= MINFREE_GB; when the worktree's
gates.sh uses `firmiana-tests/gatelock.sh`, every step takes its own lock (heavy steps exclusive, others shared, at most 4,
8 GB available; `build` shared, `run:FILE` exclusive; docs/GATES-SPEED.md), else the whole job takes the gate lock
exclusively as before (the same file: `${CLAUDE_CODE_TMPDIR:-/tmp}/ficcus-gates.lock`, so start it from a shell with
the sessions' CLAUDE_CODE_TMPDIR); check HEAD and the tree
again (else `stale`), run every step, write the summary, move the job. Without `--until` it stops when the queue is
empty; with it, it waits for later submissions and starts no job after HH:MM. `--once` runs one job.

**Verdicts.** Gate steps are judged on their printed tails: FAIL (not XFAIL), REGRESSION, Traceback, missing files,
a nonzero "differ/failed/missed/DIFF/not PASS" count, a nonzero `runtime` count. A count in a step's `expected:` text
is exact, or a minimum when written `>=N`; whole numbers only. A SKIP, a report of zero work, a silent step and an elmdiff
difference that `nq/expected.txt` does not name also fail; that file allows a line. Expected nonzero counts
show as fail: read the tail in the summary.

**Morning.** `nq/report.sh ["since"]` (default "14 hours ago") prints one table.
