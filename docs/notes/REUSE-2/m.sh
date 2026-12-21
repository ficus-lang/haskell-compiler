#!/bin/bash
# m.sh label stdin-file exe [args]: 3 runs, min cycles:u, instructions:u (G), md5 of stdout
label=$1; in=$2; shift 2
best=""; ins=""
for i in $(seq ${R:-3}); do
  perf stat -x, -e cycles:u,instructions:u -o $S/perf.$$ "$@" < $in > $S/out.$$ 2>/dev/null
  c=$(grep cycles $S/perf.$$ | cut -d, -f1); n=$(grep instructions $S/perf.$$ | cut -d, -f1)
  if [ -z "$best" ] || [ "$c" -lt "$best" ]; then best=$c; ins=$n; fi
done
printf "%-34s %7.3f Gc %7.3f Gi  %s\n" "$label" $(echo "$best/1000000000" | bc -l) $(echo "$ins/1000000000" | bc -l) $(md5sum < $S/out.$$ | cut -c1-8)
rm -f $S/perf.$$ $S/out.$$
