# gatelock.sh -- per-step resource locks of the gate runs (GATES-speed, docs/GATES-SPEED.md). Sourced by gates.sh (bash).
#
# Replaces the one whole-run lock: each step takes a lock for itself when it starts and gives it back when the next step starts
# (or the run ends), so several runs share the machine; the steps of one run stay in order.
#   heavy step (GATES_HEAVY):  exclusive  (flock -x on the gate lock file), after it is taken waits for GATES_MINFREE_GB available
#   other step:                shared     (flock -s on the same file) plus one of GATES_SLOTS slot files (at most that many shared
#                                         holders), and only while MemAvailable >= GATES_MINFREE_GB
# Writer preference: a heavy step that waits leaves a marker (writers/PID); no new shared holder starts while one exists, so a
# heavy step waits only for the shared steps already running.
# The lock file is the one of the old whole-run lock (${CLAUDE_CODE_TMPDIR:-/tmp}/ficcus-gates.lock): a script that still takes it
# with a plain `flock` (an older gates.sh, a direct check script of another session) is an exclusive holder for these locks too.
# When this shell already has that file open from its parent (an older nq/run.sh holding the whole-run lock runs this gates.sh),
# the run is under that exclusive lock already and the step locks are skipped (taking them would wait for our own parent).
#
#   GATES_HEAVY        steps run exclusively (space separated; default below, from the table in docs/GATES-SPEED.md)
#   GATES_SLOTS        shared holders at once (default 4)
#   GATES_MINFREE_GB   GB of MemAvailable a step waits for (default 8)
#   GATES_NOLOCK=1     no step locks (a private machine)
#   GATES_MEMLOG=FILE  sample the RSS sum of the run's processes once a second; at each step end append "step peak_MB seconds"
export FMN_STRICT_CHECKS=1     # CHECK-FALLBACK: for the steps, and for CMD of `run`
GL_DIR=${CLAUDE_CODE_TMPDIR:-/tmp}
GL_RW=$GL_DIR/ficcus-gates.lock
GL_D=$GL_DIR/ficcus-gates.d
GL_HEAVY=" ${GATES_HEAVY:-elmdiff typed lib-rcsan ex-rcsan rcgate-san stringdiff suite types fixedpoint winself pgwasm pgpkgs} "
GL_SLOTS=${GATES_SLOTS:-4}
GL_MINFREE=${GATES_MINFREE_GB:-8}
GL_CUR=; GL_T0=; GL_SAMPLER=; GL_OUTER=
mkdir -p "$GL_D/writers"
gl_say() { echo "--- gatelock: $* ($(date +%T))"; }     # not "=== name HH:MM:SS": nq/run.sh reads those lines as step starts
gl_memgb() { awk '/^MemAvailable:/{print int($2/1048576)}' /proc/meminfo; }
for gl_fd in /proc/$$/fd/*; do
  [ "$(readlink -f "$gl_fd" 2>/dev/null)" = "$(readlink -f "$GL_RW")" ] && GL_OUTER=1
done
[ -n "$GATES_NOLOCK" ] && GL_OUTER=nolock

gl_wait_mem() {
  local said=
  while [ "$(gl_memgb)" -lt "$GL_MINFREE" ]; do
    [ -z "$said" ] && gl_say "$1 waits for $GL_MINFREE GB available (now $(gl_memgb) GB)"; said=1; sleep 10
  done
}

gl_writers() {     # 0 when a live heavy step (other than ours) waits
  local f p
  for f in "$GL_D"/writers/*; do
    [ -e "$f" ] || continue; p=${f##*/}
    [ "$p" = "$$" ] && continue
    if kill -0 "$p" 2>/dev/null; then return 0; else rm -f "$f"; fi
  done
  return 1
}

gl_release() {
  gl_mem_stop
  [ -n "$GL_STEP" ] && echo "--- gatelock: end $GL_STEP $(date +%T)"     # the step's end for nq (a lock wait before the next step is not its time)
  GL_STEP=
  [ -n "$GL_CUR" ] || return 0
  # unlock first: a process of the step that is still alive shares the open descriptors and would keep the lock
  { flock -u 8; flock -u 7; } 2>/dev/null
  exec 7>&- 8>&-
  GL_CUR=
}

gl_acquire() {   # step
  local i said=
  if [ -n "$GL_OUTER" ]; then GL_CUR=$1; return 0; fi
  if [ "${GL_HEAVY#* $1 }" != "$GL_HEAVY" ]; then
    : > "$GL_D/writers/$$"
    exec 8>>"$GL_RW"
    if ! flock -n -x 8; then gl_say "$1 (exclusive) waits for the running steps of other runs"; flock -x 8; fi
    rm -f "$GL_D/writers/$$"
    gl_wait_mem "$1"
  else
    while :; do
      if gl_writers; then [ -z "$said" ] && gl_say "$1 (shared) waits: a heavy step of another run is waiting"; said=1; sleep 3; continue; fi
      gl_wait_mem "$1"
      exec 7>&-; i=0
      while [ $i -lt "$GL_SLOTS" ]; do
        exec 7>>"$GL_D/slot.$i"; flock -n -x 7 && break; exec 7>&-; i=$((i + 1))
      done
      if [ $i -ge "$GL_SLOTS" ]; then [ -z "$said" ] && gl_say "$1 (shared) waits for one of $GL_SLOTS slots"; said=1; sleep 3; continue; fi
      exec 8>>"$GL_RW"
      if flock -n -s 8; then break; fi
      # an exclusive holder: wait in the kernel (a waiter that polls with -n loses every hand-over to the blocking `flock`
      # of an older gates.sh or check script), at most 30 s at a time so that a heavy step's marker is seen again
      [ -z "$said" ] && gl_say "$1 (shared) waits for an exclusive holder"; said=1
      if flock -w 30 -s 8; then break; fi
      exec 7>&- 8>&-
    done
  fi
  GL_CUR=$1
}

gl_mem_start() {
  [ -n "$GATES_MEMLOG" ] || return 0
  GL_T0=$(date +%s); local root=$$ out=$GL_DIR/.gatemem.$$
  ( peak=0
    while :; do
      kb=$(ps -eo pid=,ppid=,rss= | awk -v r=$root -v me=$BASHPID '{ p[$1]=$2; m[$1]=$3 }
            END { for (q in p) { x = q; while (x != "" && x != 0 && x != 1) { if (x == r && q != me) { s += m[q]; break } x = p[x] } } print s+0 }')
      [ "$kb" -gt "$peak" ] && { peak=$kb; echo $peak > "$out"; }
      kill -0 $root 2>/dev/null || exit 0
      sleep 1
    done ) &
  GL_SAMPLER=$!
}

gl_mem_stop() {
  [ -n "$GL_SAMPLER" ] || return 0
  kill "$GL_SAMPLER" 2>/dev/null; wait "$GL_SAMPLER" 2>/dev/null
  local kb; kb=$(cat "$GL_DIR/.gatemem.$$" 2>/dev/null || echo 0); rm -f "$GL_DIR/.gatemem.$$"
  echo "$GL_STEP $((kb / 1024)) $(($(date +%s) - GL_T0))" >> "$GATES_MEMLOG"
  GL_SAMPLER=
}

gl_step() {      # the lock of the step that starts (gates.sh: step())
  gl_release
  gl_acquire "$1"; GL_STEP=$1
  gl_mem_start
}

# GATES-speed part 5: the exit status of a Python harness is not in the log (the steps print `tail` of its output file), so an
# ERR trap writes "--- exit status N (script.py)" for a Python command that exits non-zero; firmiana-tests/gateverdict.py fails the
# step on it unless nq/expected.txt lists the line (a by-design status). set -E: also inside the steps' ( ... ) subshells.
gl_err() {
  local rc=$1 cmd=$BASH_COMMAND
  case " $cmd" in
    *" python3 "*|*" python "*)
      local py; py=$(echo "$cmd" | tr ' ' '\n' | grep -m1 '\.py$'); echo "--- exit status $rc (${py##*/})";;
  esac
}
if [ "${BASH_SOURCE[0]}" != "$0" ]; then set -E; trap 'gl_err $?' ERR; fi

gl_info() {      # the C compilers the harnesses call (absolute path, first line of --version), and the lock mode
  local cc p
  for cc in gcc clang; do
    p=$(command -v $cc) && echo "--- cc $cc: $p: $($p --version 2>&1 | head -1)" || echo "--- cc $cc: not in PATH"
  done
  case $GL_OUTER in
    1) echo "--- gatelock: under the whole-run lock of the parent ($GL_RW); step locks skipped";;
    nolock) echo "--- gatelock: off (GATES_NOLOCK)";;
    *) echo "--- gatelock: per step ($GL_RW; exclusive:$GL_HEAVY; $GL_SLOTS shared slots; $GL_MINFREE GB available)";;
  esac
}

# as a command: gatelock.sh run [-x] NAME CMD...   CMD under the lock of step NAME (-x: exclusive whatever NAME is); used by nq/run.sh
# for its build and run:FILE steps. The lock is held by the descriptors CMD inherits, until it exits.
if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "$1" = run ]; then
  shift; [ "$1" = -x ] && { GL_HEAVY=" $2 "; shift; }
  gl_name=$1; shift
  gl_acquire "$gl_name"
  exec "$@"
fi
