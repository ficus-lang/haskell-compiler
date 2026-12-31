#!/bin/sh
# small-machine.sh COMMAND...   OWN-MEM: COMMAND as on a machine with 8 GB of memory and 8 threads: one memory limit of 6.5 GiB for
# everything together (an 8 GB machine shows about 7.5; 1 is for the system and an editor), no swap, CPUs 0-7.
# The tests start their programs with `systemd-run --user --scope`, and such a scope lies OUTSIDE this one: a `systemd-run` first
# on PATH runs those commands in this scope instead (firmiana-tests/capped), and FIRMIANA_NO_SCOPE=1 says the same to capped.
# At the end one line: exit status, wall time, memory.peak of the scope (it includes the page cache, so it can be near the limit
# without any need; the proof is that the run passes under the limit), the largest anonymous + shared memory seen (one sample a
# second), and the number of processes the kernel killed for memory. A kill makes the exit status 1 even when COMMAND passed.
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
    taskset -c "${SMALL_CPUS:-0-7}" env FIRMIANA_NO_SCOPE=1 PATH="$D:$PATH" sh "$0" --inside "$@"
  exit $?
fi
shift
cg=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
used() { awk '$1 == "anon" || $1 == "shmem" { s += $2 } END { printf "%d", s / 1048576 }' "$cg/memory.stat"; }
M=$(mktemp "${TMPDIR:-/tmp}/small-anon.XXXXXX") || exit 2
( top=0; while sleep 1; do n=$(used); [ "$n" -le "$top" ] || { top=$n; echo "$top" > "$M"; }; done ) &
sampler=$!
t0=$(date +%s)
"$@"; rc=$?
kill "$sampler" 2> /dev/null
kills=$(awk '$1 == "oom_kill" { print $2 }' "$cg/memory.events")
top=$(cat "$M"); rm -f "$M"
echo "small-machine: exit $rc, wall $(($(date +%s) - t0)) s, memory.peak $(($(cat "$cg/memory.peak") / 1048576)) MiB (with page cache)," \
  "anon+shmem at most ${top:-0} MiB, limit $(($(cat "$cg/memory.max") / 1048576)) MiB, oom_kill $kills, $(nproc) CPUs"
[ "$rc" -ne 0 ] || [ "$kills" -eq 0 ] || rc=1
exit $rc
