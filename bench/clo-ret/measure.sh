#!/bin/bash
# measure.sh OUTDIR LABEL EXE [ARGS...]   (stdin from $STDIN if set): 3 pinned runs, one at a time; prints the lowest
# user-space cycles and instructions (G), the peak memory (MB), the text size and the md5 of stdout.
# Run it inside one memory-capped scope:
#   systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 300 bash measure.sh ...
out=$1; label=$2; shift 2
best_c=; best_i=
for k in 1 2 3; do
  perf stat -x, -e cycles:u,instructions:u -o "$out/$label.perf" -- taskset -c "${CPU:-3}" "$@" < "${STDIN:-/dev/null}" > "$out/$label.stdout" 2> "$out/$label.stderr" || { echo "$label FAILED exit $?"; exit 1; }
  c=$(awk -F, '/cycles/ {print $1}' "$out/$label.perf"); i=$(awk -F, '/instructions/ {print $1}' "$out/$label.perf")
  if [ -z "$best_c" ] || [ "$c" -lt "$best_c" ]; then best_c=$c; best_i=$i; fi
done
/usr/bin/time -f %M -o "$out/$label.time" taskset -c "${CPU:-3}" "$@" < "${STDIN:-/dev/null}" > /dev/null 2>&1
rss=$(tail -1 "$out/$label.time")
text=$(size "$1" 2>/dev/null | awk 'NR==2{print $1}')
md5=$(md5sum < "$out/$label.stdout" | cut -c1-8)
awk -v l="$label" -v c="$best_c" -v i="$best_i" -v r="$rss" -v t="${text:-0}" -v m="$md5" \
  'BEGIN { printf "%-28s cycles %.3f G  instr %.3f G  rss %d MB  text %d  md5 %s\n", l, c/1e9, i/1e9, r/1024, t, m }'
