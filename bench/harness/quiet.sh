#!/bin/sh
# quiet.sh [--wait SECONDS] [--logs GATE_LOGS]     (BENCH-T)
# Exit 0 once this machine is quiet enough to time on: no other nq job is running on either runner and the
# 1 minute load is below QUIET_LOAD (0.5). Waits up to --wait (1800) seconds, then exit 1.
#
# nq/run.sh marks a running job by moving its file from nq/jobs/ to nq/running/. The queues looked at are
# those of every active user unit firmiana-nq* (firmiana-nq, firmiana-nq2: $NQ_DIR of the unit, else its working
# directory's nq/) and, with --logs (GATE_LOGS of this job, NQ/logs/NAME), our own queue; our own job
# NAME is then not counted.
WAIT=1800; LOGS=
while [ $# -gt 0 ]; do
  case $1 in --wait) WAIT=$2; shift 2;; --logs) LOGS=$2; shift 2;; *) echo "usage: $0 [--wait S] [--logs DIR]" >&2; exit 2;; esac
done
NAME=; [ -n "$LOGS" ] && NAME=$(basename "$LOGS")

queues() {
  [ -n "$LOGS" ] && dirname "$(dirname "$LOGS")"
  for u in $(systemctl --user list-units --plain --no-legend --state=active 'firmiana-nq*' 2>/dev/null | awk '{print $1}'); do
    env=$(systemctl --user show -p Environment --value "$u")
    d=$(echo "$env" | tr ' ' '\n' | sed -n 's/^NQ_DIR=//p' | tr -d '"')
    [ -n "$d" ] || d=$(systemctl --user show -p WorkingDirectory --value "$u")/nq
    echo "$d"
  done
}

# the job files in running/ that are not ours
others() {
  queues | sort -u | while read -r q; do
    for f in "$q"/running/*.job; do
      [ -e "$f" ] || continue
      [ -n "$NAME" ] && echo "${f##*/}" | grep -qxE "[0-9]{8}-[0-9]{6}-$(echo "$NAME" | sed 's/\./\\./g')\.job" && continue
      echo "$f"
    done
  done
}

# every line is for the log: the first state, then one a minute, then the verdict
say() { echo "quiet: $(date +%T) $*"; }
end=$(($(date +%s) + WAIT)); next=0
while :; do
  o=$(others); load=$(cut -d' ' -f1 /proc/loadavg)
  if [ -z "$o" ] && awk -v l="$load" -v m="${QUIET_LOAD:-0.5}" 'BEGIN { exit !(l < m) }'; then
    say "quiet: load $load, no other nq job"; exit 0
  fi
  why="load $load${o:+, running: $(echo "$o" | sed 's|.*/||' | tr '\n' ' ')}"
  now=$(date +%s)
  [ "$now" -ge "$end" ] && { say "not quiet after $WAIT s ($why)"; exit 1; }
  [ "$now" -lt "$next" ] || { say "waiting ($why)"; next=$((now + 60)); }
  sleep 15
done
