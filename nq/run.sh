#!/bin/sh
# Night queue runner.  nq/run.sh [--until HH:MM] [--once]   (see docs/NQ.md)
# Runs pending jobs in name order, up to NQ_JOBS (default 3) at once (GATES-speed). A worktree whose gates.sh uses
# firmiana-tests/gatelock.sh locks each gate step itself (exclusive for heavy steps, else shared); the build and run:FILE steps take
# the same locks (build shared, run:FILE exclusive); an older gates.sh runs its whole job under the exclusive lock, as before.
# A started job is moved to running/ (no second runner takes it). Never pushes; never writes the worktree's tracked files (a
# build step writes only its ignored dist-newstyle).
set -u
export FMN_STRICT_CHECKS=1     # CHECK-FALLBACK: in every job a program that an internal checker refuses is an error
NQ=${NQ_DIR:-$(cd "$(dirname "$0")" && pwd)}
LOCK=${NQ_LOCK:-${CLAUDE_CODE_TMPDIR:-/tmp}/ficcus-gates.lock}   # the same expression as gates.sh
POLL=${NQ_POLL:-60}; DEADLINE=; ONCE=
JOBS=${NQ_JOBS:-3}; case $JOBS in ''|*[!0-9]*|0) echo "NQ_JOBS must be a whole number > 0" >&2; exit 2;; esac
GLK=$(cd "$(dirname "$0")/.." && pwd)/firmiana-tests/gatelock.sh    # the per-step lock helper of the repository this run.sh is in (not NQ_DIR)
while [ $# -gt 0 ]; do
  case $1 in
    --until) DEADLINE=$(date -d "$2" +%s) || exit 2; [ "$DEADLINE" -gt "$(date +%s)" ] || DEADLINE=$((DEADLINE + 86400)); shift 2;;
    --once) ONCE=1; shift;;
    *) echo "usage: $0 [--until HH:MM] [--once]" >&2; exit 2;;
  esac
done
mkdir -p "$NQ/jobs" "$NQ/done" "$NQ/failed" "$NQ/logs" "$NQ/bin" "$NQ/running"
say() { echo "nq $(date +%T) $*"; }
past() { [ -n "$DEADLINE" ] && [ "$(date +%s)" -ge "$DEADLINE" ]; }
memgb() { awk '/^MemAvailable:/{print int($2/1048576)}' /proc/meminfo; }
FAILRE='Traceback|REGRESSION|(^|[^X])FAIL|No such file|cannot open|command not found|(^|[^0-9.])[1-9][0-9]* (differ|failed|failures|missed|DIFF|CRASH|not PASS)'
EXPECTED=${NQ_EXPECTED:-$NQ/expected.txt}   # "step exact-line": a by-design failure line of that step (it does not fail the step)

# GATES-R4a: "TESTS_name=commit [modified]" of each repository under W/tests (inputs of the run that the job's commit does not fix)
tests_commits() {
  for r in "$(dirname "$WORKTREE")"/tests/*/; do
    [ -e "$r.git" ] || continue
    n=${r%/}; dirty=; [ -z "$(git -C "$r" status --porcelain 2>/dev/null)" ] || dirty=" (modified)"
    echo "TESTS_${n##*/}=$(git -C "$r" rev-parse --short=8 HEAD 2>/dev/null)$dirty"
  done
}

# the gates.sh text with only the steps in $1 (space separated), without its lock, with W, R and B fixed
gates_subset() {
  awk -v want=" $1 " -v w="$(dirname "$WORKTREE")" -v r="$WORKTREE" -v b="$BINPATH" -v pin="sh '$PINCHK' '$WORKTREE' '$COMMIT'" -v stalef="$WORK/stale" '
    /^W=\$\(cd/ { print "W=" w "; R=" r; next }
    /^LOCK=|flock/ { next }
    /^B=/ { sub(/^B=[^;]*;/, "B=" b ";") }
    /^step [a-z0-9-]+/ { n = $2; sub(/;.*/, "", n); cur = n; if (index(want, " " n " ")) { print pin " \"before step " n "\" >> \"" stalef "\" || exit 97"; print }; if (n != "summary") cur = ""; next }
    /^echo "=== DONE/ { cur = "" }
    cur == "summary" && !index(want, " summary ") { next }
    { print }' "$(g=$WORKTREE/firmiana-tests/gates.sh; [ -f "$g" ] || g=$WORKTREE/ficcus-tests/gates.sh; echo "$g")"   # R1: or a worktree from before the rename
}

# per-step verdicts of one gates run: the log lines from $1 on, the steps $2; prints "name status seconds [-- reason]" lines.
# GATES-speed part 5: firmiana-tests/gateverdict.py of the worktree, else of this repository (expected counts of the step comments,
# argparse errors, Python exit status); without either, the FAILRE check below (gate_verdicts_re)
gate_verdicts() {
  gv=$WORKTREE/firmiana-tests/gateverdict.py; [ -f "$gv" ] || gv=$(dirname "$GLK")/gateverdict.py
  if [ -f "$gv" ]; then
    python3 "$gv" --log "$LOG" --start "$1" --steps "$2" --gates "$GATESF" --expected "$EXPECTED" --failre "$FAILRE" --end "$(date +%T)" \
      || echo "${2%% *} fail 0 -- gateverdict.py exit status $?"
    return
  fi
  gate_verdicts_re "$@"
}
gate_verdicts_re() {
  tail -n +"$1" "$LOG" | awk -v want="$2" -v endt="$(date +%T)" -v re="$FAILRE" -v ef="$EXPECTED" '
    BEGIN { while ((getline l < ef) > 0) if (l !~ /^#/ && (i = index(l, " ")) > 1) ok[substr(l, 1, i - 1) " " substr(l, i + 1)] = 1 }
    function sec(t,  a) { split(t, a, ":"); return a[1]*3600 + a[2]*60 + a[3] }
    function close_(t,  d) { if (cur == "") return; d = sec(t) - sec(st); if (d < 0) d += 86400; dur[cur] = d; cur = "" }
    /^=== [a-z0-9-]+ [0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ { close_($3); if ($2 == "DONE") next; cur = $2; st = $3; seen[cur] = 1; first[cur] = 1; next }
    cur != "" { if ($0 ~ re && !((cur " " $0) in ok)) bad[cur] = 1; if (cur == "runtime" && first[cur] && $0 != "0") bad[cur] = 1; first[cur] = 0 }
    END { close_(endt); n = split(want, w, " ")
          for (i = 1; i <= n; i++) { s = w[i]; print s, (!seen[s] ? "missing" : bad[s] ? "fail" : "pass"), dur[s] + 0 } }'
}

# the last 30 lines of gate step $2 in the log lines from $1 on
gate_tail() {
  tail -n +"$1" "$LOG" | awk -v s="$2" '/^=== [a-z0-9-]+ [0-9:]+$/ { on = ($2 == s) } on' | tail -30
}

# GATE-FIX 2 (NQ-PIN): the worktree must still be at COMMIT with no tracked change; else the job stops as RESULT=stale.
# pin_check WHEN checks here (WHEN: "before step X", "at the end"); the steps of a gates.sh group are checked by the lines
# gates_subset puts before each of them (they write $WORK/stale and exit 97); stale_stop reads that file
PINCHK=$(cd "$(dirname "$0")" && pwd)/pincheck.sh
pin_check() { sh "$PINCHK" "$WORKTREE" "$COMMIT" "$1" >> "$WORK/stale" || stale_stop; }
stale_stop() {
  [ -s "$WORK/stale" ] || return 0
  FIRST=stale; head -n 1 "$WORK/stale" | tee -a "$LOG" > "$TAILF"; echo "STEP stale stale 0s" >> "$STEPF"
  summary stale; mv "$JOB" "$NQ/failed/"; say "$NAME: $(head -n 1 "$WORK/stale")"; exit 0
}

record() {   # step status seconds [tailfile]
  echo "STEP $1 $2 ${3}s" >> "$STEPF"
  if [ "$2" != pass ] && [ -z "$FIRST" ]; then FIRST=$1; [ -n "${4:-}" ] && cp "$4" "$TAILF"; fi
}

flush_gates() {
  [ -n "$GROUP" ] || return 0
  echo "=== nq gates:$GROUP $(date +%T)" >> "$LOG"
  start=$(($(wc -l < "$LOG") + 1)); gs=$WORK/gates-subset.sh
  gates_subset "$GROUP" > "$gs"
  S= GATE_LOGS="$GATE_DIR" bash "$gs" >> "$LOG" 2>&1; rc=$?
  stale_stop
  gate_verdicts "$start" "$GROUP" > "$WORK/verdicts"
  while read -r gn st d why; do
    { [ -n "$why" ] && echo "verdict: ${why#-- }"; gate_tail "$start" "$gn"; } > "$WORK/tail"; record "$gn" "$st" "$d" "$WORK/tail"
  done < "$WORK/verdicts"
  [ $rc -eq 0 ] || { tail -30 "$LOG" > "$WORK/tail"; record "gates-exit" "fail(rc=$rc)" 0 "$WORK/tail"; }
  GROUP=
}

run_one() {   # step: build or run:FILE
  pin_check "before step $1"
  echo "=== nq $1 $(date +%T)" >> "$LOG"
  start=$(($(wc -l < "$LOG") + 1)); t0=$(date +%s)
  case $STEPLOCK in   # GATES-speed: build under a shared step lock, run:FILE exclusive (its content is unknown)
    1) case $1 in build) LK="bash $GLK run build";; *) LK="bash $GLK run -x run";; esac;;
    *) LK=;;
  esac
  case $1 in
    # DX0: the executable is `fmn` from DX0 on, `elm` before (worktrees of either age are queued)
    build) ( cd "$WORKTREE" && $LK sh -c 'EXE=elm; grep -q "^executable fmn" elm.cabal && EXE=fmn
             sh firmiana-tests/stamp.sh 2>/dev/null; cabal -j1 build exe:$EXE --ghc-options="+RTS -M6g -RTS" && cp "$(cabal list-bin exe:$EXE)" "$1"' sh "$NQ/bin/$NAME-elm" ) >> "$LOG" 2>&1; rc=$?
           [ $rc -eq 0 ] && BINPATH=$NQ/bin/$NAME-elm;;
    run:*) f=${1#run:}; ( cd "$WORKTREE" && $LK sh "$f" ) >> "$LOG" 2>&1; rc=$?;;
  esac
  tail -n +"$start" "$LOG" | tail -30 > "$WORK/tail"
  if [ $rc -eq 0 ]; then st=pass; else st="fail(rc=$rc)"; fi
  record "$1" "$st" $(($(date +%s) - t0)) "$WORK/tail"
}

summary() {   # result
  { echo "NAME=$NAME"; echo "RESULT=$1"; echo "WORKTREE=$WORKTREE"; echo "BRANCH=$BRANCH"; echo "COMMIT=$COMMIT"
    echo "STEPS=$STEPS"; echo "SUBMITTED=$SUBMITTED"; echo "STARTED=$T0"; echo "FINISHED=$(date +%s)"
    echo "SECONDS=$(($(date +%s) - T0))"; echo "FIRST_FAIL=${FIRST:--}"; echo "LOG=$LOG"
    [ -s "$WORK/stale" ] && echo "STALE=$(head -n 1 "$WORK/stale")"
    [ -n "$MERGE_REASON" ] && echo "MERGE_REASON=$MERGE_REASON"
    cat "$WORK/tests" 2>/dev/null; echo
    cat "$STEPFILE" 2>/dev/null
    [ -n "$FIRST" ] && [ -s "$TAILF" ] && { echo; echo "--- last 30 lines of $FIRST"; cat "$TAILF"; }
  } > "$NQ/done/$NAME.summary"
}

run_job() (   # a subshell: the whole-job lock (fd 9, older gates.sh only) is released when it ends
  JOB=$1; NAME= WORKTREE= BRANCH= COMMIT= STEPS= BIN= MINFREE_GB=8 SUBMITTED= MERGE_REASON=
  . "$JOB"
  while [ "$(memgb)" -lt "$MINFREE_GB" ]; do
    past && { say "$NAME: $(memgb) GB available < $MINFREE_GB GB and past --until: left pending"; mv "$JOB" "$NQ/jobs/"; exit 3; }
    say "$NAME: waiting for $MINFREE_GB GB available (now $(memgb))"; sleep "$POLL"
  done
  g=$WORKTREE/firmiana-tests/gates.sh; [ -f "$g" ] || g=$WORKTREE/ficcus-tests/gates.sh; GATESF=$g
  if [ -f "$GLK" ] && grep -q 'firmiana-tests/gatelock\.sh' "$g" 2>/dev/null; then
    STEPLOCK=1; say "$NAME: started (per-step locks)"
  else   # an older gates.sh: the whole job exclusive, with the waiting marker of gatelock.sh (no new shared step starts meanwhile)
    STEPLOCK=; me=$(exec sh -c 'echo $PPID'); wd=$(dirname "$LOCK")/ficcus-gates.d/writers; mkdir -p "$wd"
    exec 9>>"$LOCK"
    if ! flock -n -x 9; then : > "$wd/$me"; say "$NAME: waiting for the gate lock $LOCK (exclusive, older gates.sh)"; flock -x 9; fi
    rm -f "$wd/$me"; say "$NAME: started (lock taken)"
  fi
  LOG=$NQ/logs/$NAME.log; WORK=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/nq.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT; trap 'exit 143' TERM INT
  STEPF=$WORK/steps; STEPFILE=$STEPF; TAILF=$WORK/firsttail; FIRST=; T0=$(date +%s); : > "$STEPF"
  tests_commits > "$WORK/tests"
  # GATES-R4a: gates.sh copies the steps' output files here; those of an earlier job of this name go
  GATE_DIR=$NQ/logs/$NAME
  case $NAME in .|..|'') GATE_DIR=;; *) rm -f "$GATE_DIR"/*.txt "$GATE_DIR"/*.log;; esac
  { echo "=== nq job $JOB $(date '+%F %T')"; cat "$JOB"; } > "$LOG"
  case $BIN in '') BINPATH=;; /*) BINPATH=$BIN;; *) BINPATH=$(dirname "$WORKTREE")/bin/$BIN;; esac
  HEAD=$(git -C "$WORKTREE" rev-parse HEAD 2>/dev/null)
  if [ "$HEAD" != "$COMMIT" ] || [ -n "$(git -C "$WORKTREE" status --porcelain --untracked-files=no)" ]; then
    echo "stale: HEAD ${HEAD:-?} (job $COMMIT) or uncommitted changes" | tee -a "$LOG" > "$TAILF"; FIRST=stale
    summary stale; mv "$JOB" "$NQ/failed/"; say "$NAME: stale"; exit 0
  fi
  GROUP=
  for js in $STEPS; do
    case $js in
      build|run:*) flush_gates; run_one "$js";;
      *) GROUP=${GROUP:+$GROUP }$js;;
    esac
  done
  flush_gates
  pin_check "at the end of the job"
  if [ -z "$FIRST" ]; then summary pass; mv "$JOB" "$NQ/done/"; say "$NAME: pass"
  else summary fail; mv "$JOB" "$NQ/failed/"; say "$NAME: FAIL at $FIRST"; fi
)

# GATES-speed: up to $JOBS jobs at once; each is claimed by moving it to running/ (atomic), so two runners never take the same job
PIDS=; STARTED=0; STOP=
reap() { live=; for p in $PIDS; do if kill -0 "$p" 2>/dev/null; then live="$live $p"; else wait "$p"; [ $? -eq 3 ] && STOP=1; fi; done; PIDS=$live; }
nlive() { set -- $PIDS; echo $#; }
while :; do
  reap
  [ -n "$STOP" ] && { say "a job was left pending (memory, past --until): no new jobs started"; break; }
  if past; then say "past --until: no new jobs started"; break; fi
  [ -n "$ONCE" ] && [ "$STARTED" -ge 1 ] && break
  if [ "$(nlive)" -ge "$JOBS" ]; then sleep 5; continue; fi
  # a job whose NAME is that of a job in running/ stays pending (they share LOG and done/NAME.summary); its stale check runs when it starts
  JOB=; BLOCKED=
  RUNNAMES=$(for r in "$NQ"/running/*.job; do [ -f "$r" ] && sed -n 's/^NAME=//p' "$r" | head -1; done 2>/dev/null)
  for j in $(ls "$NQ"/jobs/*.job 2>/dev/null); do
    jn=$(sed -n 's/^NAME=//p' "$j" | head -1)
    if [ -n "$jn" ] && printf '%s\n' "$RUNNAMES" | grep -qxF -- "$jn"; then BLOCKED=1; continue; fi
    JOB=$j; break
  done
  if [ -z "$JOB" ] && [ -n "$BLOCKED" ]; then
    if [ "$(nlive)" -gt 0 ]; then sleep 5; continue; fi
    if [ -n "$DEADLINE" ] && [ -z "$ONCE" ]; then sleep "$POLL"; continue; fi   # with --until: wait for the other runner's job, as for an empty queue
    say "pending jobs wait for a running job of the same name (not ours): no new jobs started"; break
  fi
  if [ -z "$JOB" ]; then
    if [ -n "$DEADLINE" ] && [ -z "$ONCE" ] || [ "$(nlive)" -gt 0 ]; then sleep 5; [ "$(nlive)" -gt 0 ] || sleep "$POLL"; continue; fi   # with --until: wait for later submissions
    say "queue empty"; break
  fi
  RJ=$NQ/running/${JOB##*/}
  mv "$JOB" "$RJ" 2>/dev/null || continue      # another runner took it
  run_job "$RJ" & PIDS="$PIDS $!"; STARTED=$((STARTED + 1))
  sleep 2      # the next job starts after this one has taken its first lock
done
for p in $PIDS; do wait "$p"; done
