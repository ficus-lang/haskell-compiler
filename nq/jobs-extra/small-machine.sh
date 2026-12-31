#!/bin/sh
# small-machine.sh COMMAND...   OWN-MEM: COMMAND as on a machine with 8 GB of memory and 8 cores: one memory limit of 6.5 GiB for
# everything together (an 8 GB machine shows about 7.5; 1 is for the system and an editor), no swap, CPUs 0-7.
# The tests start their programs with `systemd-run --user --scope`, and such a scope lies OUTSIDE this one: a `systemd-run` first
# on PATH runs those commands in this scope instead (firmiana-tests/capped), and FIRMIANA_NO_SCOPE=1 says the same to capped.
# A program can also move itself into a scope of its own by the session bus (Chrome, in the playground's page tests, does): the
# bus address is one that does not exist.
# At the end one line: exit status, wall time, memory.peak of the scope (it includes the page cache, so it can be near the limit
# without any need; the proof is that the run passes under the limit), the largest anonymous + shared memory seen (one sample a
# second), the number of processes the kernel killed for memory, and the programs seen outside the limit (a test that starts them
# by another way than the systemd-run on PATH; one sample a second). A kill or a program outside makes the exit status 1.
# SMALL_MAX=6656M SMALL_CPUS=0-7 change the model.
set -u
if [ "${1:-}" != --inside ]; then
  R=$(cd "$(dirname "$0")/../.." && pwd)
  D=$(mktemp -d "${TMPDIR:-/tmp}/small.XXXXXX") || exit 2
  trap 'rm -rf "$D"' EXIT
  trap 'exit 143' TERM INT
  printf '#!/bin/sh\nFIRMIANA_NO_SCOPE=1 exec sh "%s" "$@"\n' "$R/firmiana-tests/capped" > "$D/systemd-run"
  chmod +x "$D/systemd-run"
  # OOMPolicy=continue: only the process over the limit dies, and the test that started it reports it
  systemd-run --user --scope -q -p MemoryMax=${SMALL_MAX:-6656M} -p MemorySwapMax=0 -p OOMPolicy=continue -- \
    taskset -c "${SMALL_CPUS:-0-7}" env FIRMIANA_NO_SCOPE=1 DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent PATH="$D:$PATH" sh "$0" --inside "$@"
  exit $?
fi
shift
cg=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
used() { awk '$1 == "anon" || $1 == "shmem" { s += $2 } END { printf "%d", s / 1048576 }' "$cg/memory.stat"; }
# the names, each with its cgroup, of the descendants of this shell whose cgroup is another one. A process that is just ending
# has no readable cgroup (ps prints `-`): it is not counted
outside() {
  ps -eo pid=,ppid=,cgroup:400=,comm= | awk -v root=$$ -v cg="${cg#/sys/fs/cgroup}" '
    { parent[$1] = $2; group[$1] = $3; name[$1] = $4 }
    END { for (p in parent) { q = parent[p]; while (q > 1 && q != root) q = parent[q]; if (q == root && group[p] ~ /^[0-9]+:/ && index(group[p], cg) == 0) print name[p] "(" group[p] ")" } }'
}
M=$(mktemp "${TMPDIR:-/tmp}/small-anon.XXXXXX") || exit 2
: > "$M.out"
( top=0; while sleep 1; do n=$(used); [ "$n" -le "$top" ] || { top=$n; echo "$top" > "$M"; }; outside >> "$M.out"; done ) &
sampler=$!
t0=$(date +%s)
"$@"; rc=$?
kill "$sampler" 2> /dev/null
kills=$(awk '$1 == "oom_kill" { print $2 }' "$cg/memory.events")
top=$(cat "$M"); out=$(sort -u "$M.out" | tr '\n' ' '); rm -f "$M" "$M.out"
echo "small-machine: exit $rc, wall $(($(date +%s) - t0)) s, memory.peak $(($(cat "$cg/memory.peak") / 1048576)) MiB (with page cache)," \
  "anon+shmem at most ${top:-0} MiB, limit $(($(cat "$cg/memory.max") / 1048576)) MiB, oom_kill $kills, $(nproc) CPUs, outside the limit: ${out:-none}"
[ "$rc" -ne 0 ] || { [ "$kills" -eq 0 ] && [ -z "$out" ]; } || rc=1
exit $rc
